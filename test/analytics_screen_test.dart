import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/presentation/analytics/analytics_screen.dart';

TransactionModel _tx({
  required double amount,
  required DateTime at,
  String type = 'Expense',
  String status = 'success',
  String title = 'Shop',
  String? categoryId,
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
      status: status,
      isSelfTransfer: isSelfTransfer,
    );

void main() {
  // The screen reads the real clock for "this month", so fixtures are stamped
  // into the month the test runs in.
  final now = DateTime.now();
  DateTime onDay(int day) => DateTime(now.year, now.month, day, 10);
  DateTime lastMonthDay(int day) => DateTime(now.year, now.month - 1, day, 10);

  final categories = [
    CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
    CategoryModel(id: 'travel', name: 'Transport', type: 'Expense'),
  ];

  /// A figure can honestly appear in several cards at once — the month total is
  /// also "Went out", and may be the biggest payee too — so assertions about a
  /// particular figure are scoped to the card that is being tested.
  Finder inCardWith(String label, Finder target) => find.descendant(
        of: find.ancestor(of: find.text(label), matching: find.byType(Card)),
        matching: target,
      );

  Future<void> pump(
    WidgetTester tester,
    List<TransactionModel> txs, {
    List<CategoryModel>? cats,
  }) async {
    // Tall enough that every card is built, so a finder failing means the card
    // is genuinely absent rather than merely scrolled out of the viewport.
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        transactionsStreamProvider.overrideWith((ref) => Stream.value(txs)),
        categoriesStreamProvider
            .overrideWith((ref) => Stream.value(cats ?? categories)),
        // No on-device engine configured, so the app's own ranking of the
        // insights stands and nothing asks a model anything.
        userSettingsStreamProvider.overrideWith((ref) => Stream.value(null)),
      ],
      child: const MaterialApp(home: AnalyticsScreen()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('an empty ledger explains itself instead of drawing zeroes',
      (tester) async {
    await pump(tester, const []);
    expect(find.text('Nothing to show yet'), findsOneWidget);
  });

  testWidgets('reports the month total and how many payments it is',
      (tester) async {
    await pump(tester, [
      _tx(amount: 1000, at: onDay(2), categoryId: 'food'),
      _tx(amount: 600, at: onDay(4), categoryId: 'travel'),
    ]);

    expect(find.text('Spent this month'), findsOneWidget);
    expect(inCardWith('Spent this month', find.text('₹1,600')), findsOneWidget);
    expect(find.text('across 2 payments'), findsOneWidget);
  });

  testWidgets('leaves self transfers and card rotations out of the total',
      (tester) async {
    await pump(tester, [
      _tx(amount: 1000, at: onDay(2), categoryId: 'food'),
      // A rotation of this size would otherwise dwarf the real spending.
      _tx(amount: 26777, at: onDay(3), isSelfTransfer: true),
      _tx(amount: 5000, at: onDay(5), type: 'Transfer'),
    ]);

    expect(inCardWith('Spent this month', find.text('₹1,000')), findsOneWidget);
    expect(find.textContaining('26,777'), findsNothing);
    expect(find.textContaining('5,000'), findsNothing);
    expect(find.text('across 1 payment'), findsOneWidget);
  });

  testWidgets('compares against last month', (tester) async {
    await pump(tester, [
      _tx(amount: 800, at: onDay(2), categoryId: 'food'),
      _tx(amount: 1600, at: lastMonthDay(10), categoryId: 'food'),
    ]);

    // Half of last month's spending, so 50% less.
    expect(find.text('50% less than last month'), findsOneWidget);
  });

  testWidgets('says nothing about a comparison when there is none',
      (tester) async {
    await pump(tester, [_tx(amount: 800, at: onDay(2), categoryId: 'food')]);
    expect(find.textContaining('than last month'), findsNothing);
  });

  testWidgets('discloses captures that are waiting to be checked',
      (tester) async {
    await pump(tester, [
      _tx(amount: 1000, at: onDay(2), categoryId: 'food'),
      _tx(amount: 250, at: onDay(3), status: 'needs_review'),
    ]);

    expect(inCardWith('Spent this month', find.text('₹1,000')), findsOneWidget);
    expect(
        find.textContaining('₹250.00 is waiting to be checked'), findsOneWidget);
  });

  testWidgets('breaks the month down by category, largest first',
      (tester) async {
    await pump(tester, [
      _tx(amount: 300, at: onDay(2), categoryId: 'food'),
      _tx(amount: 900, at: onDay(3), categoryId: 'travel'),
      _tx(amount: 200, at: onDay(4)),
    ]);

    expect(find.text('Where it went'), findsOneWidget);
    expect(find.text('Transport'), findsOneWidget);
    expect(find.text('Food & Dining'), findsOneWidget);
    expect(find.text('Uncategorised'), findsOneWidget);
    // 900 of 1400 is 64%.
    expect(find.text('64%'), findsOneWidget);
  });

  testWidgets('lists the biggest payees, grouping repeat spellings',
      (tester) async {
    await pump(tester, [
      _tx(amount: 120, at: onDay(2), title: 'SWIGGY'),
      _tx(amount: 80, at: onDay(3), title: 'swiggy'),
      _tx(amount: 300, at: onDay(4), title: 'BLINKIT'),
    ]);

    expect(find.text('Biggest payees'), findsOneWidget);
    expect(find.text('BLINKIT'), findsOneWidget);
    expect(find.text('SWIGGY'), findsOneWidget);
    expect(find.text('2 payments'), findsOneWidget);
  });

  testWidgets('shows the pace of a month still running', (tester) async {
    await pump(tester, [_tx(amount: 1000, at: onDay(1), categoryId: 'food')]);

    expect(find.text('Pace'), findsOneWidget);
    expect(find.textContaining('Day ${now.day} of'), findsOneWidget);
    expect(find.text('On track for'), findsOneWidget);
  });

  testWidgets('moving back a month changes the month on screen',
      (tester) async {
    await pump(tester, [
      _tx(amount: 1000, at: onDay(2), categoryId: 'food'),
      _tx(amount: 4321, at: lastMonthDay(10), categoryId: 'food'),
    ]);

    expect(inCardWith('Spent this month', find.text('₹1,000')), findsOneWidget);

    await tester.tap(find.widgetWithIcon(IconButton, Icons.chevron_left));
    await tester.pumpAndSettle();

    expect(inCardWith('Spent this month', find.text('₹4,321')), findsOneWidget);
    // A month already over is not projected forward.
    expect(find.text('Pace'), findsNothing);
  });

  testWidgets('cannot be moved past the current month', (tester) async {
    await pump(tester, [_tx(amount: 1000, at: onDay(2), categoryId: 'food')]);

    final forward = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.chevron_right));
    expect(forward.onPressed, isNull);

    // And the one going back is live, so the control is disabled in one
    // direction only.
    final back = tester
        .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.chevron_left));
    expect(back.onPressed, isNotNull);
  });
}
