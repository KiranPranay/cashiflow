import 'dart:convert';
import 'dart:math' as math;

import '../core/format.dart';
import '../core/json_util.dart';
import '../core/ledger_state.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import 'statement_endpoint.dart';
import 'statement_engine.dart';

/// A Gmail connection: one Apps Script deployment in one Google account.
class SyncAccount {
  const SyncAccount({this.label = '', this.url = '', this.token = '', this.last = ''});
  factory SyncAccount.fromJson(Object? v) {
    final j = asMap(v);
    return SyncAccount(
      label: asStr(j['label']) ?? '',
      url: asStr(j['url']) ?? '',
      token: asStr(j['token']) ?? '',
      last: asStr(j['last']) ?? '',
    );
  }
  final String label;
  final String url;
  final String token;
  final String last;
  JsonMap toJson() => {'label': label, 'url': url, 'token': token, 'last': last};

  String displayName(int index) => label.trim().isNotEmpty ? label.trim() : 'Gmail account ${index + 1}';
}

/// What a sync run did.
class SyncReport {
  int parsed = 0;
  int duesFound = 0;
  int newTxns = 0;
  int setAside = 0;
  final Set<String> needPassword = {};
  final List<String> errors = [];
  bool scoped = false;
  String? noConnection;
  DateTime? finished;

  bool get failed => errors.isNotEmpty;
  bool get ok => errors.isEmpty && needPassword.isEmpty && noConnection == null;

  /// One line, as the web app words it.
  String get summary {
    if (noConnection != null) return noConnection!;
    final bits = <String>[
      if (parsed > 0) 'read ${plural(parsed, 'statement')} — ${plural(duesFound, 'due')}, ${plural(newTxns, 'transaction')} imported',
      if (setAside > 0) '${plural(setAside, 'statement')} of closed cards left unread',
      if (needPassword.isNotEmpty)
        '${needPassword.join(', ')}: PDF password missing or wrong — add it under PDF passwords, then sync again',
      if (errors.isNotEmpty) 'failed → ${errors.join(' · ')}',
    ];
    if (bits.isEmpty) return 'Nothing new — all statements already read';
    final first = bits.join(' · ');
    return first[0].toUpperCase() + first.substring(1);
  }

  /// A short toast.
  String get headline {
    if (noConnection != null) return noConnection!;
    if (parsed > 0) return 'Read ${plural(parsed, 'statement')} ✓';
    if (needPassword.isNotEmpty) return 'PDF passwords needed — see Statement sync';
    if (errors.isNotEmpty) return 'Statement sync failed — see Statement sync';
    return 'No new statements';
  }
}

/// What reading one picked PDF did.
class UploadReport {
  const UploadReport({required this.message, required this.cardId, required this.gid, this.txns = 0, this.bank = '', this.needPassword = false});

  /// The PDF is locked and none of the passwords tried opened it.
  const UploadReport.locked()
      : message = 'This PDF is locked — enter its password.',
        cardId = '',
        gid = '',
        txns = 0,
        bank = '',
        needPassword = true;

  final String message;
  final String cardId;
  final String gid;
  final int txns;

  /// The bank the PDF turned out to be from ('' when unknown).
  final String bank;
  final bool needPassword;
}

/// Diagnostics for one read statement (the web app's "extracted text" dump).
class StatementDebug {
  const StatementDebug({
    required this.gid,
    required this.bank,
    required this.date,
    required this.subject,
    required this.key,
    required this.dues,
    required this.txCount,
    required this.reader,
    required this.lines,
    this.noPdf = false,
    this.upload = false,
  });
  final String gid, bank, date, subject, key, reader;
  final JsonMap dues;
  final int txCount;
  final List<String> lines;
  final bool noPdf, upload;

  String render() {
    final b = StringBuffer()
      ..writeln('=== ${upload ? 'upload' : bank} · $date · $subject')
      ..writeln(
        'gid: $gid   card key: $key   rows read: $txCount${reader.isNotEmpty ? '   reader: $reader' : ''}${noPdf ? '   (email body, no PDF)' : ''}',
      )
      ..writeln('dues: ${jsonEncode(dues)}')
      ..writeln('--- text, row by row');
    for (final l in lines) {
      b.writeln(l);
    }
    return b.toString();
  }
}

