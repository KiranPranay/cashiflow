import 'package:excel/excel.dart' hide Border;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/excel_export_service.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/transaction_filter.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/presentation/transactions/export_sheet.dart';

/// Reading back a numeric cell yields IntCellValue for whole numbers and
/// DoubleCellValue otherwise, so normalise before comparing.
num? _num(CellValue? v) => switch (v) {
      IntCellValue(:final value) => value,
      DoubleCellValue(:final value) => value,
      _ => null,
    };

String? _text(CellValue? v) =>
    v is TextCellValue ? v.value.toString() : v?.toString();

/// Finds the value in column [col] of the row whose column 0 equals [label].
CellValue? _rowValue(Sheet sheet, String label, int col) {
  for (final row in sheet.rows) {
    if (row.isEmpty) continue;
    if (_text(row[0]?.value) == label) return row[col]?.value;
  }
  return null;
}

TransactionModel _tx(
  String id,
  double amount,
  String type,
  DateTime at, {
  String? categoryId,
  String accountId = 'acc_hdfc',
  String? destinationAccountId,
  String status = 'success',
}) =>
    TransactionModel(
      id: id,
      amount: amount,
      timestamp: at,
      title: 'Tx $id',
      type: type,
      accountId: accountId,
      categoryId: categoryId,
      destinationAccountId: destinationAccountId,
      status: status,
    );

