import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/repositories/loan_repository.dart';
import 'package:cashi_flow/presentation/liabilities/liabilities_screen.dart';

class _FakeLoans implements LoanRepository {
  _FakeLoans(this._rows);

  List<LoanModel> _rows;
  final _out = StreamController<List<LoanModel>>.broadcast();
  final List<LoanModel> saved = [];
  final List<String> removed = [];

  @override
  Stream<List<LoanModel>> watchLoans() =>
      Stream.value(_rows).asyncExpand((first) async* {
        yield first;
        yield* _out.stream;
      });

  @override
  Future<List<LoanModel>> getAllLoans() async => _rows;

  @override
  Future<void> addLoan(LoanModel loan) async {
    saved.add(loan);
    _rows = [..._rows, loan];
    _out.add(_rows);
  }

  @override
  Future<void> updateLoan(LoanModel loan) async {
    saved.add(loan);
    _rows = [
      for (final r in _rows)
        if (r.id == loan.id) loan else r
    ];
    _out.add(_rows);
  }

  @override
  Future<void> deleteLoan(String id) async {
    removed.add(id);
    _rows = [
      for (final r in _rows)
        if (r.id != id) r
    ];
    _out.add(_rows);
  }
}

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

  LoanModel loan({
    String id = 'car',
    String name = 'Car loan',
    bool closed = false,
  }) =>
      LoanModel(
        id: id,
        name: name,
        lender: 'Kotak',
        principal: 500000,
        annualInterestRate: 11,
        emiAmount: 10871,
        tenureMonths: 60,
        // Far enough back that some of it is paid, far enough forward that it
        // is still running whenever this test is run.
        startDate: DateTime(DateTime.now().year - 1, 1, 5),
        closed: closed,
      );

  Future<_FakeLoans> pump(
    WidgetTester tester, {
    List<AccountModel> accounts = const [],
    List<LoanModel> loans = const [],
  }) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repo = _FakeLoans(loans);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        accountsStreamProvider.overrideWith((ref) => Stream.value(accounts)),
        transactionsStreamProvider
            .overrideWith((ref) => Stream.value(const <TransactionModel>[])),
        loanRepositoryProvider.overrideWithValue(repo),
      ],
      child: const MaterialApp(home: LiabilitiesScreen()),
    ));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('with nothing owed it says so instead of drawing a zero',
      (tester) async {
    await pump(tester);
    expect(find.text('Nothing owed'), findsOneWidget);
  });

  testWidgets('a card and a loan appear on the same list', (tester) async {
    await pump(tester, accounts: [card('Axis Card')], loans: [loan()]);
    expect(find.text('Axis Card'), findsOneWidget);
    expect(find.text('Car loan'), findsOneWidget);
    expect(find.text('Credit card'), findsOneWidget);
    expect(find.text('Kotak'), findsOneWidget);
  });

  testWidgets('a loan shows the four things that define it', (tester) async {
    await pump(tester, loans: [loan()]);
    expect(find.text('Rate'), findsOneWidget);
    expect(find.text('11% a year'), findsOneWidget);
    expect(find.text('Instalment'), findsOneWidget);
    expect(find.text('₹10,871'), findsOneWidget);
    expect(find.text('Left to run'), findsOneWidget);
    expect(find.text('Next due'), findsOneWidget);
  });

  testWidgets('a card shows the limit and how much of it is gone',
      (tester) async {
    await pump(tester, accounts: [card('Axis Card')]);
    // Twice over: once as the total at the top, once on the card itself,
    // which is right when the card is the only thing owed.
    expect(find.text('₹40,000'), findsNWidgets(2),
        reason: 'what is owed, not the limit');
    expect(find.text('₹1,00,000'), findsOneWidget, reason: 'the limit');
    expect(find.text('40% of the limit used'), findsOneWidget);
    expect(find.text('Limit'), findsOneWidget);
  });

  testWidgets('the total covers both, and names the monthly commitment',
      (tester) async {
    await pump(tester, accounts: [card('Axis Card')], loans: [loan()]);
    expect(find.text('Owed in total'), findsOneWidget);
    expect(find.textContaining('a month in instalments'), findsOneWidget);
  });

  testWidgets('a settled loan is kept on record, off the total',
      (tester) async {
    await pump(tester, loans: [loan(closed: true)]);
    expect(find.text('Settled'), findsOneWidget);
    expect(find.text('Nothing owed'), findsOneWidget,
        reason: 'it is on the page, but not owed');
  });

  testWidgets('tapping a loan shows it, and does not open the editor',
      (tester) async {
    // On a phone, reading what you owe and editing the rate on it were the
    // same gesture. They are not any more.
    await pump(tester, loans: [loan()]);
    await tester.tap(find.text('Car loan'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Owed now'), findsOneWidget);
    expect(find.text('Edit this loan'), findsOneWidget);
    // The editor's own fields are nowhere near this.
    expect(find.text('Amount borrowed'), findsNothing);
    expect(find.text('Rate % a year'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('the editor is one deliberate press further on', (tester) async {
    await pump(tester, loans: [loan()]);
    await tester.tap(find.text('Car loan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit this loan'));
    await tester.pumpAndSettle();

    expect(find.text('Amount borrowed'), findsOneWidget);
    expect(find.text('Rate % a year'), findsOneWidget);
  });

  testWidgets('a settled loan opens the same way, not into the editor',
      (tester) async {
    await pump(tester, loans: [loan(closed: true)]);
    await tester.tap(find.text('Car loan'));
    await tester.pumpAndSettle();
    expect(find.text('Edit this loan'), findsOneWidget);
    expect(find.text('Amount borrowed'), findsNothing);
  });

  testWidgets('a new loan can be entered and is saved', (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.text('Add a loan'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'What is it?'), 'Bike');
    await tester.enterText(
        find.widgetWithText(TextField, 'Amount borrowed'), '120000');
    await tester.enterText(
        find.widgetWithText(TextField, 'Rate % a year'), '9.5');
    await tester.enterText(find.widgetWithText(TextField, 'Months'), '36');
    await tester.pumpAndSettle();

    // The form works out the instalment, so it need not be typed.
    expect(find.textContaining('Leave blank and these terms come to'),
        findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(repo.saved.single.name, 'Bike');
    expect(repo.saved.single.principal, 120000);
    expect(repo.saved.single.annualInterestRate, 9.5);
    expect(repo.saved.single.tenureMonths, 36);
  });

  testWidgets('a loan with nothing filled in cannot be saved', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Add a loan'));
    await tester.pumpAndSettle();

    final save = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Save'));
    expect(save.onPressed, isNull);
  });
}
