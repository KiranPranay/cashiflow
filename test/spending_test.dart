import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/spending.dart';

TransactionModel _tx({
  required double amount,
  required DateTime at,
  String type = 'Expense',
  String status = 'success',
  String title = 'Shop',
  String? categoryId,
  String? destinationAccountId,
  bool isSelfTransfer = false,
}) =>
    TransactionModel(
      id: '${at.microsecondsSinceEpoch}-$amount-$title',
      amount: amount,
      timestamp: at,
      title: title,
      type: type,
      accountId: 'acc',
      categoryId: categoryId,
      destinationAccountId: destinationAccountId,
      status: status,
      isSelfTransfer: isSelfTransfer,
    );

void main() {
  final categories = [
    CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
    CategoryModel(id: 'travel', name: 'Transport', type: 'Expense'),
  ];

  group('what counts as spending', () {
    test('a confirmed expense counts', () {
      expect(countsAsSpending(_tx(amount: 100, at: DateTime(2026, 12, 3))),
          isTrue);
    });

    test('a self transfer never counts', () {
      // 50 of these in one reconciled cycle: moving your own money between
      // your own accounts is not spending it.
      expect(
          countsAsSpending(_tx(
              amount: 5000, at: DateTime(2026, 12, 3), isSelfTransfer: true)),
          isFalse);
    });

    test('a credit card rotation never counts', () {
      // 47 of these in the same cycle. The purchases the payment settles were
      // already recorded on the card.
      expect(
          countsAsSpending(_tx(
              amount: 26777,
              at: DateTime(2026, 12, 3),
              type: 'Transfer',
              destinationAccountId: 'card')),
          isFalse);
    });

    test('a reconciliation adjustment never counts', () {
      expect(
          countsAsSpending(_tx(
              amount: 760,
              at: DateTime(2026, 12, 3),
              type: kAdjustmentType)),
          isFalse);
    });

    test('an unreviewed capture does not count yet', () {
      expect(
          countsAsSpending(_tx(
              amount: 100,
              at: DateTime(2026, 12, 3),
              status: 'needs_review')),
          isFalse);
      expect(
          countsAsSpending(
              _tx(amount: 100, at: DateTime(2026, 12, 3), status: 'cancelled')),
          isFalse);
    });

    test('income counts as earning, not spending', () {
      final salary =
          _tx(amount: 50000, at: DateTime(2026, 12, 1), type: 'Income');
      expect(countsAsEarning(salary), isTrue);
      expect(countsAsSpending(salary), isFalse);
    });

    test('a self transfer is not earning either', () {
      // "Received Rs.500 from <your own name>" moves a balance but earns
      // nothing, and counting it would inflate both sides of the month.
      expect(
          countsAsEarning(_tx(
              amount: 500,
              at: DateTime(2026, 12, 1),
              type: 'Income',
              isSelfTransfer: true)),
          isFalse);
    });
  });

  group('monthly series', () {
    final txs = [
      _tx(amount: 100, at: DateTime(2026, 12, 2)),
      _tx(amount: 50, at: DateTime(2026, 12, 20)),
      _tx(amount: 400, at: DateTime(2026, 11, 15)),
      _tx(amount: 900, at: DateTime(2026, 10, 1)),
      _tx(amount: 7000, at: DateTime(2026, 12, 5), isSelfTransfer: true),
      _tx(amount: 20000, at: DateTime(2026, 12, 6), type: 'Income'),
      // Older than the window asked for.
      _tx(amount: 123, at: DateTime(2026, 5, 9)),
    ];

    test('runs oldest to newest and ends on the given month', () {
      final series = monthlySpend(txs, upTo: DateTime(2026, 12, 8), months: 4);
      expect(series.map((m) => shortMonthLabel(m.month)),
          ['Sep', 'Oct', 'Nov', 'Dec']);
      expect(series.map((m) => m.spent), [0, 900, 400, 150]);
      expect(series.last.earned, 20000);
      expect(series.last.net, 20000 - 150);
    });

    test('keeps empty months as zeroes rather than gaps', () {
      final series = monthlySpend(txs, upTo: DateTime(2026, 12, 8), months: 6);
      expect(series.length, 6);
      expect(series.first.spent, 0); // July
      expect(series.every((m) => m.spent >= 0), isTrue);
    });

    test('crosses a year boundary on the calendar, not by day arithmetic', () {
      final series = monthlySpend(
        [_tx(amount: 10, at: DateTime(2025, 12, 31))],
        upTo: DateTime(2026, 1, 5),
        months: 3,
      );
      expect(series.map((m) => shortMonthLabel(m.month)), ['Nov', 'Dec', 'Jan']);
      expect(series[1].spent, 10);
    });
  });

  group('category breakdown', () {
    final txs = [
      _tx(amount: 300, at: DateTime(2026, 12, 2), categoryId: 'food'),
      _tx(amount: 100, at: DateTime(2026, 12, 4), categoryId: 'food'),
      _tx(amount: 600, at: DateTime(2026, 12, 7), categoryId: 'travel'),
      _tx(amount: 1000, at: DateTime(2026, 12, 7), categoryId: 'deleted_cat'),
      _tx(amount: 9999, at: DateTime(2026, 11, 30), categoryId: 'food'),
    ];

    List<CategorySpend> rows() => spendByCategory(
          txs,
          categories,
          from: DateTime(2026, 12),
          to: DateTime(2027, 1),
        );

    test('groups and sorts by amount, largest first', () {
      expect(rows().map((r) => r.name),
          [kUncategorisedLabel, 'Transport', 'Food & Dining']);
      expect(rows().map((r) => r.amount), [1000, 600, 400]);
      expect(rows().firstWhere((r) => r.name == 'Food & Dining').count, 2);
    });

    test('shares add up to the whole', () {
      final total = rows().fold<double>(0, (s, r) => s + r.share);
      expect(total, closeTo(1.0, 1e-9));
    });

    test('a deleted category reads as uncategorised, not as a raw id', () {
      final orphan = rows().first;
      expect(orphan.categoryId, isNull);
      expect(orphan.name, kUncategorisedLabel);
    });

    test('the window excludes its end so a month cannot be counted twice', () {
      // The Rs.9,999 on 30 Nov belongs to November and must stay there.
      expect(rows().fold<double>(0, (s, r) => s + r.amount), 2000);
    });
  });

  group('top merchants', () {
    test('groups the same shop spelled differently', () {
      final rows = topMerchants(
        [
          _tx(amount: 120, at: DateTime(2026, 12, 1), title: 'SWIGGY'),
          _tx(amount: 80, at: DateTime(2026, 12, 3), title: 'swiggy'),
          _tx(amount: 300, at: DateTime(2026, 12, 4), title: 'BLINKIT'),
        ],
        from: DateTime(2026, 12),
        to: DateTime(2027, 1),
      );
      expect(rows.map((r) => r.name), ['BLINKIT', 'SWIGGY']);
      expect(rows.last.amount, 200);
      expect(rows.last.count, 2);
    });

    test('honours the limit and skips nameless rows', () {
      final rows = topMerchants(
        [
          for (var i = 1; i <= 8; i++)
            _tx(amount: i * 10, at: DateTime(2026, 12, i), title: 'Shop $i'),
          _tx(amount: 9999, at: DateTime(2026, 12, 9), title: '   '),
        ],
        from: DateTime(2026, 12),
        to: DateTime(2027, 1),
        limit: 3,
      );
      expect(rows.length, 3);
      expect(rows.first.name, 'Shop 8');
    });
  });

  group('month overview', () {
    final now = DateTime(2026, 12, 8, 18, 0);
    final txs = [
      _tx(amount: 1000, at: DateTime(2026, 12, 2)),
      _tx(amount: 600, at: DateTime(2026, 12, 6)),
      _tx(amount: 40000, at: DateTime(2026, 12, 1), type: 'Income'),
      _tx(amount: 3200, at: DateTime(2026, 11, 20)),
      _tx(amount: 250, at: DateTime(2026, 12, 7), status: 'needs_review'),
      _tx(amount: 26777, at: DateTime(2026, 12, 3), isSelfTransfer: true),
    ];

    test('reports this month against the last', () {
      final o = overviewFor(txs, now: now);
      expect(o.spent, 1600);
      expect(o.earned, 40000);
      expect(o.net, 38400);
      expect(o.previousSpent, 3200);
      expect(o.transactionCount, 2);
      expect(o.changeOnLastMonth, closeTo((1600 - 3200) / 3200, 1e-9));
    });

    test('discloses what is waiting to be reviewed instead of dropping it', () {
      expect(overviewFor(txs, now: now).awaitingReview, 250);
    });

    test('projects the month from the days that have happened', () {
      final o = overviewFor(txs, now: now);
      expect(o.daysElapsed, 8);
      expect(o.daysInThisMonth, 31);
      expect(o.dailyAverage, closeTo(200, 1e-9));
      expect(o.projected, closeTo(6200, 1e-9));
      expect(o.isPartial, isTrue);
    });

    test('a month that is over is not partial and not projected forward', () {
      final o = overviewFor(txs, now: DateTime(2026, 12, 31, 23, 59));
      expect(o.isPartial, isFalse);
      expect(o.projected, closeTo(o.spent, 1e-9));
    });

    test('no comparison is offered when last month had nothing', () {
      final o = overviewFor(
          [_tx(amount: 100, at: DateTime(2026, 12, 2))],
          now: now);
      expect(o.changeOnLastMonth, isNull);
    });

    test('an empty ledger reports zeroes rather than failing', () {
      final o = overviewFor(const <TransactionModel>[], now: now);
      expect(o.spent, 0);
      expect(o.dailyAverage, 0);
      expect(o.projected, 0);
      expect(o.changeOnLastMonth, isNull);
    });
  });
}