/// The web app's statement sync, ported: list each connection's statement
/// emails, read the new ones (decrypting PDFs with the saved passwords), put
/// each on its card (creating the card the first time), and replace that
/// statement's due and rows — keeping "paid" ticks and "spent for" marks.
///
/// Works directly on [state]; [onChanged] is called after each statement so the
/// app can save and redraw as it goes.
class StatementSyncer {
  StatementSyncer({
    required this.state,
    required this.engine,
    required this.endpoint,
    required DateTime Function() clock,
    this.onChanged,
    this.onProgress,
  }) : _clock = clock;

  final LedgerState state;
  final StatementEngine engine;
  final StatementEndpoint endpoint;
  final DateTime Function() _clock;
  final void Function()? onChanged;
  final void Function(String message)? onProgress;

  /// Diagnostics of everything read in this run, by statement id.
  final Map<String, StatementDebug> debug = {};

  String get _today => isoOf(_clock());
  LedgerView get _view => LedgerView(state, _today);

  JsonMap get _stmt => state.stmt;
  Map<String, dynamic> _obj(String key) {
    final v = _stmt[key];
    if (v is Map<String, dynamic>) return v;
    final m = asMap(v);
    _stmt[key] = m;
    return m;
  }

  List<String> get _banks {
    final v = _stmt['banks'];
    if (v is List<String>) return v;
    final l = (v is List ? v : const []).map((e) => '$e').toList();
    _stmt['banks'] = l;
    return l;
  }

