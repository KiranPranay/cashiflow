import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/data/services/month_analysis_cache.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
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
    String? backendId,
    MonthAnalysisCache? cache,
    double? chargeRate,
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
        accountsStreamProvider.overrideWith((ref) => Stream.value([
              AccountModel(
                  id: 'acc', name: 'Test Bank', type: 'Bank', balance: 0),
            ])),
        // No on-device engine configured, so the app's own ranking of the
        // advice stands and nothing asks a model anything.
        userSettingsStreamProvider.overrideWith((ref) => Stream.value(
            backendId == null && chargeRate == null
                ? null
                : UserSettingsModel(
                    localAiBackend: backendId,
                    serviceChargeRate: chargeRate))),
        // Never the real preferences: an in-memory cache per test keeps them
        // independent of each other and of the device.
        monthAnalysisCacheProvider
            .overrideWithValue(cache ?? InMemoryMonthAnalysisCache()),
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

  testWidgets('rates the month and explains the parts of the score',
      (tester) async {
    await pump(tester, [
      _tx(amount: 60000, at: onDay(1), type: 'Income'),
      for (var d = 1; d <= 8; d++)
        _tx(amount: 1000, at: onDay(d), categoryId: 'food', title: 'Shop \$d'),
      _tx(amount: 9000, at: lastMonthDay(10), categoryId: 'food'),
    ]);

    expect(find.text('How the month went'), findsOneWidget);
    // Every part of the score carries its reason, which is the only bit
    // anybody can act on. Scoped to the rating card, because "Kept" is also
    // the flow card's label for what the month held on to.
    expect(inCardWith('How the month went', find.text('Kept')), findsOneWidget);
    expect(find.textContaining('of what came in was kept'), findsOneWidget);
    expect(find.text('Records'), findsOneWidget);
  });

  testWidgets('will not score a month with almost nothing in it',
      (tester) async {
    await pump(tester, [
      _tx(amount: 100, at: onDay(2), categoryId: 'food'),
      _tx(amount: 100, at: onDay(3), categoryId: 'food'),
    ]);

    expect(find.text('Not enough to judge'), findsOneWidget);
    expect(find.textContaining('too few payments'), findsOneWidget);
  });

  testWidgets('gives advice with a figure in it and something to do',
      (tester) async {
    await pump(tester, [
      _tx(amount: 20000, at: onDay(1), type: 'Income'),
      for (var d = 1; d <= 8; d++)
        _tx(amount: 3000, at: onDay(d), categoryId: 'food', title: 'Shop \$d'),
      _tx(amount: 8000, at: lastMonthDay(10), categoryId: 'food'),
    ]);

    expect(find.text('What to do about it'), findsOneWidget);
    // Rs.24,000 spent against Rs.20,000 in: the month is in the red, and that
    // is the finding that leads.
    expect(find.textContaining('more than it took in'), findsOneWidget);
    expect(find.text('Analyse again'), findsOneWidget);
  });

  testWidgets('says the figures are its own when no engine is configured',
      (tester) async {
    await pump(tester, [
      _tx(amount: 20000, at: onDay(1), type: 'Income'),
      for (var d = 1; d <= 8; d++)
        _tx(amount: 3000, at: onDay(d), categoryId: 'food', title: 'Shop \$d'),
    ]);

    expect(find.textContaining('Worked out on this phone from your own figures'),
        findsOneWidget);
  });

  testWidgets('a thrifty month is reviewed without being nagged',
      (tester) async {
    await pump(tester, [
      _tx(amount: 100000, at: onDay(1), type: 'Income'),
      for (var d = 1; d <= 6; d++)
        _tx(amount: 500, at: onDay(d), categoryId: 'travel', title: 'Bus \$d'),
    ]);

    expect(find.text('How the month went'), findsOneWidget);
    expect(find.textContaining('more than it took in'), findsNothing);
  });

  group('with an on-device engine configured', () {
    const channel = MethodChannel('com.weberq.cashiflow/localai');
    late int calls;

    setUp(() {
      calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'generate') return null;
        calls++;
        // A finding that is real for this fixture but not the one the app
        // ranked first, so a successful pick is visible as a reordering.
        return 'one category dominates';
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    List<TransactionModel> overspentMonth(DateTime Function(int) day) => [
          _tx(amount: 20000, at: day(1), type: 'Income'),
          for (var d = 1; d <= 8; d++)
            _tx(amount: 3000, at: day(d), categoryId: 'food', title: 'Shop \$d'),
        ];

    testWidgets('credits the engine when it picked the lead', (tester) async {
      await pump(tester, overspentMonth(onDay), backendId: 'taracore');
      expect(calls, 1);
      expect(find.textContaining('Tara Core picked this'), findsOneWidget);
    });

    testWidgets('does not ask again when the screen is rebuilt',
        (tester) async {
      await pump(tester, overspentMonth(onDay), backendId: 'taracore');
      expect(calls, 1);

      // A rebuild — a stream tick, a rotation, anything — must not spend the
      // battery asking the same question again.
      await tester.pump();
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('asks once per month, and not again on the way back',
        (tester) async {
      final cache = InMemoryMonthAnalysisCache();
      await pump(
        tester,
        [...overspentMonth(onDay), ...overspentMonth(lastMonthDay)],
        backendId: 'taracore',
        cache: cache,
      );
      expect(calls, 1);

      await tester.tap(find.widgetWithIcon(IconButton, Icons.chevron_left));
      await tester.pumpAndSettle();
      expect(calls, 2, reason: 'the previous month is its own analysis');

      // Back to where we started: already answered, so nothing is asked.
      await tester.tap(find.widgetWithIcon(IconButton, Icons.chevron_right));
      await tester.pumpAndSettle();
      expect(calls, 2, reason: 'stepping back to a month already analysed');
    });

    testWidgets('asking again on purpose does consult the engine',
        (tester) async {
      await pump(tester, overspentMonth(onDay), backendId: 'taracore');
      expect(calls, 1);

      await tester.tap(find.text('Analyse again'));
      await tester.pumpAndSettle();
      expect(calls, 2);
    });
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

  group('money that only passed through', () {
    // The same shape as the ledger this was built for: funds arrive, go
    // straight back out, and a single fee is charged on the pair of them.
    final handled = [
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
      CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
    ];

    List<TransactionModel> ledger() => [
          _tx(
              amount: 100000,
              at: onDay(10),
              type: 'Income',
              title: 'Funds in',
              categoryId: 'rot-in'),
          _tx(
              amount: 100000,
              at: onDay(10),
              title: 'Card paid',
              categoryId: 'rot-out'),
          _tx(
              amount: 2000,
              at: onDay(10),
              title: 'Handling fee',
              categoryId: 'rot-fee'),
          _tx(amount: 500, at: onDay(4), categoryId: 'food'),
        ];

    testWidgets('is kept out of the month total', (tester) async {
      await pump(tester, ledger(), cats: handled);
      // ₹2,500, not ₹1,02,500: the fee counts, the rotation does not.
      expect(find.text('₹2,500'), findsWidgets);
      expect(find.textContaining('1,02,500'), findsNothing);
    });

    testWidgets('is reported on its own, with what it cost', (tester) async {
      await pump(tester, ledger(), cats: handled);
      expect(find.text('Money you only handled'), findsOneWidget);
      expect(inCardWith('Money you only handled', find.text('₹1,00,000')),
          findsNWidgets(2));
      expect(inCardWith('Money you only handled', find.text('₹2,000')),
          findsOneWidget);
    });

    testWidgets('says what rate the charge works out at', (tester) async {
      await pump(tester, ledger(), cats: handled);
      expect(find.textContaining('2.00% of what moved'), findsOneWidget);
    });

    testWidgets('measures the charge against the rate that was agreed',
        (tester) async {
      await pump(tester, ledger(), chargeRate: 1, cats: [
        for (final c in handled)
          c.id == 'rot-fee' ? c.copyWith(expectedRate: 1) : c,
      ]);
      // The whole point of storing a rate: being told when it has crept up.
      expect(find.textContaining('above the 1% you expect'), findsOneWidget);
    });

    testWidgets('stays off the screen when nothing is marked', (tester) async {
      await pump(tester, [_tx(amount: 500, at: onDay(4), categoryId: 'food')]);
      expect(find.text('Money you only handled'), findsNothing);
    });

    // The other shape: nothing is billed, the money simply comes back short.
    final netted = [
      CategoryModel(
          id: 'swipe',
          name: 'Swiped at the shop',
          type: 'Expense',
          isPassThrough: true,
          handlingGroup: 'Shop swipes',
          expectedRate: 2.01),
      CategoryModel(
          id: 'back',
          name: 'Sent back',
          type: 'Income',
          isPassThrough: true,
          handlingGroup: 'Shop swipes'),
      CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
    ];

    testWidgets('a fee taken out before the money returns still shows',
        (tester) async {
      await pump(
          tester,
          [
            _tx(amount: 22000, at: onDay(3), title: 'Shop', categoryId: 'swipe'),
            _tx(
                amount: 21558,
                at: onDay(5),
                type: 'Income',
                title: 'Back',
                categoryId: 'back'),
          ],
          cats: netted);
      // 2.01% of ₹22,000. There is no payment anywhere that says ₹442.
      expect(inCardWith('Money you only handled', find.text('₹442')),
          findsOneWidget);
      expect(find.textContaining('taken out before the money came back'),
          findsOneWidget);
    });

    testWidgets('names each arrangement when more than one is running',
        (tester) async {
      await pump(
          tester,
          [
            ...ledger(),
            _tx(amount: 22000, at: onDay(3), title: 'Shop', categoryId: 'swipe'),
            _tx(
                amount: 21558,
                at: onDay(5),
                type: 'Income',
                title: 'Back',
                categoryId: 'back'),
          ],
          cats: [...handled, ...netted.take(2)]);
      expect(find.text('Card rotation'), findsOneWidget);
      expect(find.text('Shop swipes'), findsOneWidget);
    });

    testWidgets('money still out on a running cycle is named, not called cost',
        (tester) async {
      await pump(
          tester,
          [
            _tx(amount: 22000, at: onDay(3), title: 'Shop', categoryId: 'swipe'),
          ],
          cats: netted);
      // ₹442 is the fee; the other ₹21,558 is owed back, not spent.
      expect(inCardWith('Money you only handled', find.text('₹442')),
          findsOneWidget);
      expect(find.textContaining('₹21,558 has not come back yet'),
          findsOneWidget);
    });
  });
}
