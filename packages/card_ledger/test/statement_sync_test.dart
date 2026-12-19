import 'dart:typed_data';

import 'package:card_ledger/card_ledger.dart';
import 'package:card_ledger/src/statements/statement_endpoint.dart';
import 'package:card_ledger/src/ui/statements_screen.dart' show statementAlerts;
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the Gmail Apps Script.
class FakeEndpoint implements StatementEndpoint {
  FakeEndpoint(this.emails, this.payloads);
  final List<StatementEmail> emails;
  final Map<String, StatementPayload> payloads;
  final List<String> fetched = [];
  int lastDays = 0;
  Object? listError;

  @override
  Future<List<StatementEmail>> listStatements({required String url, required String token, required int days}) async {
    lastDays = days;
    if (listError != null) throw listError!;
    return emails;
  }

  @override
  Future<StatementPayload> fetchStatement({required String url, required String token, required String gid}) async {
    fetched.add(gid);
    return payloads[gid] ?? const StatementPayload(b64: 'AAAA');
  }
}

/// Stands in for the WebView engine: answers per statement subject.
class FakeEngine implements StatementEngine {
  FakeEngine(this.reads, {this.version = 26});
  final Map<String, StatementRead> reads; // by subject (gmail) or file name (upload)
  final int version;
  final List<List<String>> passwordsSeen = [];
  final List<String> readSubjects = [];

  @override
  Future<int> parserVersion() async => version;

  @override
  Future<StatementRead> readGmail({
    String? b64,
    String? html,
    String? text,
    required List<String> passwords,
    required String bank,
    required String subject,
    required String date,
    required List<JsonMap> categories,
  }) async {
    passwordsSeen.add(passwords);
    readSubjects.add(subject);
    return reads[subject] ?? StatementRead();
  }

  @override
  Future<StatementRead> readUpload({required String b64, required String fileName, required List<String> passwords, required List<JsonMap> categories}) async {
    passwordsSeen.add(passwords);
    return reads[fileName] ?? StatementRead();
  }

  @override
  void dispose() {}
}

const subj = 'Your Amazon Pay ICICI Bank Credit Card Statement for the period ending XX34';

StatementRead iciciRead({List<JsonMap>? txns, double? total = 6700}) => StatementRead(
      dues: {'totalDue': total, 'minDue': 335, 'dueDate': '2026-12-02', 'from': '2026-10-13', 'to': '2026-11-12', 'creditLimit': 150000, 'cashbackEarned': 120, 'summary': null},
      txns: txns ??
          [
            {'date': '2026-10-15', 'amount': 450, 'desc': 'SWIGGY BANGALORE', 'cashback': 0, 'kind': 'spend'},
            {'date': '2026-11-05', 'amount': -4000, 'desc': 'PAYMENT RECEIVED', 'cashback': 0, 'kind': 'payment'},
          ],
      key: '1234',
      name: 'Amazon Pay ICICI Bank Credit Card',
      network: 'visa',
    );

LedgerState freshState() {
  final s = LedgerState.normalize({
    'cards': [],
    'txns': [],
    'sync': {
      'accounts': [
        {'label': 'Main', 'url': 'https://script.google.com/macros/s/X/exec', 'token': 't0k', 'last': ''},
      ],
      'last': '',
    },
    'stmt': {
      'pass': {'ICICI': 'OLDPASS, NEWPASS'},
      'since': '2026-10-01',
    },
  }, today: '2026-12-18').state;
  return s;
}

StatementSyncer syncer(LedgerState s, FakeEngine e, FakeEndpoint ep) =>
    StatementSyncer(state: s, engine: e, endpoint: ep, clock: () => DateTime(2026, 12, 18, 10));

