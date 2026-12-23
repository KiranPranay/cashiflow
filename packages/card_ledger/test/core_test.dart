import 'dart:convert';

import 'package:card_ledger/core.dart';
import 'package:flutter_test/flutter_test.dart';

LedgerState stateOf(Map<String, dynamic> j, {String today = '2026-12-18'}) =>
    LedgerState.normalize(j, today: today).state;

void main() {
  group('format', () {
    test('rupees use en-IN grouping and show paise only when material', () {
      expect(fmtInr(18432.5), '₹18,432.50');
      expect(fmtInr(1234567), '₹12,34,567');
      expect(fmtInr(999), '₹999');
      expect(fmtInr(0), '₹0');
      expect(fmtInr(-500), '−₹500');
      expect(fmtInr(100000.004), '₹1,00,000');
    });
    test('compact and approximate forms', () {
      expect(fmtShort(150000), '₹1.5L');
      expect(fmtShort(200000), '₹2L');
      expect(fmtShort(4500), '₹4.5k');
      expect(fmtApprox(177000), '₹1.77L');
      expect(fmtApprox(45000), '₹45k');
      expect(fmtApprox(45250), '₹45.3k');
      expect(fmtApprox(800), '₹800');
    });
    test('dates and months', () {
      expect(fmtDate('2025-12-24'), '24 Dec ’25');
      expect(monthLabel('2026-01'), 'Jan 2026');
      expect(shiftMonth('2026-01', -1), '2025-12');
      expect(shiftMonth('2025-12', 1), '2026-01');
      expect(daysBetween('2026-12-18', '2026-12-25'), 7);
      expect(daysBetween('2026-12-18', '2026-12-17'), -1);
      expect(relWhen(-2), '2 days overdue');
      expect(relWhen(0), 'Due today');
    });
  });

  group('paste import', () {
    test('reads the formats the web app reads', () {
      final r = parsePaste('11-Dec\t212.11\tCompany · Panas\n'
          '24/12/2025\t1,068.00\tRented Electronics\n'
          '2025-12-24\t5,000.00\tCred gold\t50\n'
          'nonsense line', 2025);
      expect(r.good.length, 3);
      expect(r.bad, ['nonsense line']);
      expect(r.good[0].date, '2025-12-11');
      expect(r.good[0].amount, 212.11);
      expect(r.good[1].amount, 1068);
      expect(r.good[2].cashback, 50);
      expect(r.good[2].desc, 'Cred gold');
    });
    test('comma-split amounts are rejoined', () {
      final r = parsePaste('24/12/2025,1,068.00,Rented Electronics', 2025);
      expect(r.good.single.amount, 1068);
      expect(r.good.single.desc, 'Rented Electronics');
    });
    test('bracketed amounts are negative', () {
      expect(parseAmount('(500)'), -500);
      expect(parseAmount('₹ 1,234.50'), 1234.5);
      expect(parseAmount('abc'), isNull);
    });
  });

  group('state and backups', () {
    final webBackup = {
      'cards': [
        {'id': 'c1', 'name': 'Amazon Pay ICICI ••1234', 'color': '#2a78d6', 'bank': 'ICICI Bank', 'limit': 200000, 'limitSrc': 'statement', 'futureField': {'x': 1}},
        {'id': 'c2', 'name': '', 'color': 'javascript:alert(1)', 'closed': true},
      ],
      'txns': [
        {'id': 't1', 'cardId': 'c1', 'date': '2026-12-02', 'amount': 1200, 'desc': 'Swiggy', 'cashback': 60, 'kind': 'spend', 'stmtGid': 'g1', 'gmailId': 'm1', 'created': 1, 'paid': false},
        {'id': 't2', 'cardId': 'c1', 'date': 'garbage', 'amount': 'x', 'desc': 'Broken', 'created': '2026-11-03T10:00:00Z'},
        42,
      ],
      'dues': [
        {'id': 'd1', 'gid': 'g1', 'cardId': 'c1', 'bank': 'ICICI', 'totalDue': 18432.5, 'minDue': 922, 'dueDate': '2026-12-22', 'stmtDate': '2026-12-01', 'paid': false,
         'summary': {'prevBalance': 1000, 'payments': 1000, 'purchases': 18432.5}, 'spends': 18432.5, 'spendsSrc': 'summary', 'parserVersion': 7},
      ],
      'sync': {'accounts': [{'label': 'Main', 'url': 'https://script.google.com/x', 'token': 'secret', 'last': ''}], 'last': ''},
      'stmt': {'pass': {'ICICI': 'ABCD0101'}, 'done': {'g1': true}, 'banks': ['ICICI'], 'since': '2026-07-01'},
      'gmailMap': {'1234': 'c1'},
      'ui': {'theme': 'dark', 'autoBackup': 'bogus'},
      'meta': {'schema': 3, 'lastBackup': '2026-12-10T05:00:00.000Z'},
      'somethingNew': [1, 2, 3],
    };

    test('normalize repairs fields in place and never drops records for them', () {
      final r = LedgerState.normalize(jsonDecode(jsonEncode(webBackup)) as Map<String, dynamic>, today: '2026-12-18');
      final s = r.state;
      expect(s.cards.length, 2);
      expect(s.cards[1].name, 'Card 2');
      expect(s.cards[1].color, kCardColors[1]);
      expect(s.cards[1].closed, '2026-12-18'); // a bare `true` keeps it closed, dated today
      expect(s.txns.length, 2); // the non-object 42 is the only thing dropped
      expect(s.txns[1].date, '2026-11-03');
      expect(s.txns[1].amount, 0);
      expect(r.repairNote, contains('repaired'));
      expect(r.repairNote, contains('1 unreadable record dropped'));
      expect(s.ui.containsKey('autoBackup'), isFalse);
      expect(s.categories.length, kDefaultCategories.length);
    });

    test('a round trip keeps every field the phone does not use', () {
      final s = stateOf(jsonDecode(jsonEncode(webBackup)) as Map<String, dynamic>);
      final out = jsonDecode(s.encode()) as Map<String, dynamic>;
      expect(out['somethingNew'], [1, 2, 3]);
      expect(out['sync']['accounts'][0]['token'], 'secret');
      expect(out['stmt']['pass']['ICICI'], 'ABCD0101');
      expect(out['gmailMap']['1234'], 'c1');
      expect(out['cards'][0]['futureField'], {'x': 1});
      expect(out['cards'][0]['limit'], 200000);
      expect(out['cards'][0]['limit'], isA<int>()); // written like JavaScript writes it
      expect(out['txns'][0]['gmailId'], 'm1');
      expect(out['txns'][0]['paid'], false);
      expect(out['dues'][0]['parserVersion'], 7);
      expect(out['dues'][0]['totalDue'], 18432.5);
      expect(out['dues'][0]['summary']['prevBalance'], 1000);
      // and a second pass is stable
      final again = jsonDecode(stateOf(out).encode());
      expect(again, out);
    });

    test('old single-endpoint sync shape migrates', () {
      final s = stateOf({'cards': [], 'txns': [], 'sync': {'url': 'https://x', 'token': 't', 'last': 'L'}});
      expect(s.sync['accounts'], [
        {'label': '', 'url': 'https://x', 'token': 't', 'last': 'L'}
      ]);
    });

    test('validateBackup refuses what it cannot load', () {
      expect(validateBackup([]), isNotNull);
      expect(validateBackup({'cards': []}), contains('"cards" and "txns"'));
      expect(validateBackup({'cards': [], 'txns': [], 'meta': {'schema': 9}}), contains('newer version'));
      expect(validateBackup({'cards': [], 'txns': [], 'dues': {}}), '"dues" should be a list');
      expect(validateBackup({'cards': [], 'txns': []}), isNull);
    });
  });

  group('dues', () {
    LedgerState s0() => stateOf({
          'cards': [
            {'id': 'a', 'name': 'Card A ••1111', 'color': '#2a78d6', 'limit': 100000},
            {'id': 'b', 'name': 'Card B', 'color': '#008300'},
            {'id': 'c', 'name': 'Card C', 'color': '#008300'},
            {'id': 'd', 'name': 'Card D', 'color': '#008300'},
          ],
          'txns': [],
          'dues': [
            {'id': '1', 'gid': 'ga-old', 'cardId': 'a', 'totalDue': 900, 'dueDate': '2026-11-20', 'stmtDate': '2026-11-01'},
            {'id': '2', 'gid': 'ga', 'cardId': 'a', 'totalDue': 5000, 'minDue': 250, 'dueDate': '2026-12-15', 'stmtDate': '2026-12-01'},
            {'id': '3', 'gid': 'gb', 'cardId': 'b', 'totalDue': 2000, 'dueDate': '2026-12-22', 'stmtDate': '2026-12-02'},
            {'id': '4', 'gid': 'gc', 'cardId': 'c', 'totalDue': null, 'dueDate': '2026-12-30', 'stmtDate': '2026-12-03'},
          ],
        });

    test('buckets and the payment picture', () {
      final v = LedgerView(s0(), '2026-12-18');
      expect(v.latestStmtByCard['a']!.id, '2');
      expect(v.dueBucket(v.latestStmtByCard['a']!), DueBucket.overdue);
      expect(v.dueBucket(v.latestStmtByCard['b']!), DueBucket.soon);
      expect(v.dueBucket(v.latestStmtByCard['c']!), DueBucket.unknown);
      final p = v.paymentPicture();
      expect(p.known, 7000);
      expect(p.overdueTotal, 5000);
      expect(p.nextDate, '2026-12-22');
      expect(p.nextTotal, 2000);
      expect(p.unreadable, 1);
      expect(p.noStatement, 1); // card D
      final board = v.duesBoard();
      expect(board[DueBucket.overdue]!.single.id, '2');
    });

    test('a paid statement is settled and stops counting', () {
      final s = s0();
      s.dues[1] = s.dues[1].copyWith(paid: true);
      final v = LedgerView(s, '2026-12-18');
      expect(v.dueBucket(v.latestStmtByCard['a']!), DueBucket.done);
      expect(v.paymentPicture().known, 2000);
    });

    test('spend check flags rows that do not add up', () {
      final s = stateOf({
        'cards': [{'id': 'a', 'name': 'A', 'color': '#2a78d6'}],
        'txns': [
          {'id': 't', 'cardId': 'a', 'date': '2026-12-01', 'amount': 900, 'kind': 'spend', 'stmtGid': 'g'},
        ],
        'dues': [
          {'id': 'd', 'gid': 'g', 'cardId': 'a', 'totalDue': 1000, 'stmtDate': '2026-12-01', 'spends': 1000, 'spendsSrc': 'spends'},
          {'id': 'e', 'gid': 'h', 'cardId': 'a', 'totalDue': 1000, 'stmtDate': '2026-11-01', 'spends': 500, 'spendsSrc': 'guess'},
        ],
      });
      final v = LedgerView(s, '2026-12-18');
      final chk = v.stmtSpendCheck(s.dues[0])!;
      expect(chk.off, -100);
      expect(v.stmtSpendCheck(s.dues[1])!.none, isTrue);
    });
  });

  group('cards', () {
    test('calendar cashback-cap quarters', () {
      const card = LedgerCard(id: 'x', name: 'X', color: '#2a78d6', cbCap: 4000);
      final v = LedgerView(LedgerState.empty(), '2026-12-18');
      final w = v.capQuarter(card);
      expect(w.from, '2026-10-01');
      expect(w.to, '2027-01-01');
      expect(w.label, 'Oct–Dec 2026');
      final jan = v.capQuarter(const LedgerCard(id: 'x', name: 'X', color: '#2a78d6', cbCap: 1, cbCapFrom: 1), '2026-12-18');
      expect(jan.from, '2026-11-01');
      expect(jan.endsOn, '2027-01-31');
      expect(jan.label, 'Nov 2026–Jan 2027');
    });

    test('statement-cycle cap quarter follows the statement day', () {
      const card = LedgerCard(id: 'x', name: 'X', color: '#2a78d6', cbCap: 1, cbCapDay: 15);
      final w = LedgerView(LedgerState.empty(), '2026-12-18').capQuarter(card);
      expect(w.from, '2026-12-16');
      expect(w.endsOn, '2027-03-15');
    });

    test('cap counts earned cashback only, inside the quarter, on named merchants', () {
      final s = stateOf({
        'cards': [{'id': 'x', 'name': 'Flipkart Axis', 'color': '#2a78d6', 'cbCap': 100, 'cbCapKeys': ['flipkart']}],
        'txns': [
          {'id': '1', 'cardId': 'x', 'date': '2026-11-02', 'amount': 2000, 'desc': 'FLIPKART', 'cashback': 75},
          {'id': '2', 'cardId': 'x', 'date': '2026-11-03', 'amount': 500, 'desc': 'Swiggy', 'cashback': 7},
          {'id': '3', 'cardId': 'x', 'date': '2026-11-05', 'amount': 0, 'desc': 'Cashback', 'cashback': 300, 'kind': 'cashback'},
          {'id': '4', 'cardId': 'x', 'date': '2026-09-30', 'amount': 2000, 'desc': 'flipkart', 'cashback': 75},
          {'id': '5', 'cardId': 'x', 'date': '2026-12-01', 'amount': 1000, 'desc': 'Flipkart', 'cashback': 30},
        ],
      });
      final st = LedgerView(s, '2026-12-18').capCashback(s.cards.single);
      expect(st.counted, 105);
      expect(st.outside, 7);
      expect(st.reached, isTrue);
      expect(st.daysLeft, 14);
    });

    test('fee year and waiver spend', () {
      final s = stateOf({
        'cards': [{'id': 'x', 'name': 'X', 'color': '#2a78d6', 'annualFee': 1500, 'feeGst': true, 'waiverSpend': 300000, 'feeMonth': 4, 'feeDay': 12}],
        'txns': [
          {'id': '1', 'cardId': 'x', 'date': '2026-04-12', 'amount': 1000},
          {'id': '2', 'cardId': 'x', 'date': '2026-04-11', 'amount': 5000},
          {'id': '3', 'cardId': 'x', 'date': '2026-06-01', 'amount': -200, 'kind': 'refund'},
          {'id': '4', 'cardId': 'x', 'date': '2026-06-01', 'amount': -9000, 'kind': 'payment'},
        ],
      });
      final v = LedgerView(s, '2026-12-18');
      final c = s.cards.single;
      expect(v.feeYearWindow(c), (from: '2026-04-12', to: '2027-04-12'));
      expect(v.feeYearSpend(c), 1000);
      expect(LedgerView.feeWithGst(c), 1770);
      expect(v.feeRenewalText(c), '12 Apr ’27');
    });

    test('shared limits are counted once', () {
      final s = stateOf({
        'cards': [
          {'id': 'a', 'name': 'A', 'color': '#2a78d6', 'bank': 'Axis', 'limit': 100000},
          {'id': 'b', 'name': 'B', 'color': '#2a78d6', 'bank': 'Axis', 'limit': 100000},
          {'id': 'c', 'name': 'C', 'color': '#2a78d6', 'bank': 'HDFC', 'limit': 50000},
          {'id': 'd', 'name': 'D', 'color': '#2a78d6', 'bank': 'SBI', 'limit': 70000, 'closed': '2026-01-01'},
        ],
        'txns': [],
      });
      final v = LedgerView(s, '2026-12-18');
      expect(v.totalCreditLimit, 150000);
      expect(v.limitIsShared(s.cards[0]), isTrue);
      expect(v.limitIsShared(s.cards[2]), isFalse);
    });

    test('card names split into product and last four', () {
      final id = cardIdent(const LedgerCard(id: 'x', name: 'Airtel Axis Bank ••3681', color: '#000'));
      expect(id.name, 'Airtel Axis Bank');
      expect(id.last4, '3681');
      expect(networkFromName('Yes Bank RuPay Credit Card'), 'rupay');
      expect(networkFromBin('5241'), 'mastercard');
      expect(networkFromBin('6528'), 'rupay');
    });
  });

  group('spending', () {
    test('summary keeps cashback earned and credited apart, and others out', () {
      final s = stateOf({
        'cards': [{'id': 'a', 'name': 'A', 'color': '#2a78d6'}],
        'people': [{'id': 'p', 'name': 'Ravi'}],
        'txns': [
          {'id': '1', 'cardId': 'a', 'date': '2026-12-02', 'amount': 1000, 'cashback': 20, 'kind': 'spend'},
          {'id': '2', 'cardId': 'a', 'date': '2026-12-03', 'amount': -300, 'cashback': -6, 'kind': 'refund'},
          {'id': '3', 'cardId': 'a', 'date': '2026-12-04', 'amount': -5000, 'kind': 'payment'},
          {'id': '4', 'cardId': 'a', 'date': '2026-12-05', 'amount': 0, 'cashback': 143, 'kind': 'cashback'},
          {'id': '5', 'cardId': 'a', 'date': '2026-12-06', 'amount': 400, 'kind': 'spend', 'forId': 'p'},
          {'id': '6', 'cardId': 'a', 'date': '2026-11-06', 'amount': 1400, 'kind': 'spend'},
        ],
      });
      final v = LedgerView(s, '2026-12-18');
      final m = v.spendSummary('2026-12');
      expect(m.purchases, 1000);
      expect(m.refunds, -300);
      expect(m.net, 700);
      expect(m.payments, -5000);
      expect(m.earned, 14);
      expect(m.grossEarned, 20);
      expect(m.credited, 143);
      expect(m.leftForOthers, 400);
      expect(m.changePct, -50);
      final owed = v.owedByPerson().single;
      expect(owed.amount, 400);
      expect(owed.count, 1);
      final trend = v.trend('2026-12');
      expect(trend.length, 12);
      expect(trend.last.spend, 700);
      expect(trend[10].spend, 1400);
    });

    test('filters match the web app', () {
      final s = stateOf({
        'cards': [{'id': 'a', 'name': 'A', 'color': '#2a78d6'}, {'id': 'b', 'name': 'B', 'color': '#2a78d6'}],
        'txns': [
          {'id': '1', 'cardId': 'a', 'date': '2026-12-02', 'amount': 1000, 'desc': 'Swiggy', 'categoryId': 'cat-food'},
          {'id': '2', 'cardId': 'b', 'date': '2026-12-03', 'amount': 200, 'desc': 'Uber'},
          {'id': '3', 'cardId': 'a', 'date': '2026-11-03', 'amount': -100, 'desc': 'Refund', 'kind': 'refund'},
        ],
      });
      final v = LedgerView(s, '2026-12-18');
      expect(v.filterTxns(TxnFilter.all).map((t) => t.id), ['2', '1', '3']);
      expect(v.filterTxns(const TxnFilter(card: 'a')).length, 2);
      expect(v.filterTxns(const TxnFilter(cat: 'none')).map((t) => t.id), ['2', '3']);
      expect(v.filterTxns(const TxnFilter(status: 'refund')).single.id, '3');
      expect(v.filterTxns(const TxnFilter(q: 'swig')).single.id, '1');
      expect(v.filterTxns(TxnFilter.all, sort: TxnSortKey.amount, ascending: true).first.id, '3');
      expect(v.categorize('SWIGGY*ORDER'), 'cat-food');
    });

    test('csv export', () {
      final s = stateOf({
        'cards': [{'id': 'a', 'name': 'My "Card"', 'color': '#2a78d6'}],
        'txns': [{'id': '1', 'cardId': 'a', 'date': '2026-12-02', 'amount': 12.5, 'desc': 'x, y'}],
      });
      final csv = LedgerView(s, '2026-12-18').exportCsv().split('\n');
      expect(csv[1], '2026-12-02,"My ""Card""","x, y",12.5,0,spend,"Me",,"",""');
    });
  });

  group('rules', () {
    test('transaction type follows the sign unless chosen', () {
      expect(resolveTxn('auto', -50, null), (kind: 'refund', amount: -50.0));
      expect(resolveTxn('payment', 500, null), (kind: 'payment', amount: -500.0));
      const imported = Txn(id: 'i', cardId: 'a', date: '2026-01-01', amount: -10, kind: 'payment');
      expect(resolveTxn('auto', 20, imported).kind, 'spend');
      expect(txnFormError(date: '2026-01-01', amount: 0, choice: 'auto', cashback: 0), contains('₹0'));
      expect(txnFormError(date: '2026-01-01', amount: 0, choice: 'cashback', cashback: 0), '');
    });

    test('transfer maths', () {
      final r = transferMath(amount: 10000, ratePct: 2, gst: true);
      expect(r.ok, isTrue);
      expect(r.net, closeTo(10000, 1e-6));
      expect(r.gross, closeTo(10000 / (1 - 0.02 * 1.18), 1e-6));
      final g = transferMath(amount: 10000, ratePct: 2, toBank: false);
      expect(g.net, 9800);
      expect(transferMath(amount: 1, ratePct: 100).ok, isFalse);
      expect(roundUpTo(10236.4, 100), 10300);
    });

    test('sample data is complete and clearly marked', () {
      final s = LedgerState.empty();
      final v = LedgerView(s, '2026-12-18');
      final d = buildSampleData(today: '2026-12-18', existingCards: 0, categorize: v.categorize);
      expect(d.cards.length, 3);
      expect(d.dues.length, 2);
      expect(d.txns.length, greaterThan(60));
      expect(d.txns.every((t) => t.sample), isTrue);
      expect(d.txns.where((t) => t.stmtGid != null), isNotEmpty);
    });
  });
}
