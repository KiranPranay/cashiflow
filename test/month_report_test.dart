import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/core/digest.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/month_report.dart';

final _now = DateTime(2026, 12, 8, 18, 0);

TransactionModel tx({
  required double amount,
  required DateTime at,
  String type = 'Expense',
  String status = 'success',
  String title = 'Shop',
  String? categoryId,
  String accountId = 'bank',
  bool isSelfTransfer = false,
  bool categoryGuessed = false,
}) =>
    TransactionModel(
      id: '${at.microsecondsSinceEpoch}-$amount-$title',
      amount: amount,
      timestamp: at,
      title: title,
      type: type,
      accountId: accountId,
      categoryId: categoryId,
      status: status,
      isSelfTransfer: isSelfTransfer,
      categoryGuessed: categoryGuessed,
    );

final accounts = [
  AccountModel(id: 'bank', name: 'Kotak Bank', type: 'Bank', balance: 0),
  AccountModel(
      id: 'card',
      name: 'Kotak Credit Card',
      type: 'Credit',
      balance: 1000,
      creditLimit: 50000),
];

final categories = [
  CategoryModel(id: 'bills', name: 'Bills & Utilities', type: 'Expense'),
  CategoryModel(id: 'shop', name: 'Shopping', type: 'Expense'),
  CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
];

MonthProfile profile(List<TransactionModel> txs, {DateTime? now}) => profileFor(
      transactions: txs,
      categories: categories,
      accounts: accounts,
      now: now ?? _now,
    );

DateTime dec(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);
DateTime nov(int day, [int hour = 12]) => DateTime(2026, 11, day, hour);

