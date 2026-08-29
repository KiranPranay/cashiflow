import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/presentation/accounts/statement_rows.dart';

/// A statement reads newest-first, but a running balance can only be worked out
/// oldest-first. These lock down that the reversal is display-only and that a
/// long history is paged rather than built whole.
void main() {
  TransactionModel tx(String id, int day, int hour, double amount, String type,
          {int minute = 0}) =>
      TransactionModel(
        id: id,
        amount: amount,
        timestamp: DateTime(2026, 8, day, hour, minute),
        title: id,
        type: type,
        accountId: 'k',
        status: 'success',
      );

  AccountModel account({double opening = 1000}) => AccountModel(
        id: 'k',
        name: 'Kotak',
        type: 'Bank',
        balance: 0,
        openingBalance: opening,
      );

  List<StatementRow> rowsFor(List<TransactionModel> txs, {int pageSize = 40}) =>
      buildStatementRows(
        ledger: buildLedger(account(), txs),
        openingBalance: 1000,
        pageSize: pageSize,
      );

  test('running balance is still computed oldest-first', () {
    final ledger = buildLedger(account(), [
      tx('a', 1, 9, 100, 'Expense'),
      tx('b', 1, 18, 50, 'Income'),
      tx('c', 2, 10, 200, 'Expense'),
    ]);
    expect(ledger.map((e) => e.tx.id).toList(), ['a', 'b', 'c']);
    expect(ledger.map((e) => e.balanceAfter).toList(), [900, 950, 750]);
  });

  test('entries are listed newest first', () {
    final rows = rowsFor([
      tx('oldest', 1, 9, 100, 'Expense'),
      tx('middle', 2, 9, 100, 'Expense'),
      tx('newest', 3, 9, 100, 'Expense'),
    ]);
    final ids = [
      for (final r in rows)
        if (r is EntryRow) r.entry.tx.id
    ];
    expect(ids, ['newest', 'middle', 'oldest']);
  });

  test('each day is headed by its date, then its closing balance', () {
    final rows = rowsFor([
      tx('morning', 1, 9, 100, 'Expense'),
      tx('evening', 1, 20, 100, 'Expense'),
    ]);
    // month close, day header, day close, then the day's entries newest-first
    expect(rows[0], isA<ClosingRow>().having((r) => r.isMonth, 'isMonth', true));
    expect(rows[1], isA<DayHeaderRow>());
    expect(rows[2], isA<ClosingRow>().having((r) => r.isMonth, 'isMonth', false));
    expect((rows[3] as EntryRow).entry.tx.id, 'evening');
    expect((rows[4] as EntryRow).entry.tx.id, 'morning');
  });

  test("a day's closing balance is that day's last running balance", () {
    final rows = rowsFor([
      tx('d1a', 1, 9, 100, 'Expense'), // 900
      tx('d1b', 1, 20, 100, 'Expense'), // 800
      tx('d2a', 2, 9, 300, 'Expense'), // 500
    ]);
    final dayCloses = [
      for (final r in rows)
        if (r is ClosingRow && !r.isMonth) r.balance
    ];
    // newest day first
    expect(dayCloses, [500, 800]);
  });

  test('a month closing appears once, above its newest day', () {
    final rows = rowsFor([
      tx('jul', 1, 9, 100, 'Expense'),
      tx('aug1', 2, 9, 100, 'Expense'),
      tx('aug2', 3, 9, 100, 'Expense'),
    ]);
    final monthCloses = rows.whereType<ClosingRow>().where((r) => r.isMonth).toList();
    // All three are in August here, so exactly one month close.
    expect(monthCloses, hasLength(1));
    expect(rows.indexOf(monthCloses.single), 0);
  });

  test('separate months each get their own closing', () {
    final rows = buildStatementRows(
      ledger: buildLedger(account(), [
        TransactionModel(
            id: 'jul',
            amount: 100,
            timestamp: DateTime(2026, 7, 30, 9),
            title: 'jul',
            type: 'Expense',
            accountId: 'k',
            status: 'success'),
        tx('aug', 3, 9, 100, 'Expense'),
      ]),
      openingBalance: 1000,
    );
    final months =
        rows.whereType<ClosingRow>().where((r) => r.isMonth).map((r) => r.cutoff.month);
    expect(months, [8, 7]);
  });

  test('the opening balance closes out the list when everything is shown', () {
    final rows = rowsFor([tx('only', 1, 9, 100, 'Expense')]);
    expect(rows.last, isA<OpeningRow>().having((r) => r.balance, 'balance', 1000));
    expect(rows.whereType<LoadMoreRow>(), isEmpty);
  });

  group('paging', () {
    // Distinct timestamps: rows sharing an instant have no defined order.
    final many = [
      for (var i = 0; i < 55; i++)
        tx('row$i', 1 + (i ~/ 20), 9, 10, 'Expense', minute: i % 20)
    ];

    test('only the newest page is built', () {
      final rows = rowsFor(many, pageSize: 40);
      final ids = [
        for (final r in rows)
          if (r is EntryRow) r.entry.tx.id
      ];
      expect(ids, hasLength(40));
      expect(ids.first, 'row54');
      expect(ids, isNot(contains('row0')));
    });

    test('the older items are offered rather than dropped', () {
      final rows = rowsFor(many, pageSize: 40);
      expect(rows.last, isA<LoadMoreRow>().having((r) => r.remaining, 'remaining', 15));
      // The opening balance is withheld until the history is fully loaded, so
      // it can never appear above older entries.
      expect(rows.whereType<OpeningRow>(), isEmpty);
    });

    test('paged rows keep the balances they had in the full ledger', () {
      final full = buildLedger(account(), many);
      final rows = rowsFor(many, pageSize: 40);
      final newest = rows.whereType<EntryRow>().first.entry;
      expect(newest.balanceAfter, full.last.balanceAfter);
    });

    test('loading more reveals the rest and then the opening balance', () {
      final rows = rowsFor(many, pageSize: 80);
      expect(rows.whereType<EntryRow>(), hasLength(55));
      expect(rows.last, isA<OpeningRow>());
    });
  });

  test('an empty ledger is just the opening balance', () {
    final rows = rowsFor([]);
    expect(rows, hasLength(1));
    expect(rows.single, isA<OpeningRow>());
  });
}
