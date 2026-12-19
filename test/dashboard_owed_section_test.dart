import 'dart:async';

import 'package:card_ledger/card_ledger.dart'
    show CardLedgerController, MemoryLedgerStorage;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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
import 'package:cashi_flow/presentation/dashboard/dashboard_screen.dart';

/// The dashboard is the only place a person reliably looks, so what is owed —
/// and the way into the loans behind it — has to be visible there. These tests
/// exist because it once was not: the only door was a 13px line inside the
/// header gradient, and it was missed entirely.
void main() {
  AccountModel card(String name, {double limit = 100000, double left = 60000}) =>
      AccountModel(
        id: name,
        name: name,
        type: 'Credit',
        balance: 0,
        creditLimit: limit,
        openingBalance: left,
      );

  // Started three months ago on a twelve-month term, so it is always part
  // paid and always still running, whenever the suite happens to be run.
  LoanModel loan() {
    final now = DateTime.now();
    return LoanModel(
      id: 'personal',
      name: 'Personal loan',
      lender: 'Kotak',
      principal: 40000,
      annualInterestRate: 22.98,
      emiAmount: 3758,
      tenureMonths: 12,
      startDate: DateTime(now.year, now.month - 3, 5),
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    List<AccountModel> accounts = const [],
    List<LoanModel> loans = const [],
  }) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        accountsStreamProvider.overrideWith((ref) => Stream.value(accounts)),
        transactionsStreamProvider
            .overrideWith((ref) => Stream.value(const <TransactionModel>[])),
        loansStreamProvider.overrideWith((ref) => Stream.value(loans)),
        // The month's figures ask the categories which money only passed
        // through, so the dashboard reads this box now.
        categoriesStreamProvider
            .overrideWith((ref) => Stream.value(const <CategoryModel>[])),
        userSettingsStreamProvider
            .overrideWith((ref) => Stream.value(UserSettingsModel())),
        // Card Ledger reads a file of its own, which a test has none of.
        cardLedgerProvider.overrideWith(
            (ref) => CardLedgerController(storage: MemoryLedgerStorage())..load()),
        // The label ticks every 30s on its own; a test that leaves that
        // running fails on a pending timer.
        clockTickProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
      ],
      child: MaterialApp(
        // The accounts strip above this section draws a card of fixed height.
        // The test font is taller per line than a phone's, so at full scale
        // that card overflows and the overflow, not the assertion, is what the
        // test would report. Shrinking the text is enough to render the page
        // the way a phone does.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(0.7)),
          child: child!,
        ),
        home: const DashboardScreen(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('the dashboard names what is owed as its own section',
      (tester) async {
    await pump(tester, accounts: [card('Axis Card')], loans: [loan()]);
    expect(find.text('What I owe'), findsOneWidget);
  });

  testWidgets('it counts the cards and the loans behind the figure',
      (tester) async {
    await pump(tester, accounts: [card('Axis Card')], loans: [loan()]);
    expect(find.text('Across 1 card and 1 loan'), findsOneWidget);
  });

  testWidgets('with a loan on file it states the monthly commitment',
      (tester) async {
    await pump(tester, accounts: [card('Axis Card')], loans: [loan()]);
    expect(
      find.textContaining('₹3,758 a month'),
      findsOneWidget,
      reason: 'an EMI leaves the account whatever else happens, so it is the '
          'one figure worth putting on the dashboard',
    );
  });

  testWidgets('with no loans it says what the screen is for', (tester) async {
    await pump(tester, accounts: [card('Axis Card')]);
    expect(find.text('Add a loan to follow its rate, tenure and EMI here'),
        findsOneWidget);
    expect(find.text('Across 1 card'), findsOneWidget);
  });

  testWidgets('with no accounts and no loans the section stays away',
      (tester) async {
    await pump(tester);
    expect(find.text('What I owe'), findsNothing);
  });
}