void main() {
  final accounts = [
    AccountModel(id: 'acc_hdfc', name: 'HDFC Bank', type: 'Bank', balance: 0),
    AccountModel(id: 'acc_cash', name: 'Cash', type: 'Cash', balance: 0),
  ];
  final categories = [
    CategoryModel(id: 'cat_food', name: 'Food', type: 'Expense'),
    CategoryModel(id: 'cat_sal', name: 'Salary', type: 'Income'),
  ];

  final transactions = [
    _tx('1', 50000, 'Income', DateTime(2026, 7, 1, 9, 30), categoryId: 'cat_sal'),
    _tx('2', 1234.56, 'Expense', DateTime(2026, 7, 3, 14, 5), categoryId: 'cat_food'),
    _tx('3', 2000, 'Expense', DateTime(2026, 7, 9, 18, 45)),
    _tx('4', 5000, 'Transfer', DateTime(2026, 7, 10, 11, 0),
        destinationAccountId: 'acc_cash'),
  ];

  final service = ExcelExportService();

  ExcelExportRequest request([List<TransactionModel>? txs]) => service.buildRequest(
        transactions: txs ?? transactions,
        accounts: accounts,
        categories: categories,
        periodLabel: 'Jul 2026',
        rangeLabel: '01 Jul 2026 – 31 Jul 2026',
        filterLabel: 'All accounts, all categories',
        generatedAt: DateTime(2026, 7, 16, 14, 32),
      );

  /// Exercises the same top-level entry point that `compute` runs on the
  /// background isolate.
  Excel build([List<TransactionModel>? txs]) {
    final bytes = buildExcelWorkbook(request(txs));
    expect(bytes, isNotNull, reason: 'workbook should encode');
    return Excel.decodeBytes(bytes!);
  }

  group('workbook structure', () {
    test('has exactly a Summary and a Transactions sheet', () {
      final excel = build();
      expect(excel.tables.keys, containsAll(['Summary', 'Transactions']));
      // The seeded Sheet1 is renamed, not left behind.
      expect(excel.tables.keys, hasLength(2));
      expect(excel.getDefaultSheet(), 'Summary');
    });

    test('transaction rows carry the expected columns and values', () {
      final sheet = build().tables['Transactions']!;

      expect(
        sheet.rows.first.map((c) => _text(c?.value)).toList(),
        ['Date', 'Time', 'Title', 'Type', 'Category', 'Account', 'To Account',
            'Reference No', 'Notes', 'Amount'],
      );
      expect(sheet.rows.length, transactions.length + 1);

      final first = sheet.rows[1];
      expect(first[0]?.value, isA<DateCellValue>());
      expect((first[0]!.value as DateCellValue).day, 1);
      expect(_text(first[3]?.value), 'Income');
      expect(_text(first[4]?.value), 'Salary');
      expect(_text(first[5]?.value), 'HDFC Bank');
      expect(_num(first[9]?.value), 50000);

      // Fractional amounts survive the round trip.
      expect(_num(sheet.rows[2][9]?.value), closeTo(1234.56, 0.001));
      // A missing category is labelled, not blank.
      expect(_text(sheet.rows[3][4]?.value), 'Uncategorised');
      // Transfers name their destination account.
      expect(_text(sheet.rows[4][6]?.value), 'Cash');
      // A transfer has no category by nature, so it is left blank rather than
      // implying the user forgot to categorise it.
      expect(_text(sheet.rows[4][4]?.value), '');
    });

    test('amount cells keep a currency format, dates keep a date format', () {
      final sheet = build().tables['Transactions']!;
      expect(sheet.rows[1][9]?.cellStyle?.numberFormat.formatCode,
          contains('₹'));
      expect(sheet.rows[1][0]?.cellStyle?.numberFormat.formatCode, 'dd-mmm-yyyy');
    });
  });

  group('summary totals', () {
    test('income and expense are summed, transfers excluded from both', () {
      final summary = build().tables['Summary']!;

      expect(_num(_rowValue(summary, 'Total income', 1)), 50000);
      expect(_num(_rowValue(summary, 'Total expense', 1)), closeTo(3234.56, 0.001));
      expect(_num(_rowValue(summary, 'Net (income − expense)', 1)),
          closeTo(46765.44, 0.001));
      // The transfer is reported on its own line and never folded into net.
      expect(_num(_rowValue(summary, 'Transferred between accounts', 1)), 5000);
      expect(_text(_rowValue(summary, 'Transactions', 1)), '4');
      expect(_text(_rowValue(summary, 'Period', 1)), 'Jul 2026');
    });

    test('builds over a real isolate via compute', () async {
      // Guards the reason ExportRow exists: TransactionModel is a HiveObject
      // holding a Box reference and cannot be sent to an isolate. If the
      // request ever regains an unsendable field, this throws.
      final bytes = await service.buildWorkbook(request());
      expect(bytes, isNotNull);
      final summary = Excel.decodeBytes(bytes!).tables['Summary']!;
      expect(_num(_rowValue(summary, 'Total income', 1)), 50000);
    });

    test('an empty transaction list still produces a valid workbook', () {
      final excel = build([]);
      expect(excel.tables.keys, containsAll(['Summary', 'Transactions']));
      expect(_num(_rowValue(excel.tables['Summary']!, 'Total income', 1)), 0);
    });

    test('a period that balances to zero nets exactly zero, not -0.00', () {
      // 0.1 + 0.2 - 0.3 drifts to ~-5.5e-17 in raw double arithmetic, which the
      // currency format would render as a red "-₹0.00".
      final balanced = [
        _tx('a', 0.1, 'Income', DateTime(2026, 7, 1)),
        _tx('b', 0.2, 'Income', DateTime(2026, 7, 2)),
        _tx('c', 0.3, 'Expense', DateTime(2026, 7, 3)),
      ];
      final net = _num(_rowValue(build(balanced).tables['Summary']!,
          'Net (income − expense)', 1));
      expect(net, 0);
      expect(net!.isNegative, isFalse);
    });

    test('accounts sharing a display name stay separate rows', () {
      final dupes = [
        AccountModel(id: 'x1', name: 'Cash', type: 'Cash', balance: 0),
        AccountModel(id: 'x2', name: 'Cash', type: 'Cash', balance: 0),
      ];
      final bytes = buildExcelWorkbook(service.buildRequest(
        transactions: [
          _tx('1', 100, 'Expense', DateTime(2026, 7, 1), accountId: 'x1'),
          _tx('2', 250, 'Expense', DateTime(2026, 7, 2), accountId: 'x2'),
        ],
        accounts: dupes,
        categories: categories,
        periodLabel: 'Jul 2026',
        rangeLabel: 'r',
        filterLabel: 'f',
        generatedAt: DateTime(2026, 7, 16),
      ));
      final summary = Excel.decodeBytes(bytes!).tables['Summary']!;
      // Grouping is by id, so two same-named accounts do not merge into ₹350.
      final cashRows = summary.rows
          .where((r) => r.isNotEmpty && _text(r[0]?.value) == 'Cash')
          .toList();
      expect(cashRows, hasLength(2));
      expect(cashRows.map((r) => _num(r[3]?.value)), containsAll([100, 250]));
    });
  });

  group('file name', () {
    test('slugs the period and stamps the date', () {
      expect(
        service.buildFileName('01 Jul 2026 – 31 Jul 2026', DateTime(2026, 7, 16)),
        'Cashi_Flow_Transactions_01_Jul_2026_31_Jul_2026_20260716.xlsx',
      );
      expect(service.buildFileName('FY 2026-27', DateTime(2026, 7, 16)),
          'Cashi_Flow_Transactions_FY_2026_27_20260716.xlsx');
    });
  });

  group('export periods', () {
    test('this month spans the whole calendar month', () {
      final r = resolveExportRange(ExportPeriod.thisMonth, DateTime(2026, 7, 16))!;
      expect(r.start, DateTime(2026, 7, 1));
      expect(r.contains(DateTime(2026, 7, 31, 23, 59, 59)), isTrue);
      expect(r.contains(DateTime(2026, 8, 1)), isFalse);
      expect(r.contains(DateTime(2026, 6, 30, 23, 59)), isFalse);
    });

    test('last month wraps the year boundary', () {
      final r = resolveExportRange(ExportPeriod.lastMonth, DateTime(2026, 1, 10))!;
      expect(r.start, DateTime(2025, 12, 1));
      expect(r.contains(DateTime(2025, 12, 31, 23, 59)), isTrue);
      expect(r.contains(DateTime(2026, 1, 1)), isFalse);
    });

    test('last month handles a 28-day February', () {
      final r = resolveExportRange(ExportPeriod.lastMonth, DateTime(2026, 3, 5))!;
      expect(r.start, DateTime(2026, 2, 1));
      expect(r.contains(DateTime(2026, 2, 28, 23, 59)), isTrue);
      expect(r.contains(DateTime(2026, 3, 1)), isFalse);
    });

    test('last 3 months covers the current month plus the two before it', () {
      final r = resolveExportRange(ExportPeriod.last3Months, DateTime(2026, 1, 15))!;
      expect(r.start, DateTime(2025, 11, 1));
      expect(r.contains(DateTime(2026, 1, 31, 23, 59)), isTrue);
    });

    test('financial year runs April to March', () {
      final inJuly = resolveExportRange(
          ExportPeriod.thisFinancialYear, DateTime(2026, 7, 16))!;
      expect(inJuly.start, DateTime(2026, 4, 1));
      expect(inJuly.contains(DateTime(2027, 3, 31, 23, 59)), isTrue);
      expect(inJuly.contains(DateTime(2027, 4, 1)), isFalse);

      // January falls in the FY that opened the previous April.
      final inJan = resolveExportRange(
          ExportPeriod.thisFinancialYear, DateTime(2026, 1, 5))!;
      expect(inJan.start, DateTime(2025, 4, 1));
      expect(financialYearLabel(DateTime(2026, 1, 5)), 'FY 2025-26');
      expect(financialYearLabel(DateTime(2026, 7, 16)), 'FY 2026-27');
    });

    test('all time applies no bound', () {
      expect(resolveExportRange(ExportPeriod.allTime, DateTime(2026, 7, 16)),
          isNull);
    });

    test('a custom range is inclusive of both end days', () {
      final r = resolveExportRange(
        ExportPeriod.custom,
        DateTime(2026, 7, 16),
        customStart: DateTime(2026, 7, 5, 13, 0),
        customEnd: DateTime(2026, 7, 6, 8, 0),
      )!;
      // Times on the picked days are ignored; the whole day is included.
      expect(r.contains(DateTime(2026, 7, 5, 0, 0, 1)), isTrue);
      expect(r.contains(DateTime(2026, 7, 6, 23, 59, 59)), isTrue);
      expect(r.contains(DateTime(2026, 7, 7)), isFalse);
    });
  });

  group('export sheet', () {
    // The sheet reads its default period from the real clock, so its fixtures
    // are stamped into the month the test runs in. Dates fixed to one calendar
    // month would fall out of "This Month" as soon as that month passed.
    final thisMonth = DateTime.now();
    DateTime onDay(int day, [int hour = 0, int minute = 0]) =>
        DateTime(thisMonth.year, thisMonth.month, day, hour, minute);

    final currentMonthTransactions = [
      _tx('1', 50000, 'Income', onDay(1, 9, 30), categoryId: 'cat_sal'),
      _tx('2', 1234.56, 'Expense', onDay(3, 14, 5), categoryId: 'cat_food'),
      _tx('3', 2000, 'Expense', onDay(9, 18, 45)),
      _tx('4', 5000, 'Transfer', onDay(10, 11, 0),
          destinationAccountId: 'acc_cash'),
    ];

    Future<void> pumpSheet(
      WidgetTester tester, {
      DateTime? initialStart,
      DateTime? initialEnd,
    }) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          transactionsStreamProvider
              .overrideWith((ref) => Stream.value(currentMonthTransactions)),
          accountsStreamProvider.overrideWith((ref) => Stream.value(accounts)),
          categoriesStreamProvider
              .overrideWith((ref) => Stream.value(categories)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ExportSheet(initialStart: initialStart, initialEnd: initialEnd),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('opening the date picker on an inherited far-future range does '
        'not blow the picker bounds', (tester) async {
      // The history screen's own picker allows dates up to 2100, and hands that
      // range to the sheet. If the sheet's picker used a tighter lastDate,
      // showDateRangePicker would assert on initialDateRange being out of range.
      await pumpSheet(tester,
          initialStart: DateTime(2029, 1, 1), initialEnd: DateTime(2029, 12, 31));

      expect(find.text('01 Jan 2029 – 31 Dec 2029'), findsOneWidget);
      await tester.tap(find.text('01 Jan 2029 – 31 Dec 2029'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Select export range'), findsOneWidget);
    });

    testWidgets('defaults to this month and previews the matching totals',
        (tester) async {
      await pumpSheet(tester);
      expect(find.text('Export to Excel'), findsOneWidget);
      // All four fixtures are stamped in the current month, the default period.
      expect(find.textContaining('4 transactions'), findsOneWidget);
      expect(find.text('₹50,000.00'), findsOneWidget); // income
      expect(find.text('₹3,234.56'), findsOneWidget); // expense
      expect(find.text('₹46,765.44'), findsOneWidget); // net
    });
  });

  group('transaction filter', () {
    test('drops non-settled transactions', () {
      final txs = [
        ...transactions,
        _tx('5', 999, 'Expense', DateTime(2026, 7, 4), status: 'needs_review'),
        _tx('6', 888, 'Expense', DateTime(2026, 7, 4), status: 'pending'),
      ];
      final result = const TransactionFilter().apply(txs);
      expect(result.map((t) => t.id), ['4', '3', '2', '1']);
    });

    test('account filter includes transfers landing in that account', () {
      final result =
          const TransactionFilter(accountId: 'acc_cash').apply(transactions);
      // Tx 4 targets acc_cash as its destination, so it belongs to that account.
      expect(result.map((t) => t.id), ['4']);
    });

    test('sorts oldest first when asked', () {
      final result =
          const TransactionFilter(newestFirst: false).apply(transactions);
      expect(result.map((t) => t.id), ['1', '2', '3', '4']);
      expect(const TransactionFilter().apply(transactions).map((t) => t.id),
          ['4', '3', '2', '1']);
    });

    test('range filter is applied alongside category', () {
      final result = TransactionFilter(
        range: resolveExportRange(ExportPeriod.thisMonth, DateTime(2026, 7, 16)),
        categoryId: 'cat_food',
      ).apply(transactions);
      expect(result.map((t) => t.id), ['2']);
    });
  });
}
