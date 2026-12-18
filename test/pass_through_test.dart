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
}