void main() {
  test('first sync creates the card, its due and its rows', () async {
    final s = freshState();
    final ep = FakeEndpoint([
      const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI', hasPdf: true),
      const StatementEmail(gid: 'g2', date: '2026-11-15', subject: 'Your savings account e-statement', bank: 'ICICI', hasPdf: true),
    ], {});
    final e = FakeEngine({subj: iciciRead()});
    final r = await syncer(s, e, ep).run();

    expect(r.parsed, 1);
    expect(r.duesFound, 1);
    expect(r.newTxns, 2);
    expect(ep.fetched, ['g1']); // the savings e-statement is not a card statement
    expect(e.passwordsSeen.single, ['OLDPASS', 'NEWPASS']);
    final card = s.cards.single;
    expect(card.name, 'Amazon Pay ICICI Bank Credit Card ••1234');
    expect(card.bank, 'ICICI');
    expect(card.limit, 150000);
    expect(card.networkAuto, 'visa');
    expect(s.gmailMap['1234'], card.id);
    final due = s.dues.single;
    expect(due.gid, 'g1');
    expect(due.totalDue, 6700);
    expect(due.minDue, 335);
    expect(due.stmtDate, '2026-11-12');
    expect(due.cashback, 120);
    final swiggy = s.txns.firstWhere((t) => t.desc.startsWith('SWIGGY'));
    expect(swiggy.categoryId, 'cat-food');
    expect(swiggy.stmtGid, 'g1');
    expect(swiggy.toJson()['paid'], false); // purchases start unpaid, as on the web
    final pay = s.txns.firstWhere((t) => t.kind == 'payment');
    expect(pay.categoryId, '');
    expect(pay.toJson()['paid'], true);
    expect((s.stmt['done'] as Map)['g1'], true);
    expect(s.stmt['banks'], contains('ICICI'));
    expect(s.stmt['pv'], 26);
    expect(s.sync['last'], isNotEmpty);
    expect(ep.lastDays, 86); // reaches back to `since` (1 Oct) plus a week
  });

  test('a second sync reads nothing new', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    final e = FakeEngine({subj: iciciRead()});
    await syncer(s, e, ep).run();
    final r = await syncer(s, e, ep).run();
    expect(r.parsed, 0);
    expect(r.summary, 'Nothing new — all statements already read');
    expect(ep.fetched.length, 1);
  });

  test('a statement with a total but no minimum is read again until it heals', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    final partial = StatementRead(dues: {'totalDue': 6700, 'minDue': null, 'dueDate': '2026-12-02'}, key: '1234', name: 'X Credit Card');
    await syncer(s, FakeEngine({subj: partial}), ep).run();
    final r = await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(r.parsed, 1);
    expect(s.dues.single.minDue, 335);
  });

  test('a locked PDF without its password is reported and retried next time', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    final r = await syncer(s, FakeEngine({subj: StatementRead(needPassword: true)}), ep).run();
    expect(r.needPassword, {'ICICI'});
    expect(r.parsed, 0);
    expect((s.stmt['done'] as Map).containsKey('g1'), isFalse);
    expect(r.summary, contains('PDF password missing or wrong'));
    final again = await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(again.parsed, 1);
  });

  test('re-reading a statement keeps "paid", "spent for" and the receipt', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    final e = FakeEngine({subj: iciciRead()});
    await syncer(s, e, ep).run();
    // mark the due paid, the Swiggy row as Ravi's, settled by a receipt
    s.dues[0] = s.dues[0].copyWith(paid: true);
    s.people.add(const Person(id: 'p1', name: 'Ravi'));
    final i = s.txns.indexWhere((t) => t.desc.startsWith('SWIGGY'));
    final oldId = s.txns[i].id;
    s.rcpts.add(Receipt(id: 'r1', personId: 'p1', date: '2026-11-20', amount: 450, settles: 450, txnIds: [oldId]));
    s.txns[i] = s.txns[i].copyWith(forId: 'p1', rcptId: 'r1');

    final r = await syncer(s, e, ep).run(only: {'g1'});
    expect(r.parsed, 1);
    expect(r.scoped, isTrue);
    expect(s.dues.single.paid, isTrue);
    expect(s.txns.length, 2); // replaced, not duplicated
    final swiggy = s.txns.firstWhere((t) => t.desc.startsWith('SWIGGY'));
    expect(swiggy.id, isNot(oldId));
    expect(swiggy.forId, 'p1');
    expect(swiggy.rcptId, 'r1');
    expect(s.rcpts.single.txnIds, [swiggy.id]);
  });

  test('statements of a closed card are left unread', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    s.cards[0] = s.cards[0].copyWith(closed: '2026-12-01');
    ep.emails.add(const StatementEmail(gid: 'g9', date: '2026-12-12', subject: subj, bank: 'ICICI'));
    // a statement whose card is only known after reading it is set aside too
    final r = await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(r.setAside, 1);
    expect(r.parsed, 0);
    expect((s.stmt['setAside'] as Map)['g9'], s.cards[0].id);
    expect(s.dues.length, 1);
    // and on the next sync it is not even fetched
    final fetchedBefore = ep.fetched.length;
    await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(ep.fetched.length, fetchedBefore);
  });

  test('a parser upgrade re-reads everything once', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    await syncer(s, FakeEngine({subj: iciciRead()}, version: 26), ep).run();
    final r = await syncer(s, FakeEngine({subj: iciciRead()}, version: 27), ep).run();
    expect(r.parsed, 1);
    expect(s.stmt['pv'], 27);
    expect(s.txns.length, 2);
  });

  test('statements older than "read from" are skipped', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'old', date: '2026-09-12', subject: subj, bank: 'ICICI')], {});
    final r = await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(r.parsed, 0);
    expect(ep.fetched, isEmpty);
  });

  test('a row another statement already imported is skipped; repeats within one are kept', () async {
    final s = freshState();
    final row = {'date': '2026-11-11', 'amount': 99, 'desc': 'NETFLIX', 'cashback': 0, 'kind': 'spend'};
    const subj2 = 'Your Amazon Pay ICICI Bank Credit Card Statement December';
    final ep = FakeEndpoint([
      const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI'),
      const StatementEmail(gid: 'g2', date: '2026-12-12', subject: subj2, bank: 'ICICI'),
    ], {});
    final e = FakeEngine({
      subj: iciciRead(txns: [row, row]),
      subj2: iciciRead(txns: [row, {'date': '2026-12-01', 'amount': 10, 'desc': 'X', 'kind': 'spend'}]),
    });
    final r = await syncer(s, e, ep).run();
    expect(r.newTxns, 3); // 2 repeats from g1 + the new row from g2 (the shared one skipped)
    expect(s.txns.where((t) => t.desc == 'NETFLIX').length, 2);
  });

  test('an email-only statement (no PDF) marks its bank as needing no password', () async {
    final s = freshState();
    const oneSubj = 'Your OneCard statement is ready';
    final ep = FakeEndpoint([const StatementEmail(gid: 'o1', date: '2026-11-20', subject: oneSubj, bank: 'OneCard')], {
      'o1': const StatementPayload(noPdf: true, html: '<p>x</p>', text: 'x'),
    });
    final e = FakeEngine({oneSubj: StatementRead(noPdf: true, dues: {'totalDue': 2345, 'minDue': 200, 'dueDate': '2026-12-05'}, key: 'bank:OneCard')});
    final r = await syncer(s, e, ep).run();
    expect(r.parsed, 1);
    expect((s.stmt['nopdf'] as Map)['OneCard'], true);
    expect(s.cards.single.name, 'Card ••???? (OneCard)');
    expect(s.dues.single.totalDue, 2345);
  });

  test('cards are matched by a suffix of their digits, or by being the bank’s only card', () {
    final s = freshState();
    final sy = syncer(s, FakeEngine({}), FakeEndpoint([], {}));
    final a = sy.cardForKey('34', 'ICICI', '');
    expect(s.cards.single.name, 'Card ••34 (ICICI)');
    expect(sy.cardForKey('1234', 'ICICI', 'Amazon Pay ICICI Bank Credit Card'), a);
    expect(s.cards.single.name, 'Amazon Pay ICICI Bank Credit Card ••1234'); // auto name upgraded
    expect(sy.cardForKey('bank:ICICI', 'ICICI', ''), a); // the bank's only card
    sy.cardForKey('9876', 'ICICI', '');
    expect(sy.cardForKey('bank:ICICI', 'ICICI', ''), a); // the mapping is remembered, as on the web
    // with two cards of a bank and no mapping yet, a bank-only key cannot pick one
    sy.cardForKey('5555', 'Axis', '');
    final axis2 = sy.cardForKey('6666', 'Axis', '');
    final viaBank = sy.cardForKey('bank:Axis', 'Axis', '');
    expect(viaBank, isNot(axis2));
    expect(s.cards.length, 5);
  });

  test('a hand-typed limit is never overwritten by a statement', () async {
    final s = freshState();
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-11-12', subject: subj, bank: 'ICICI')], {});
    s.cards.add(const LedgerCard(id: 'c1', name: 'Mine', color: '#2a78d6', limit: 99000, limitSrc: 'manual'));
    s.gmailMap['1234'] = 'c1';
    await syncer(s, FakeEngine({subj: iciciRead()}), ep).run();
    expect(s.cards.single.limit, 99000);
  });

  test('a connection that fails is reported by name, and "last synced" is not claimed', () async {
    final s = freshState();
    final ep = FakeEndpoint([], {})..listError = const StatementEndpointException('bad token');
    final r = await syncer(s, FakeEngine({}), ep).run();
    expect(r.errors.single, 'Main: bad token');
    expect(s.sync['last'], '');
    expect(r.headline, 'Statement sync failed — see Statement sync');
  });

  test('no connection configured', () async {
    final s = LedgerState.empty();
    final r = await syncer(s, FakeEngine({}), FakeEndpoint([], {})).run();
    expect(r.noConnection, isNotNull);
  });

  test('a PDF read from Files becomes an "upload:" statement', () async {
    final s = freshState();
    final e = FakeEngine({
      'nov.pdf': StatementRead(
        bank: 'ICICI',
        stmtDate: '2026-11-12',
        dues: {'totalDue': 6700, 'minDue': 335, 'dueDate': '2026-12-02', 'from': '2026-10-13', 'to': '2026-11-12'},
        txns: [
          {'date': '2026-10-15', 'amount': 450, 'desc': 'SOMETHING', 'kind': 'spend', 'categoryId': 'cat-shop'},
        ],
        key: '1234',
      ),
    });
    final u = await syncer(s, e, FakeEndpoint([], {})).readUpload(b64: 'AAAA', fileName: 'nov.pdf');
    expect(u.gid, 'upload:${s.cards.single.id}:2026-11-12');
    expect(s.dues.single.stmtDate, '2026-11-12');
    expect(s.txns.single.categoryId, 'cat-shop'); // the reader's own tag wins on uploads
    expect(e.passwordsSeen.single, containsAll(['OLDPASS', 'NEWPASS'])); // every saved password is tried
    expect(u.message, contains('due ₹6,700'));
  });

  test('the controller runs a sync, saves, and remembers the report', () async {
    final storage = MemoryLedgerStorage();
    final c = CardLedgerController(
      storage: storage,
      clock: () => DateTime(2026, 12, 18, 10),
      statementEngine: () => FakeEngine({subj: iciciRead()}),
      statementEndpoint: FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI')], {}),
    );
    await c.load();
    c.saveSyncAccount(label: 'Main', url: 'https://script.google.com/x/exec', token: 't');
    c.setStmtPassword('ICICI', 'PW1');
    final r = await c.syncStatements();
    expect(r.parsed, 1);
    expect(c.syncing, isFalse);
    expect(c.lastSyncReport, same(r));
    expect(c.lastSync, isNotNull);
    expect(c.banksMissingPassword, isEmpty);
    expect(c.statementDebug['g1'], isNotNull);
    expect(c.gidsForCard(c.state.cards.single.id), ['g1']);
    await c.flush();
    expect(storage.data, contains('"g1"'));

    storage.binaries['Documents/nov.pdf'] = Uint8List.fromList([1, 2, 3]);
    final files = await c.listStatementPdfs();
    expect(files.single.name, 'nov.pdf');
  });

  test('a locked upload asks for its password, then remembers it for the bank', () async {
    final storage = MemoryLedgerStorage();
    final engine = LockedUploadEngine();
    final c = CardLedgerController(storage: storage, clock: () => DateTime(2026, 12, 18, 10), statementEngine: () => engine);
    await c.load();

    final first = await c.uploadStatement(b64: 'AAAA', fileName: 'onecard-nov.pdf');
    expect(first.needPassword, isTrue);
    expect(c.state.cards, isEmpty);

    final wrong = await c.uploadStatement(b64: 'AAAA', fileName: 'onecard-nov.pdf', password: 'nope');
    expect(wrong.needPassword, isTrue);

    final ok = await c.uploadStatement(b64: 'AAAA', fileName: 'onecard-nov.pdf', password: 'SECRET1');
    expect(ok.needPassword, isFalse);
    expect(ok.bank, 'OneCard');
    expect(c.state.dues.single.gid, startsWith('upload:'));
    expect(c.stmtPassword('OneCard'), 'SECRET1'); // remembered for next time
    expect(c.lastUploadMessage, startsWith('✓ Read onecard-nov.pdf'));

    // next time the saved password opens it without asking
    final again = await c.uploadStatement(b64: 'AAAA', fileName: 'onecard-nov.pdf');
    expect(again.needPassword, isFalse);
    expect(engine.lastPasswords, contains('SECRET1'));
    expect(c.syncing, isFalse);
  });

  test('a saved password that stops working is flagged; saving a new one clears it', () async {
    final c = CardLedgerController(
      storage: MemoryLedgerStorage(),
      clock: () => DateTime(2026, 12, 18, 10),
      statementEngine: () => FakeEngine({subj: StatementRead(needPassword: true)}),
      statementEndpoint: FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI')], {}),
    );
    await c.load();
    c.saveSyncAccount(label: 'Main', url: 'https://script.google.com/x/exec', token: 't');
    c.setStmtPassword('ICICI', 'OLDPW');
    await c.syncStatements();
    expect(c.banksWithFailingPassword, ['ICICI']); // the bank changed it
    expect(c.banksMissingPassword, isEmpty); // saved, so not "missing"
    expect(statementAlerts(c).map((a) => a.action), contains('Update password'));

    c.setStmtPassword('ICICI', ' OLDPW ,NEWPW,, ');
    expect(c.stmtPassword('ICICI'), 'OLDPW, NEWPW'); // tidied
    expect(c.banksWithFailingPassword, isEmpty);
    expect(statementAlerts(c).map((a) => a.action), isNot(contains('Update password')));
  });

  test('every bank with a saved password is listed, and can be removed', () async {
    final c = CardLedgerController(storage: MemoryLedgerStorage(), clock: () => DateTime(2026, 12, 18, 10));
    await c.load();
    // a bank added by hand before any sync found it
    c.setStmtPassword('Axis', 'AX1');
    expect(c.statementBanks, contains('Axis'));
    // an email-only bank (no PDF) still lists once a password is saved for its uploads
    c.state.stmt['nopdf'] = {'OneCard': true};
    c.state.stmt['banks'] = [...c.statementBanks, 'OneCard'];
    expect(c.statementBanks, isNot(contains('OneCard')));
    c.setStmtPassword('OneCard', 'ONE1');
    expect(c.statementBanks, containsAll(['Axis', 'OneCard']));
    expect(c.banksMissingPassword, isEmpty);

    c.removeStmtPassword('OneCard');
    expect(c.stmtPassword('OneCard'), '');
    expect(c.statementBanks, isNot(contains('OneCard'))); // email-only again
    c.removeStmtPassword('Axis');
    expect(c.statementBanks, isEmpty); // gone, not left behind as "missing"
    expect(c.banksMissingPassword, isEmpty);
  });
}

/// Opens the PDF only when SECRET1 is among the passwords tried.
class LockedUploadEngine extends FakeEngine {
  LockedUploadEngine() : super({});
  List<String> lastPasswords = [];
  @override
  Future<StatementRead> readUpload({required String b64, required String fileName, required List<String> passwords, required List<JsonMap> categories}) async {
    lastPasswords = passwords;
    if (!passwords.contains('SECRET1')) return StatementRead(needPassword: true);
    return StatementRead(
      bank: 'OneCard',
      stmtDate: '2026-11-20',
      dues: {'totalDue': 2345, 'minDue': 200, 'dueDate': '2026-12-05', 'from': '2026-10-21', 'to': '2026-11-20'},
      txns: [
        {'date': '2026-11-02', 'amount': 500, 'desc': 'ZOMATO', 'kind': 'spend', 'categoryId': 'cat-food'},
      ],
      key: '4321',
      name: 'OneCard Credit Card',
    );
  }
}