void main() {
  group('stable digest', () {
    test('is the same for the same input, every time', () {
      expect(stableDigest('hello'), stableDigest('hello'));
      expect(stableDigest('hello'), isNot(stableDigest('hellp')));
      expect(stableDigest(''), isNotEmpty);
    });

    test('is hex, so it is safe to put in a preferences key', () {
      expect(stableDigest('a month of spending'), matches(RegExp(r'^[0-9a-f]+$')));
    });
  });

  group('time of day', () {
    test('bands the clock the way people describe it', () {
      expect(spendTimeOf(DateTime(2026, 12, 1, 7)), SpendTime.morning);
      expect(spendTimeOf(DateTime(2026, 12, 1, 13)), SpendTime.afternoon);
      expect(spendTimeOf(DateTime(2026, 12, 1, 19)), SpendTime.evening);
      expect(spendTimeOf(DateTime(2026, 12, 1, 23)), SpendTime.lateNight);
      expect(spendTimeOf(DateTime(2026, 12, 1, 3)), SpendTime.lateNight);
    });

    test('splits the month by when the money went', () {
      final p = profile([
        tx(amount: 100, at: dec(1, 9)),
        tx(amount: 300, at: dec(2, 23)),
        tx(amount: 100, at: dec(3, 2)),
      ]);
      final late = p.byTime.first;
      expect(late.label, SpendTime.lateNight.label);
      expect(late.amount, 400);
      expect(late.count, 2);
      expect(late.share, closeTo(0.8, 1e-9));
    });
  });

  group('needs against wants', () {
    test('recognises the clear cases and refuses to guess the rest', () {
      expect(needOf('Bills & Utilities'), SpendNeed.essential);
      expect(needOf('Rent'), SpendNeed.essential);
      expect(needOf('Shopping'), SpendNeed.discretionary);
      expect(needOf('Entertainment'), SpendNeed.discretionary);
      // Groceries and a restaurant bill in one category cannot honestly be
      // called either.
      expect(needOf('Food & Dining'), SpendNeed.mixed);
      expect(needOf('Cashbacks'), SpendNeed.mixed);
    });

    test('gives no ratio when too little of the month is classified', () {
      // Mostly Food & Dining, which is mixed, so the ratio would be built on
      // a quarter of the month and would read as a fact about all of it.
      final p = profile([
        tx(amount: 8000, at: dec(1), categoryId: 'food'),
        tx(amount: 1000, at: dec(2), categoryId: 'shop'),
      ]);
      expect(p.discretionaryShare, isNull);
    });

    test('gives the ratio once enough is classified', () {
      final p = profile([
        tx(amount: 3000, at: dec(1), categoryId: 'bills'),
        tx(amount: 1000, at: dec(2), categoryId: 'shop'),
      ]);
      expect(p.discretionaryShare, closeTo(0.25, 1e-9));
    });
  });

  group('the shape of a month', () {
    final txs = [
      // 5 Dec 2026 is a Saturday, 6 Dec a Sunday.
      tx(amount: 2000, at: dec(5), categoryId: 'shop'),
      tx(amount: 1000, at: dec(6), categoryId: 'shop'),
      tx(amount: 1500, at: dec(2), categoryId: 'bills', accountId: 'card'),
      tx(amount: 150, at: dec(3), title: 'Chai'),
      tx(amount: 120, at: dec(4), title: 'Chai'),
      tx(amount: 180, at: dec(7), title: 'Auto'),
      tx(amount: 50, at: dec(7), categoryId: 'food', categoryGuessed: true),
      tx(amount: 300, at: dec(1), status: 'needs_review'),
      tx(amount: 90000, at: dec(1), type: 'Income'),
      tx(amount: 40000, at: dec(3), isSelfTransfer: true),
    ];

    test('counts the weekend, which is two days in seven', () {
      expect(profile(txs).weekendShare, closeTo(3000 / 5000, 1e-9));
    });

    test('gathers up the payments too small to notice', () {
      final p = profile(txs);
      expect(p.smallSpendCount, 4); // 150, 120, 180, 50
      expect(p.smallSpendTotal, 500);
    });

    test('finds the single biggest payment and who got it', () {
      final p = profile(txs);
      expect(p.largestSingle, 2000);
      expect(p.largestSinglePayee, 'Shop');
    });

    test('separates borrowed money from the rest', () {
      expect(profile(txs).cardShare, closeTo(1500 / 5000, 1e-9));
    });

    test('reports how much of the month the app is unsure about', () {
      final p = profile(txs);
      // 150 + 120 + 180 have no category at all.
      expect(p.uncategorisedShare, closeTo(450 / 5000, 1e-9));
      expect(p.guessedShare, closeTo(50 / 5000, 1e-9));
    });

    test('leaves self transfers out of every one of those figures', () {
      // The Rs.40,000 rotation would otherwise dominate all of them.
      expect(profile(txs).overview.spent, 5000);
    });

    test('works out what was kept', () {
      expect(profile(txs).savingsRate, closeTo((90000 - 5000) / 90000, 1e-9));
    });
  });

  group('recurring payees', () {
    test('needs three months before calling something a habit', () {
      final twice = profile([
        tx(amount: 200, at: dec(1), title: 'Spotify'),
        tx(amount: 200, at: nov(1), title: 'Spotify'),
      ]);
      expect(twice.recurring, isEmpty);

      final thrice = profile([
        tx(amount: 200, at: dec(1), title: 'Spotify'),
        tx(amount: 200, at: nov(1), title: 'Spotify'),
        tx(amount: 200, at: DateTime(2026, 10, 1), title: 'Spotify'),
      ]);
      expect(thrice.recurring.single.name, 'spotify');
      expect(thrice.recurring.single.monthsSeen, 3);
      expect(thrice.recurring.single.thisMonth, 200);
    });
  });

  group('usual, and what moved', () {
    test('usual is a median, so one odd month does not redefine normal', () {
      final p = profile([
        tx(amount: 1000, at: dec(1)),
        tx(amount: 2000, at: nov(1)),
        tx(amount: 2200, at: DateTime(2026, 10, 1)),
        // One wild month that an average would let distort "usual".
        tx(amount: 90000, at: DateTime(2026, 9, 1)),
        tx(amount: 2100, at: DateTime(2026, 8, 1)),
      ]);
      // Earlier months are 2100, 90000, 2200, 2000 — median 2150. A mean
      // would have put "usual" near 24,000 and called this month a triumph.
      expect(p.usualSpend, 2150);
      expect(p.againstUsual, closeTo((1000 - 2150) / 2150, 1e-9));
    });

    test('no history means no claim about what is usual', () {
      final p = profile([tx(amount: 1000, at: dec(1))]);
      expect(p.usualSpend, isNull);
      expect(p.againstUsual, isNull);
    });

    test('finds the category that moved most against last month', () {
      final p = profile([
        tx(amount: 5000, at: dec(1), categoryId: 'shop'),
        tx(amount: 1000, at: nov(1), categoryId: 'shop'),
        tx(amount: 500, at: dec(2), categoryId: 'bills'),
        tx(amount: 400, at: nov(2), categoryId: 'bills'),
      ]);
      final jump = p.jumps.first;
      expect(jump.name, 'Shopping');
      expect(jump.before, 1000);
      expect(jump.now, 5000);
      expect(jump.change, 4000);
      expect(jump.ratio, 4.0);
    });
  });

  group('the rating', () {
    test('refuses to score a month with almost nothing in it', () {
      final rating = rateMonth(profile([
        tx(amount: 100, at: dec(1), categoryId: 'shop'),
        tx(amount: 100, at: dec(2), categoryId: 'shop'),
      ]));
      expect(rating.score, isNull);
      expect(rating.band, 'Not enough to judge');
      // The parts are still measured, so the card is not empty.
      expect(rating.components, isNotEmpty);
    });

    test('marks a thrifty, well-kept month highly', () {
      final rating = rateMonth(profile([
        tx(amount: 100000, at: dec(1), type: 'Income'),
        for (var d = 1; d <= 6; d++)
          tx(amount: 1000, at: dec(d), categoryId: 'bills'),
        tx(amount: 6000, at: nov(1), categoryId: 'bills'),
        tx(amount: 6500, at: DateTime(2026, 10, 1), categoryId: 'bills'),
      ]));
      expect(rating.score, greaterThanOrEqualTo(80));
      expect(rating.band, 'Strong');
    });

    test('marks a month that spent more than it earned poorly', () {
      final rating = rateMonth(profile([
        tx(amount: 20000, at: dec(1), type: 'Income'),
        for (var d = 1; d <= 6; d++)
          tx(amount: 6000, at: dec(d), categoryId: 'shop', accountId: 'card'),
        tx(amount: 10000, at: nov(1), categoryId: 'shop'),
      ]));
      expect(rating.score, lessThan(40));
      expect(rating.band, 'Needs attention');
    });

    test('is not marked on what it cannot measure', () {
      // No income recorded, so there is no "Kept" to score — and the month is
      // not punished for the gap either.
      final rating = rateMonth(profile([
        for (var d = 1; d <= 6; d++)
          tx(amount: 500, at: dec(d), categoryId: 'bills'),
      ]));
      expect(rating.components.map((c) => c.name), isNot(contains('Kept')));
      expect(rating.score, isNotNull);
    });

    test('puts the weakest part first, since that is the actionable one', () {
      final rating = rateMonth(profile([
        tx(amount: 20000, at: dec(1), type: 'Income'),
        for (var d = 1; d <= 8; d++)
          tx(amount: 2000, at: dec(d), categoryId: 'shop'),
        tx(amount: 5000, at: nov(1), categoryId: 'shop'),
      ]));
      for (var i = 1; i < rating.components.length; i++) {
        expect(rating.components[i - 1].score,
            lessThanOrEqualTo(rating.components[i].score));
      }
    });

    test('every component explains itself', () {
      final rating = rateMonth(profile([
        tx(amount: 50000, at: dec(1), type: 'Income'),
        for (var d = 1; d <= 6; d++)
          tx(amount: 1000, at: dec(d), categoryId: 'shop'),
      ]));
      for (final part in rating.components) {
        expect(part.note, isNotEmpty, reason: part.name);
        expect(part.score, inInclusiveRange(0.0, 1.0));
      }
    });
  });

  group('the cache fingerprint', () {
    final base = [
      tx(amount: 1000, at: dec(1), categoryId: 'shop'),
      tx(amount: 2000, at: dec(2), categoryId: 'bills'),
      tx(amount: 50000, at: dec(1), type: 'Income'),
    ];

    test('is the same for an unchanged month', () {
      expect(monthFingerprint(profile(base)),
          monthFingerprint(profile(List.of(base))));
    });

    test('changes when a payment is recorded', () {
      final more = [...base, tx(amount: 10, at: dec(3))];
      expect(monthFingerprint(profile(more)),
          isNot(monthFingerprint(profile(base))));
    });

    test('changes when a payment is labelled', () {
      final labelled = [
        tx(amount: 1000, at: dec(1), categoryId: 'bills'),
        base[1],
        base[2],
      ];
      expect(monthFingerprint(profile(labelled)),
          isNot(monthFingerprint(profile(base))));
    });

    test('changes when something is confirmed in the inbox', () {
      final waiting = [...base, tx(amount: 400, at: dec(4), status: 'needs_review')];
      final confirmed = [...base, tx(amount: 400, at: dec(4))];
      expect(monthFingerprint(profile(waiting)),
          isNot(monthFingerprint(profile(confirmed))));
    });

    test('changes when the engine changes, so a new model gets a fresh look',
        () {
      expect(monthFingerprint(profile(base), backendId: 'taracore'),
          isNot(monthFingerprint(profile(base), backendId: 'aicore')));
    });

    test('is filed under the month it describes', () {
      expect(monthKeyOf(DateTime(2026, 12, 8)), '2026-12');
      expect(monthKeyOf(DateTime(2026, 1, 31)), '2026-01');
    });
  });
}
