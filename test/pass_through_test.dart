import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/spending.dart';
import 'package:flutter_test/flutter_test.dart';

TransactionModel _tx({
  required double amount,
  required DateTime at,
  String type = 'Expense',
  String status = 'success',
  String title = 'Shop',
  String? categoryId,
  String accountId = 'acc',
}) =>
    TransactionModel(
      id: '${at.microsecondsSinceEpoch}-$amount-$title-$type',
      amount: amount,
      timestamp: at,
      title: title,
      type: type,
      accountId: accountId,
      categoryId: categoryId,
      status: status,
    );

void main() {
  // Named the way the user's own ledger names them: money moved on someone
  // else's behalf, and the fee charged for moving it.
  final categories = [
    CategoryModel(
        id: 'rot-out',
        name: 'Card rotation out',
        type: 'Expense',
        isPassThrough: true),
    CategoryModel(
        id: 'rot-in',
        name: 'Card rotation in',
        type: 'Income',
        isPassThrough: true),
    CategoryModel(
        id: 'rot-fee',
        name: 'Card rotation charges',
        type: 'Expense',
        isServiceCharge: true),
    CategoryModel(id: 'food', name: 'Food', type: 'Expense'),
    CategoryModel(id: 'pay', name: 'Salary', type: 'Income'),
  ];
  final rules = PassThroughRules.from(categories);

  group('reading the rules off the categories', () {
    test('picks up both kinds and leaves ordinary categories alone', () {
      expect(rules.passThrough, {'rot-out', 'rot-in'});
      expect(rules.serviceCharge, {'rot-fee'});
      expect(rules.movesThrough('food'), isFalse);
      expect(rules.isCharge('food'), isFalse);
    });

    test('a transaction with no category is never pass-through', () {
      // Otherwise an uncategorised row could be silently dropped from the
      // totals, which is the opposite of what an unsorted row should do.
      expect(rules.movesThrough(null), isFalse);
      expect(rules.isCharge(null), isFalse);
    });

    test('a category marked both ways counts as a charge, not pass-through',
        () {
      // The fee is the one part of the arrangement that really is gone, so
      // when the two flags contradict each other the cost is what survives.
      final both = PassThroughRules.from([
        CategoryModel(
            id: 'x',
            name: 'Muddled',
            type: 'Expense',
            isPassThrough: true,
            isServiceCharge: true),
      ]);
      expect(both.movesThrough('x'), isFalse);
      expect(both.isCharge('x'), isTrue);
    });

    test('an unmarked ledger reads as no rules at all', () {
      final plain = PassThroughRules.from([
        CategoryModel(id: 'food', name: 'Food', type: 'Expense'),
      ]);
      expect(plain.isEmpty, isTrue);
      expect(PassThroughRules.none.isEmpty, isTrue);
    });
  });

  group('what the rules do to the totals', () {
    final day = DateTime(2026, 12, 10, 11);

    test('pass-through money is neither spending nor earning', () {
      final out = _tx(amount: 99998, at: day, categoryId: 'rot-out');
      final into =
          _tx(amount: 99977, at: day, type: 'Income', categoryId: 'rot-in');
      expect(countsAsSpending(out, rules: rules), isFalse);
      expect(countsAsEarning(into, rules: rules), isFalse);
    });

    test('without the rules those same rows do count, as they always did', () {
      // The default must leave every existing ledger exactly as it was.
      final out = _tx(amount: 99998, at: day, categoryId: 'rot-out');
      expect(countsAsSpending(out), isTrue);
    });

    test('the charge for handling it is real spending', () {
      final fee = _tx(amount: 2377, at: day, categoryId: 'rot-fee');
      expect(countsAsSpending(fee, rules: rules), isTrue);
    });
  });

  group('the month, on the user\'s own December numbers', () {
    // Two rotations settled on the same day, one fee covering both: ₹99,977
    // and ₹18,910 in, paid straight back out, and ₹2,377 charged for it.
    final txs = [
      _tx(
          amount: 99977,
          at: DateTime(2026, 12, 10, 9),
          type: 'Income',
          title: 'Funds for rotation',
          categoryId: 'rot-in'),
      _tx(
          amount: 18910,
          at: DateTime(2026, 12, 10, 10),
          type: 'Income',
          title: 'Funds for rotation',
          categoryId: 'rot-in'),
      _tx(
          amount: 99998,
          at: DateTime(2026, 12, 10, 12),
          title: 'Card paid',
          categoryId: 'rot-out'),
      _tx(
          amount: 18889,
          at: DateTime(2026, 12, 10, 13),
          title: 'Card paid',
          categoryId: 'rot-out'),
      _tx(
          amount: 2377,
          at: DateTime(2026, 12, 10, 18),
          title: 'Handling fee',
          categoryId: 'rot-fee'),
      _tx(amount: 600, at: DateTime(2026, 12, 4), categoryId: 'food'),
      _tx(
          amount: 40000,
          at: DateTime(2026, 12, 1),
          type: 'Income',
          title: 'Salary',
          categoryId: 'pay'),
    ];
    final now = DateTime(2026, 12, 18, 20);

    test('spending is the groceries and the fee, not the rotation', () {
      final o = overviewFor(txs, now: now, rules: rules);
      expect(o.spent, 2977);
      expect(o.transactionCount, 2);
    });

    test('earning is the salary alone', () {
      expect(overviewFor(txs, now: now, rules: rules).earned, 40000);
    });

    test('without the rules the same month reads as ₹1.22 lakh spent', () {
      // The figure the screen used to show, kept here so the size of the
      // distortion is on the record rather than just asserted in a comment.
      final o = overviewFor(txs, now: now);
      expect(o.spent, 121864);
      expect(o.earned, 158887);
    });

    test('what was handled is reported on its own', () {
      final o = overviewFor(txs, now: now, rules: rules);
      expect(o.handledIn, 118887);
      expect(o.handledOut, 118887);
      expect(o.serviceCharges, 2377);
      expect(o.hasPassThrough, isTrue);
    });

    test('the charge works out at the 2% that was agreed', () {
      final o = overviewFor(txs, now: now, rules: rules);
      expect(o.chargeRate, closeTo(2.0, 0.01));
    });

    test('the charge is inside what was spent, not on top of it', () {
      // Stated as a test because the card says so on screen, and a reader
      // adding the two figures together would otherwise be double-counting.
      final o = overviewFor(txs, now: now, rules: rules);
      expect(o.spent >= o.serviceCharges, isTrue);
    });

    test('a month with no arrangement says nothing about one', () {
      final o = overviewFor(
          [_tx(amount: 600, at: DateTime(2026, 12, 4), categoryId: 'food')],
          now: now,
          rules: rules);
      expect(o.hasPassThrough, isFalse);
      expect(o.chargeRate, isNull);
    });

    test('balances still show every movement', () {
      // The whole promise of this feature: the analysis changes, the ledger
      // does not. Kotak takes both inflows and both outflows regardless.
      final kotak = AccountModel(
          id: 'acc',
          name: 'Kotak',
          type: 'Bank',
          balance: 0,
          openingBalance: 5000);
      expect(currentBalanceOf(kotak, txs), 5000 + 158887 - 121864);
    });

    test('the rotation does not crowd out the real categories or payees', () {
      final rows = spendByCategory(txs, categories,
          from: DateTime(2026, 12), to: DateTime(2027));
      expect(rows.map((r) => r.name), ['Card rotation charges', 'Food']);

      final payees = topMerchants(txs,
          from: DateTime(2026, 12), to: DateTime(2027), rules: rules);
      expect(payees.map((p) => p.name), ['Handling fee', 'Shop']);
    });

    test('the trend chart leaves it out too', () {
      final months = monthlySpend(txs,
          upTo: now, months: 2, rules: rules);
      expect(months.last.spent, 2977);
      expect(months.last.earned, 40000);
    });

    test('an unconfirmed rotation is not held up for review either', () {
      // It would be odd to be asked to confirm ₹99,998 of spending that the
      // app has already been told is not spending.
      final pending = [
        _tx(
            amount: 99998,
            at: DateTime(2026, 12, 11),
            status: 'needs_review',
            categoryId: 'rot-out'),
      ];
      expect(overviewFor(pending, now: now, rules: rules).awaitingReview, 0);
      expect(overviewFor(pending, now: now).awaitingReview, 99998);
    });
  });

  group('the arithmetic of a rate', () {
    test('a usable rate is positive and not a nonsense multiple', () {
      expect(validServiceChargeRate(2), 2);
      expect(validServiceChargeRate(0), isNull);
      expect(validServiceChargeRate(-2), isNull);
      expect(validServiceChargeRate(null), isNull);
      expect(validServiceChargeRate(400), isNull);
      expect(validServiceChargeRate(100), 100);
    });

    test('2% of what came in is what was charged', () {
      expect(serviceChargeOn(118887, 2), 2377.74);
    });

    test('a rate against nothing handled is not a number', () {
      expect(effectiveRate(charged: 500, handled: 0), isNull);
    });
  });

  group('arrangements, one by one', () {
    // Three routes, which is what a real ledger looks like: a handler who
    // bills a fee, a shop that deducts it before sending the money back, and
    // a smaller version of the same at a different rate.
    final cats = [
      CategoryModel(
          id: 'rot-in',
          name: 'Card rotation in',
          type: 'Income',
          isPassThrough: true,
          handlingGroup: 'Card rotation'),
      CategoryModel(
          id: 'rot-out',
          name: 'Card rotation out',
          type: 'Expense',
          isPassThrough: true,
          handlingGroup: 'Card rotation'),
      CategoryModel(
          id: 'rot-fee',
          name: 'Card rotation charges',
          type: 'Expense',
          isServiceCharge: true,
          handlingGroup: 'Card rotation',
          expectedRate: 2),
      CategoryModel(
          id: 'shop-out',
          name: 'Swiped at the shop',
          type: 'Expense',
          isPassThrough: true,
          handlingGroup: 'Shop swipes',
          expectedRate: 2.01),
      CategoryModel(
          id: 'shop-in',
          name: 'Sent back',
          type: 'Income',
          isPassThrough: true,
          handlingGroup: 'Shop swipes'),
      CategoryModel(id: 'food', name: 'Food', type: 'Expense'),
    ];

    final from = DateTime(2026, 12);
    final to = DateTime(2027);

    List<HandlingGroup> run(List<TransactionModel> txs) =>
        handlingBetween(txs, cats, from: from, to: to);

    test('keeps the routes apart instead of pooling them', () {
      final rows = run([
        _tx(
            amount: 118887,
            at: DateTime(2026, 12, 10),
            type: 'Income',
            categoryId: 'rot-in'),
        _tx(amount: 118887, at: DateTime(2026, 12, 10), categoryId: 'rot-out'),
        _tx(amount: 2377, at: DateTime(2026, 12, 10), categoryId: 'rot-fee'),
        _tx(amount: 22000, at: DateTime(2026, 12, 3), categoryId: 'shop-out'),
        _tx(
            amount: 21558,
            at: DateTime(2026, 12, 5),
            type: 'Income',
            categoryId: 'shop-in'),
      ]);
      expect(rows.map((g) => g.name), ['Card rotation', 'Shop swipes']);
    });

    test('a billed fee is taken as it stands', () {
      final rows = run([
        _tx(
            amount: 118887,
            at: DateTime(2026, 12, 10),
            type: 'Income',
            categoryId: 'rot-in'),
        _tx(amount: 118887, at: DateTime(2026, 12, 10), categoryId: 'rot-out'),
        _tx(amount: 2377, at: DateTime(2026, 12, 10), categoryId: 'rot-fee'),
      ]);
      final g = rows.single;
      expect(g.cost, 2377);
      expect(g.feeWasDeducted, isFalse);
      expect(g.rate, closeTo(2.0, 0.01));
      expect(g.stillToComeBack, 0);
    });

    test('a fee deducted first is found in the gap, at the agreed rate', () {
      // ₹22,000 swiped, ₹21,558 returned. No payment anywhere says ₹442.
      final rows = run([
        _tx(amount: 22000, at: DateTime(2026, 12, 3), categoryId: 'shop-out'),
        _tx(
            amount: 21558,
            at: DateTime(2026, 12, 5),
            type: 'Income',
            categoryId: 'shop-in'),
      ]);
      final g = rows.single;
      expect(g.gross, 22000);
      expect(g.keptBack, 442);
      expect(g.cost, closeTo(442.2, 0.01));
      expect(g.feeWasDeducted, isTrue);
      expect(g.rate, closeTo(2.01, 0.01));
    });

    test('money out on a cycle that has not closed is owed, not spent', () {
      // The whole point of preferring the agreed rate to the gap: half a
      // cycle would otherwise report ₹22,000 swiped as ₹22,000 burned.
      final rows = run([
        _tx(amount: 22000, at: DateTime(2026, 12, 3), categoryId: 'shop-out'),
      ]);
      final g = rows.single;
      expect(g.cost, closeTo(442.2, 0.01));
      expect(g.stillToComeBack, closeTo(21557.8, 0.01));
    });

    test('without a rate, and nothing billed, the gap is all there is', () {
      final plain = [
        CategoryModel(
            id: 'x', name: 'Out', type: 'Expense', isPassThrough: true),
        CategoryModel(
            id: 'y', name: 'In', type: 'Income', isPassThrough: true),
      ];
      final rows = handlingBetween([
        _tx(amount: 1000, at: DateTime(2026, 12, 3), categoryId: 'x'),
        _tx(
            amount: 990,
            at: DateTime(2026, 12, 4),
            type: 'Income',
            categoryId: 'y'),
      ], plain, from: from, to: to);
      expect(rows.single.name, kUnnamedArrangement);
      expect(rows.single.cost, 10);
    });

    test('an app-wide rate stands in for an arrangement that names none', () {
      final plain = [
        CategoryModel(
            id: 'x',
            name: 'Out',
            type: 'Expense',
            isPassThrough: true,
            handlingGroup: 'Milestone swipes'),
      ];
      final rows = handlingBetween(
          [_tx(amount: 2000, at: DateTime(2026, 12, 3), categoryId: 'x')],
          plain,
          from: from,
          to: to,
          fallbackRate: 0.4);
      expect(rows.single.cost, closeTo(8, 0.01));
    });

    test('a transfer filed under charges does not invent a cost', () {
      // A card payment that landed in the charges category is a filing slip,
      // not a fee, and reading it as one would overstate what was paid.
      final rows = run([
        _tx(
            amount: 118887,
            at: DateTime(2026, 12, 10),
            type: 'Income',
            categoryId: 'rot-in'),
        _tx(
            amount: 80,
            at: DateTime(2026, 12, 17),
            type: 'Transfer',
            categoryId: 'rot-fee'),
      ]);
      expect(rows.single.chargedSeparately, 0);
    });

    test('nothing marked means nothing reported', () {
      expect(
          handlingBetween(
              [_tx(amount: 500, at: DateTime(2026, 12, 3), categoryId: 'food')],
              cats,
              from: from,
              to: to),
          isEmpty);
    });

    test('a window keeps its own months to itself', () {
      final rows = run([
        _tx(amount: 22000, at: DateTime(2026, 11, 3), categoryId: 'shop-out'),
      ]);
      expect(rows, isEmpty);
    });
  });
}
