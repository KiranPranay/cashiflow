// Card Ledger statement engine: runs in a hidden WebView next to pdf.js and the
// parsers extracted from the web app (parsers.js). It reads ONE statement per
// request and returns plain data; the app (Dart) decides what to do with it —
// which card it belongs to, what to replace, what to keep.
//
// Every step below mirrors the web app's stmtSync() / PDF-upload handler, so the
// phone reads a statement exactly the way the web app does.
'use strict';

// The OneCard reader auto-tags rows with the user's spend categories; the app
// passes them in with each request.
var state = { categories: [] };

// pdf.js is bundled with the app and runs on the main thread: pdf.worker.min.js
// is loaded as a plain script before pdf.min.js, which makes pdf.js use it
// in-page instead of starting a Worker from a file URL.
function ensurePdfJs() {
  if (!window.pdfjsLib) return Promise.reject(new Error('the bundled PDF reader did not load'));
  return Promise.resolve(window.pdfjsLib);
}

function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

const isPasswordError = e => !!(e && (e.name === 'PasswordException' || /password/i.test(e.message || '')));

// Arrays from the parsers can carry extra properties (`reader`); send rows only.
const plainTxns = txs => Array.from(txs || [], t => Object.assign({}, t));

/** A statement from Gmail: { b64, passwords, bank, subject, date } or the
 *  PDF-less email form { html, text, bank, subject, date }. */
async function readGmail(req) {
  const fallbackYear = +String(req.date).slice(0, 4);
  let d, lines, txs = [], rows = null, reader = '', emailText = null, noPdf = false;
  if (req.b64) {
    try { rows = await pdfRowsFromBytes(b64ToBytes(req.b64), req.passwords || []); }
    catch (e) { if (isPasswordError(e)) return { needPassword: true }; throw e; }
    lines = rows.map(r => r.text);
    d = parseStmtDues(rows, fallbackYear, req.date);
    const oneCard = req.bank === 'OneCard' || bankFromText(lines.slice(0, 200).join(' ')) === 'OneCard';
    txs = oneCard ? parseOneCardTxns(rows, fallbackYear, req.date) : [];
    if (oneCard) reader = txs.reader || '';
    if (!oneCard || !txs.length) {
      txs = parseStmtTxns(lines, fallbackYear, {
        rewardsCashback: /amazon\s*pay/i.test(req.subject || ''),
        hdfc: req.bank === 'HDFC' || /hdfc/i.test(req.subject || ''),
        rows,
      });
      if (oneCard) reader += ' → read nothing, generic parser used';
    }
  } else if (req.html || req.text) {
    // OneCard-style: no PDF — dues come from the email body, no transactions
    noPdf = true;
    d = parseEmailDues(req.html || '', req.text || '', fallbackYear);
    d.from = d.to = null; d.creditLimit = null; d.summary = null;
    if (d.dueDate) {
      const n = Math.round((new Date(d.dueDate + 'T00:00:00') - new Date(req.date + 'T00:00:00')) / 864e5);
      if (n < -7 || n > 62) d.dueDate = null;
    }
    lines = String(req.text || '').split(/\r?\n/);
    emailText = emailBodyText(req.html, req.text);
  } else {
    throw new Error('no statement content — redeploy Code.gs (SETUP.md)');
  }
  return {
    noPdf,
    dues: d,
    txns: plainTxns(txs),
    reader,
    key: stmtLast4(req.subject || '', lines) || (req.bank ? 'bank:' + req.bank : 'unknown'),
    name: cardNameFromStmt(req.subject),
    network: networkFromBin(stmtBin(lines)) || networkFromName(req.subject),
    readSpends: readSpends(txs),
    lines,
    emailText,
  };
}

/** A PDF the user picked from Files: { b64, fileName, passwords }. A locked
 *  PDF none of the passwords opens answers { needPassword: true }. */
async function readUpload(req) {
  let rows = null;
  const tries = [''].concat(req.passwords || []);
  try { rows = await pdfRowsFromBytes(b64ToBytes(req.b64), tries); }
  catch (e) {
    // the app asks for the password and tries again
    if (isPasswordError(e)) return { needPassword: true };
    throw e;
  }
  const lines = rows.map(r => r.text);
  const fullText = lines.join(' ');
  const bank = bankFromText(fullText);
  const sd = fullText.match(/statement\s+date[^0-9A-Za-z]{0,10}(\d{1,2}[ \-\/][A-Za-z]{3,9}[ \-\/,]+\d{2,4}|\d{1,2}[\/\-.]\d{1,2}[\/\-.]\d{2,4}|[A-Za-z]{3,9}\s+\d{1,2},?\s*\d{2,4})/i);
  const anyYear = +(fullText.match(/\b20\d{2}\b/) || [])[0] || new Date().getFullYear();
  const stmtDate = sd ? parseDate(sd[1].replace(/,/g, ' ').replace(/\s+/g, ' ').trim(), anyYear) : null;
  const fallbackYear = stmtDate ? +stmtDate.slice(0, 4) : anyYear;
  const d = parseStmtDues(rows, fallbackYear, stmtDate);
  const txs = bank === 'OneCard' ? parseOneCardTxns(rows, fallbackYear, stmtDate)
    : parseStmtTxns(lines, fallbackYear, { rewardsCashback: /amazon\s*pay\s*icici/i.test(fullText), hdfc: bank === 'HDFC', rows });
  return {
    bank,
    stmtDate,
    dues: d,
    txns: plainTxns(txs),
    reader: txs.reader || '',
    key: stmtLast4('', lines) || (bank ? 'bank:' + bank : 'upload:' + req.fileName),
    name: cardNameFromStmt(lines.find(l => /statement/i.test(l)) || lines[0] || ''),
    network: networkFromBin(stmtBin(lines)),
    readSpends: readSpends(txs),
    lines,
  };
}

async function handle(req) {
  state.categories = Array.isArray(req.categories) ? req.categories : [];
  await ensurePdfJs();
  if (req.kind === 'gmail') return readGmail(req);
  if (req.kind === 'upload') return readUpload(req);
  if (req.kind === 'ping') return { version: PARSER_VERSION };
  throw new Error('unknown request: ' + req.kind);
}

/** Called by the app; answers through the CardLedgerEngine channel. */
async function __cardLedgerRun(id, req) {
  let msg;
  try {
    msg = { id, ok: true, result: await handle(req) };
  } catch (e) {
    msg = { id, ok: false, error: String((e && e.message) || e), name: (e && e.name) || '' };
  }
  const json = JSON.stringify(msg);
  if (typeof CardLedgerEngine !== 'undefined') CardLedgerEngine.postMessage(json);
  return json;
}

// Tell the app the engine is loaded and which parser version it carries.
(function announce() {
  const msg = JSON.stringify({ id: 0, ok: !!window.pdfjsLib, ready: true, version: PARSER_VERSION, error: window.pdfjsLib ? '' : 'pdf.js missing' });
  if (typeof CardLedgerEngine !== 'undefined') CardLedgerEngine.postMessage(msg);
})();

// Node test hook (no effect in the WebView).
if (typeof module !== 'undefined') module.exports = { handle, readGmail, readUpload };
