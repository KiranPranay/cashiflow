import 'dart:typed_data';

import 'package:card_ledger/card_ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';

import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/card_ledger_provider.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/last_scan_provider.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/presentation/core/router.dart';
import 'package:cashi_flow/presentation/core/theme.dart';
import 'package:cashi_flow/presentation/dashboard/dashboard_screen.dart';

/// Card Ledger inside this app: that it can be reached, that what the
/// dashboard says about it is true, and that erasing everything means it too.
///
/// Run through the app's real router, with the boxes held in memory.
void main() {
  late CardLedgerController cards;

  setUp(() async {
    cards = CardLedgerController(
      storage: MemoryLedgerStorage()..userCanBrowse = false,
      clock: () => DateTime(2026, 12, 18, 10, 30),
    );
    await cards.load();

    final empty = Uint8List(0);
    await Hive.openBox<TransactionModel>('transactions_v2', bytes: empty);
    await Hive.openBox<AccountModel>('accounts', bytes: empty);
    await Hive.openBox<CategoryModel>('categories', bytes: empty);
    final settings =
        await Hive.openBox<UserSettingsModel>('user_settings', bytes: empty);
    await settings.put('settings', UserSettingsModel(onboardingCompleted: true));
    final loans = await Hive.openBox<LoanModel>('loans', bytes: empty);
    await loans.put(
      'car',
      LoanModel(
        id: 'car',
        name: 'Car loan',
        lender: 'Kotak',
        principal: 400000,
        annualInterestRate: 9.25,
        startDate: DateTime(2026, 1, 5),
      ),
    );
  });

  tearDown(Hive.close);

  Future<GoRouter> pump(WidgetTester tester, {String at = '/'}) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(overrides: [
      cardLedgerProvider.overrideWith((ref) => cards),
      accountsStreamProvider
          .overrideWith((ref) => Stream.value(const <AccountModel>[])),
      transactionsStreamProvider
          .overrideWith((ref) => Stream.value(const <TransactionModel>[])),
      loansStreamProvider
          .overrideWith((ref) => Stream.value(const <LoanModel>[])),
      categoriesStreamProvider
          .overrideWith((ref) => Stream.value(const <CategoryModel>[])),
      userSettingsStreamProvider
          .overrideWith((ref) => Stream.value(UserSettingsModel())),
      clockTickProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
    ]);
    addTearDown(container.dispose);
    final router = container.read(routerProvider);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: AppTheme.buildAdaptiveTheme(null, null, Brightness.light),
        routerConfig: router,
      ),
    ));
    await tester.pump(const Duration(seconds: 2));
    if (at != '/') router.push(at);
    await tester.pumpAndSettle();
    return router;
  }

  testWidgets('with no cards yet the dashboard still shows the way in',
      (tester) async {
    await pump(tester);
    expect(find.text('Card bills'), findsOneWidget);

    await tester.tap(find.text('Follow your card bills'));
    await tester.pumpAndSettle();
    expect(find.byType(CardLedgerHome), findsOneWidget);
    expect(find.text('Nothing here yet'), findsOneWidget);

    await tester.tap(find.byType(BackButton).hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.byType(CardLedgerHome), findsNothing);
    expect(find.byType(DashboardScreen), findsOneWidget);
  });

  testWidgets('it states what the statements ask for, and keeps up with it',
      (tester) async {
    cards.loadSample();
    final due = cards.view.paymentPicture();
    expect(due.payable, hasLength(1), reason: 'what the sample ledger owes');
    await pump(tester);
    expect(find.text('₹2,032'), findsOneWidget);
    expect(find.text('Due on 1 card statement'), findsOneWidget);
    expect(find.textContaining('due in '), findsOneWidget);

    cards.setDuePaid(due.payable.single.id, true);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('All paid'), findsOneWidget);
  });

  testWidgets('settings says the other backups leave card bills out, and opens theirs',
      (tester) async {
    await pump(tester, at: '/settings');
    await tester.tap(find.text('Card bills backup'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Data & Backup'), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Data & Backup'));
    await tester.pumpAndSettle();
    expect(find.text('Back up now'), findsOneWidget);
  });

  testWidgets('erasing everything erases cards and loans too, and undo brings them back',
      (tester) async {
    cards.loadSample();
    final before = cards.state.cards.length;
    expect(before, greaterThan(0));
    await pump(tester, at: '/settings');
    await tester.tap(find.text('Erase everything'));
    await tester.pumpAndSettle();
    expect(find.textContaining('your card bills'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Erase everything'));
    await tester.pump(const Duration(seconds: 1));
    expect(cards.state.cards, isEmpty);
    expect(cards.state.txns, isEmpty);
    expect(Hive.box<LoanModel>('loans').values, isEmpty);

    await tester.pump(const Duration(milliseconds: 500)); // the bar slides in
    await tester.tap(find.text('Undo').hitTestable());
    await tester.pump(const Duration(seconds: 2));
    expect(cards.state.cards, hasLength(before));
    expect(Hive.box<LoanModel>('loans').get('car')?.principal, 400000);
  });

  testWidgets('nothing is erased while card statements are being read',
      (tester) async {
    cards.loadSample();
    await pump(tester, at: '/settings');
    cards.syncing = true;
    await tester.tap(find.text('Erase everything'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('are being read'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(cards.state.cards, isNotEmpty);
    cards.syncing = false;
  });
}