  /// Passwords saved for a bank — several when it changed (old, new).
  List<String> passwordsFor(String bank) =>
      ('${_obj('pass')[bank] ?? ''}').split(RegExp(r'[\n,]+')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  List<JsonMap> get _categories => state.categories.map((c) => c.toJson()).toList();

  // ------------------------------------------------------------------ sync --

  /// A full sync, or — with [only] — a re-read of exactly those statements.
  Future<SyncReport> run({Set<String>? only}) async {
    final report = SyncReport()..scoped = only != null;
    final accounts = ((state.sync['accounts'] as List?) ?? const []).map(SyncAccount.fromJson).toList();
    final usable = [
      for (var i = 0; i < accounts.length; i++)
        if (accounts[i].url.trim().isNotEmpty) (i, accounts[i]),
    ];
    if (usable.isEmpty) {
      report.noConnection = 'Add a Gmail connection first (Statement sync → Gmail connections).';
      return report;
    }

    // After a parser upgrade, forget which statements were read so this one
    // (full) sync reads them all again and back-fills the better parsing.
    final pv = await engine.parserVersion();
    if (only == null && _stmt['pv'] != pv) {
      _stmt['done'] = <String, dynamic>{};
      _stmt['pv'] = pv;
      onChanged?.call();
    }
    // only statements dated on/after `since` (default: this month)
    final since = (asStr(_stmt['since']) ?? '').isNotEmpty ? _stmt['since'] as String : '${_today.substring(0, 7)}-01';
    _stmt['since'] = since;
    final now = _clock();
    int daysTo(String iso) => (now.difference(parseIso(iso) ?? now).inHours / 24).ceil();
    var daysBack = math.min(180, math.max(30, daysTo(since) + 7));
    if (only != null) {
      final dates = state.dues.where((d) => only.contains(d.gid) && d.stmtDate.isNotEmpty).map((d) => d.stmtDate).toList()..sort();
      if (dates.isNotEmpty) daysBack = math.min(180, math.max(daysBack, daysTo(dates.first) + 7));
    }

    final ownerOf = _ownerMap();
    final done = _obj('done');
    for (final (ai, acc) in usable) {
      final accName = acc.displayName(ai);
      onProgress?.call('Listing statement emails — $accName…');
      List<StatementEmail> list;
      try {
        list = await endpoint.listStatements(url: acc.url, token: acc.token, days: daysBack);
      } catch (e) {
        report.errors.add('$accName: $e');
        continue;
      }
      for (final st in list) {
        if (only != null) {
          if (!only.contains(st.gid)) continue;
        } else {
          // skip what was read, unless its stored due is incomplete (a total
          // but no minimum) — a better parser then heals it on the next sync
          if (done[st.gid] == true) {
            final prev = state.dues.where((x) => x.gid == st.gid).firstOrNull;
            final incomplete = prev != null && prev.totalDue != null && prev.totalDue! > 0 && prev.minDue == null;
            if (!incomplete) continue;
          }
          if (st.date.compareTo(since) < 0) continue;
          // credit-card statements only (not savings-account e-statements)
          if (!RegExp(r'credit\s*card|sbi\s*card|bobcard|onecard', caseSensitive: false).hasMatch(st.subject)) continue;
        }
        // a closed card's statements are not even fetched
        if (_view.isClosedCard(ownerOf[st.gid])) {
          done[st.gid] = true;
          report.setAside++;
          continue;
        }
        if (st.bank.isNotEmpty && !_banks.contains(st.bank)) _banks.add(st.bank);
        onProgress?.call('Reading ${st.bank.isEmpty ? 'statement' : st.bank} · ${fmtDate(st.date)} ($accName)…');
        try {
          final payload = await endpoint.fetchStatement(url: acc.url, token: acc.token, gid: st.gid);
          final read = await engine.readGmail(
            b64: payload.b64,
            html: payload.b64 == null ? payload.html : null,
            text: payload.b64 == null ? payload.text : null,
            passwords: passwordsFor(st.bank),
            bank: st.bank,
            subject: st.subject,
            date: st.date,
            categories: _categories,
          );
          if (read.needPassword) {
            report.needPassword.add(st.bank.isEmpty ? '?' : st.bank); // not marked read: retried next sync
            continue;
          }
          if (read.noPdf && st.bank.isNotEmpty) _obj('nopdf')[st.bank] = true; // no password needed for this bank
          final cardId = cardForKey(read.key, st.bank, read.name);
          if (_view.isClosedCard(cardId)) {
            _obj('setAside')[st.gid] = cardId;
            ownerOf[st.gid] = cardId;
            done[st.gid] = true;
            report.setAside++;
            onChanged?.call();
            continue;
          }
          _applyCardFacts(cardId, read.dues, read.network);
          debug[st.gid] = StatementDebug(
            gid: st.gid,
            bank: st.bank.isEmpty ? '?' : st.bank,
            date: st.date,
            subject: st.subject,
            key: read.key,
            dues: read.dues,
            txCount: read.txns.length,
            reader: read.reader,
            lines: read.lines,
            noPdf: read.noPdf,
          );
          if (_putDue(st.gid, cardId, st.bank, read.dues, st.date)) report.duesFound++;
          report.newTxns += _putRows(st.gid, cardId, read.txns, fromUpload: false);
          done[st.gid] = true;
          report.parsed++;
          onChanged?.call();
        } catch (e) {
          report.errors.add('${st.bank.isEmpty ? 'statement' : st.bank} ${st.date}: $e');
        }
      }
    }
    // only a FULL run that mostly worked may claim "last successful sync"
    if (only == null && report.errors.length < usable.length) state.sync['last'] = _clock().toUtc().toIso8601String();
    report.finished = _clock();
    onChanged?.call();
    return report;
  }

  /// gid → card for every statement whose card is known (read, or set aside).
  Map<String, String> _ownerMap() {
    final m = <String, String>{for (final x in _view.statementList) x.gid: x.cardId};
    _obj('setAside').forEach((gid, cid) => m.putIfAbsent(gid, () => '$cid'));
    return m;
  }

  // ------------------------------------------------------------- uploads --

  /// Reads a statement PDF picked from Files. Every saved bank password is
  /// tried (the bank is only known once the PDF is open), then [extraPasswords].
  Future<UploadReport> readUpload({required String b64, required String fileName, List<String> extraPasswords = const []}) async {
    final all = <String>{};
    for (final v in _obj('pass').values) {
      for (final p in '$v'.split(RegExp(r'[\n,]+'))) {
        if (p.trim().isNotEmpty) all.add(p.trim());
      }
    }
    all.addAll(extraPasswords.map((p) => p.trim()).where((p) => p.isNotEmpty));
    final read = await engine.readUpload(b64: b64, fileName: fileName, passwords: all.toList(), categories: _categories);
    if (read.needPassword) return const UploadReport.locked();
    final d = read.dues;
    final cardId = cardForKey(read.key, read.bank, read.name);
    _applyCardFacts(cardId, d, read.network);
    final stmtDate = read.stmtDate;
    final gid = 'upload:$cardId:${asStr(d['to']) ?? stmtDate ?? fileName}';
    debug[gid] = StatementDebug(
      gid: gid,
      bank: read.bank.isEmpty ? 'upload' : read.bank,
      date: stmtDate ?? _today,
      subject: fileName,
      key: read.key,
      dues: d,
      txCount: read.txns.length,
      reader: read.reader,
      lines: read.lines,
      upload: true,
    );
    _putDue(gid, cardId, read.bank, d, stmtDate ?? asStr(d['to']) ?? _today);
    // OneCard rows imported before uploads carried a statement id: drop this
    // card's untagged rows inside the period so a re-upload replaces them
    final from = asStr(d['from']), to = asStr(d['to']);
    if (read.txns.isNotEmpty && read.bank == 'OneCard' && from != null && to != null) {
      state.txns.removeWhere((x) => x.stmtGid == null && x.cardId == cardId && x.date.compareTo(from) >= 0 && x.date.compareTo(to) <= 0);
    }
    final added = _putRows(gid, cardId, read.txns, fromUpload: true);
    onChanged?.call();
    final card = _view.cardById(cardId);
    final total = asNum(d['totalDue']);
    final due = asStr(d['dueDate']);
    final msg = StringBuffer('Read $fileName → ${card?.name ?? 'card'}: ')
      ..write(total != null ? 'due ${fmtInr(total)}' : 'no due found')
      ..write(due != null ? ', by ${fmtDate(due)}' : '')
      ..write(added > 0 ? ', ${plural(added, 'transaction')}' : '')
      ..write(card?.isClosed == true ? ' — this card is marked closed; it was read because you chose this file' : '');
    return UploadReport(message: msg.toString(), cardId: cardId, gid: gid, txns: added, bank: read.bank);
  }

  // ---------------------------------------------------------- shared steps --

  /// Which card a statement belongs to: by its card-number key (usually the
  /// last four), reusing a card whose known digits are a suffix match, else the
  /// single card of that bank, else a new card. A still-auto name ("Card ••…")
  /// is upgraded once the subject gives a product name.
  String cardForKey(String key, String bank, String name) {
    final map = state.gmailMap;
    final isDigits = RegExp(r'^\d{2,4}$').hasMatch(key);
    final digits = isDigits ? key : '????';
    String label() =>
        name.isNotEmpty ? (digits == '????' ? name : '$name ••$digits') : 'Card ••$digits${bank.isNotEmpty ? ' ($bank)' : ''}';
    bool exists(Object? id) => id is String && state.cards.any((c) => c.id == id);
    void touch(String id) {
      final i = state.cards.indexWhere((c) => c.id == id);
      if (i < 0) return;
      var c = state.cards[i];
      if (name.isNotEmpty && c.name.startsWith('Card ••')) c = c.copyWith(name: label());
      if (bank.isNotEmpty && (c.bank ?? '').isEmpty) c = c.copyWith(bank: bank);
      state.cards[i] = c;
    }

    final mapped = map[key];
    if (exists(mapped)) {
      touch(mapped as String);
      return mapped;
    }
    if (isDigits) {
      for (final k in map.keys) {
        if (k != key && RegExp(r'^\d{2,4}$').hasMatch(k) && (k.endsWith(key) || key.endsWith(k)) && exists(map[k])) {
          touch(map[k] as String);
          map[key] = map[k];
          return map[k] as String;
        }
      }
    }
    // no card number at all ("bank:OneCard"): reuse the bank's only card
    if (key.startsWith('bank:') && bank.isNotEmpty) {
      final same = state.cards.where((c) => c.bank == bank).toList();
      if (same.length == 1) {
        touch(same.first.id);
        map[key] = same.first.id;
        return same.first.id;
      }
    }
    final c = LedgerCard(id: newId(), name: label(), bank: bank, color: kCardColors[state.cards.length % kCardColors.length]);
    state.cards.add(c);
    map[key] = c.id;
    return c.id;
  }

  /// Facts the statement states about the card: its limit (unless typed in by
  /// hand), its cashback cap (only when none is set) and its network.
  void _applyCardFacts(String cardId, JsonMap d, String network) {
    final i = state.cards.indexWhere((c) => c.id == cardId);
    if (i < 0) return;
    var c = state.cards[i];
    final limit = asNum(d['creditLimit']);
    if (limit != null && limit > 0 && c.limitSrc != 'manual') c = c.copyWith(limit: limit);
    final cap = asNum(d['cashbackCap']);
    if (cap != null && cap > 0 && !((c.cbCap ?? 0) > 0)) c = c.copyWith(cbCap: cap);
    if (CardNetwork.isKey(network)) c = c.copyWith(networkAuto: network);
    state.cards[i] = c;
  }

  /// Replaces the statement's due (keeping a "paid" you recorded). Returns
  /// whether the statement had dues at all.
  bool _putDue(String gid, String cardId, String bank, JsonMap d, String stmtDate) {
    // as the web app: a statement with neither an amount nor a due date has no due
    if (d['totalDue'] == null && (asStr(d['dueDate']) ?? '').isEmpty) return false;
    final wasPaid = state.dues.where((x) => x.gid == gid).any((x) => x.paid);
    state.dues.removeWhere((x) => x.gid == gid);
    state.dues.add(
      Due.fromJson({
        'id': newId(),
        'gid': gid,
        'cardId': cardId,
        'bank': bank,
        'totalDue': d['totalDue'],
        'minDue': d['minDue'],
        'dueDate': d['dueDate'],
        'from': d['from'],
        'to': d['to'],
        'summary': d['summary'],
        'cashback': d['cashbackEarned'],
        'points': d['points'],
        'pointsTotal': d['pointsTotal'],
        'spends': d['spends'],
        'spendsSrc': d['spendsSrc'],
        'fees': d['fees'],
        'stmtDate': stmtDate,
        'paid': wasPaid,
      }),
    );
    return true;
  }

  /// Replaces the statement's rows. A row already imported from a DIFFERENT
  /// statement (a boundary row two cycles share) is skipped; "spent for" and
  /// receipts carry over to the re-read rows. Returns how many were added.
  int _putRows(String gid, String cardId, List<JsonMap> txns, {required bool fromUpload}) {
    final shares = _shareSnapshot(state.txns.where((x) => x.stmtGid == gid));
    if (txns.isNotEmpty) state.txns.removeWhere((x) => x.stmtGid == gid);
    final seenElsewhere = _otherStmtDups(cardId, gid);
    final now = _clock().millisecondsSinceEpoch;
    final v = _view;
    var added = 0;
    for (final t in txns) {
      final amount = asNumOr(t['amount'], 0);
      final date = asStr(t['date']) ?? _today;
      final desc = asStr(t['desc']) ?? '';
      if (seenElsewhere(date, amount, desc)) continue;
      final kind = asStr(t['kind']);
      final spend = kind != TxnKind.payment && kind != TxnKind.cashback;
      final given = asStr(t['categoryId']) ?? '';
      var row = Txn.fromJson({
        'id': newId(),
        'stmtGid': gid,
        'created': now,
        'date': date,
        'amount': amount,
        'desc': desc,
        'cardId': cardId,
        'cashback': asNumOr(t['cashback'], 0),
        'kind': ?kind,
        'paid': kind != TxnKind.spend,
        'categoryId': fromUpload && given.isNotEmpty ? given : (spend ? v.categorize(desc) : ''),
      });
      row = _restoreShare(shares, row);
      state.txns.add(row);
      added++;
    }
    return added;
  }

  static String _shareKey(Txn t) => [t.cardId, t.date, t.amount.toStringAsFixed(2), t.desc.trim().toLowerCase()].join('|');

  Map<String, ({String forId, String rcptId, String id})> _shareSnapshot(Iterable<Txn> rows) => {
    for (final t in rows)
      if (t.forId.isNotEmpty || t.rcptId.isNotEmpty) _shareKey(t): (forId: t.forId, rcptId: t.rcptId, id: t.id),
  };

  Txn _restoreShare(Map<String, ({String forId, String rcptId, String id})> m, Txn t) {
    if (m.isEmpty) return t;
    final k = _shareKey(t);
    final prev = m.remove(k); // one old row settles exactly one new row
    if (prev == null) return t;
    final i = state.rcpts.indexWhere((r) => r.id == prev.rcptId);
    if (i >= 0) {
      final r = state.rcpts[i];
      state.rcpts[i] = Receipt.fromJson({...r.toJson(), 'txnIds': r.txnIds.map((id) => id == prev.id ? t.id : id).toList()});
    }
    return t.copyWith(forId: prev.forId, rcptId: prev.rcptId);
  }

  /// Rows of this card already imported from other statements, counted, so a
  /// row repeated inside one statement is still kept.
  bool Function(String date, double amount, String desc) _otherStmtDups(String cardId, String gid) {
    String key(String date, double amount, String desc) => '$date|${(amount * 100 + 0.5).floor()}|$desc';
    final pool = <String, int>{};
    for (final x in state.txns) {
      if (x.cardId != cardId || x.stmtGid == gid) continue;
      final k = key(x.date, x.amount, x.desc);
      pool[k] = (pool[k] ?? 0) + 1;
    }
    return (date, amount, desc) {
      final k = key(date, amount, desc);
      final c = pool[k] ?? 0;
      if (c == 0) return false;
      pool[k] = c - 1;
      return true;
    };
  }
}
