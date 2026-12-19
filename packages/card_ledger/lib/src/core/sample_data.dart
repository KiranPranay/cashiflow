import 'dart:math' as math;

import 'format.dart';
import 'json_util.dart';
import 'ledger_state.dart';
import 'models.dart';

/// A clearly marked demo set: 3 cards, ~90 rows over six months and two
/// statement dues. Every record carries `sample: true`, so it can be taken
/// back out without touching real data. Same generator as the web app.
({List<LedgerCard> cards, List<Txn> txns, List<Due> dues}) buildSampleData({
  required String today,
  required int existingCards,
  required String Function(String desc) categorize,
}) {
  const specs = [
    (name: 'Sample · Everyday Rewards ••4242', bank: 'Sample Bank', limit: 150000.0, fee: 0.0, waiver: 0.0, month: 0, day: 0),
    (name: 'Sample · Travel Miles ••7788', bank: 'Sample Bank', limit: 250000.0, fee: 1500.0, waiver: 300000.0, month: 4, day: 12),
    (name: 'Sample · Fuel Saver ••1357', bank: 'Demo Card Co', limit: 60000.0, fee: 500.0, waiver: 100000.0, month: 9, day: 3),
  ];
  const picks = [
    ('Swiggy order', 240, 520), ('Amazon shopping', 400, 3200), ('Petrol — HPCL', 500, 1800),
    ('Electricity bill', 900, 2400), ('Zomato', 200, 480), ('BigBasket groceries', 600, 2100),
    ('Mobile recharge — Airtel', 299, 899), ('Flipkart order', 350, 4500), ('BookMyShow tickets', 300, 800),
    ('Uber ride', 120, 640), ('Netflix', 199, 649), ('Apollo Pharmacy', 180, 1400),
  ];

  final cards = [
    for (var i = 0; i < specs.length; i++)
      LedgerCard(
        id: newId(),
        name: specs[i].name,
        color: kCardColors[(existingCards + i) % kCardColors.length],
        bank: specs[i].bank,
        limit: specs[i].limit,
        annualFee: specs[i].fee,
        feeGst: true,
        waiverSpend: specs[i].waiver,
        feeMonth: specs[i].month,
        feeDay: specs[i].day,
        sample: true,
      ),
  ];

  final now = DateTime.now().millisecondsSinceEpoch;
  final txns = <Txn>[];
  Txn mk(LedgerCard card, String date, String desc, double amount, double cashback, String kind) => Txn(
        id: newId(),
        created: now,
        cardId: card.id,
        date: date,
        desc: desc,
        amount: amount,
        cashback: cashback,
        kind: kind,
        categoryId: categorize(desc),
        sample: true,
      );

  final cur = monthKey(today);
  String p2(int n) => n.toString().padLeft(2, '0');
  for (var mo = 5; mo >= 0; mo--) {
    final mkey = shiftMonth(cur, -mo);
    for (var ci = 0; ci < cards.length; ci++) {
      final card = cards[ci];
      final n = 4 + ((mo * 3 + ci * 2) % 4);
      for (var i = 0; i < n; i++) {
        final pk = picks[(mo * 5 + ci * 3 + i * 7) % picks.length];
        final amount = (pk.$2 + ((i * 137 + mo * 61 + ci * 29) % (pk.$3 - pk.$2))).toDouble();
        txns.add(mk(card, '$mkey-${p2(2 + ((i * 4 + mo * 3 + ci) % 25))}', pk.$1, amount,
            i % 3 == 0 ? (amount * 0.02).roundToDouble() : 0, TxnKind.spend));
      }
      if ((mo + ci) % 2 == 0) {
        txns.add(mk(card, '$mkey-18', 'Refund — returned item', -(320 + ci * 210).toDouble(), 0, TxnKind.refund));
      }
      if (mo < 5) {
        txns.add(mk(card, '$mkey-06', 'Bill payment received', -(4200 + ci * 1900 + mo * 260).toDouble(), 0, TxnKind.payment));
      }
    }
  }
  txns.add(mk(cards[0], '$cur-04', 'Cashback credited', 0, 143, TxnKind.cashback));

  // one statement still to pay, one already marked paid
  final dues = <Due>[];
  double cycleTotal(LedgerCard card) => txns
      .where((t) => t.cardId == card.id && monthKey(t.date) == cur && t.kind == TxnKind.spend)
      .fold<double>(0, (a, t) => a + t.amount)
      .roundToDouble();
  for (final spec in const [(0, false, -6, 11), (1, true, -8, 9)]) {
    final card = cards[spec.$1];
    final total = cycleTotal(card) == 0 ? 2500.0 : cycleTotal(card);
    final gid = 'sample:${card.id}';
    dues.add(Due(
      id: newId(),
      gid: gid,
      cardId: card.id,
      bank: card.bank,
      totalDue: total,
      minDue: math.max(200, (total * 0.05).roundToDouble()),
      dueDate: shiftDays(today, spec.$4),
      stmtDate: shiftDays(today, spec.$3),
      from: shiftDays(today, spec.$3 - 30),
      to: shiftDays(today, spec.$3),
      paid: spec.$2,
      sample: true,
    ));
    for (var i = 0; i < txns.length; i++) {
      final t = txns[i];
      if (t.cardId == card.id && monthKey(t.date) == cur) txns[i] = t.copyWith(stmtGid: gid);
    }
  }
  return (cards: cards, txns: txns, dues: dues);
}
