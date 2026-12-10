import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';

/// Opening a capture to finish it off is the one path that must never fail: it
/// is where everything the app could not work out gets answered.
void main() {
  final accounts = [
    AccountModel(id: 'kotak', name: 'Kotak Bank', type: 'Bank', balance: 0),
    AccountModel(id: 'axis', name: 'Axis Card', type: 'Credit Card', balance: 0),
  ];
  final categories = [
    CategoryModel(id: 'food', name: 'Food & Dining', type: 'Expense'),
  ];

  TransactionModel review({
    String? raw = 'AD-KOTAKB-S : Sent Rs.2377.00 from Kotak Bank A/c X9198 '
        'to BURADA PAVAN KUMAR on 10-12-26. UPI Ref 287474224909. Not done '
        'by you? Tap https://kotak.bank.in/KBANKT/Fraud',
    String accountId = 'unknown_bank',
    String? categoryId = 'unknown_category',
    String? note,
  }) =>
      TransactionModel(
        id: 'tx',
        amount: 2377,
        timestamp: DateTime(2026, 12, 10, 20, 18),
        title: 'BURADA PAVAN KUMAR',
        type: 'Expense',
        accountId: accountId,
        categoryId: categoryId,
        status: 'needs_review',
        rawNotificationText: raw,
        screeningNote: note,
      );

  Future<void> open(WidgetTester tester, TransactionModel tx) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        accountsStreamProvider.overrideWith((ref) => Stream.value(accounts)),
        categoriesStreamProvider.overrideWith((ref) => Stream.value(categories)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => TransactionEditorDialog(tx: tx),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a capture opens with its notification at the top',
      (tester) async {
    await open(tester, review());
    expect(find.text('Review Payment'), findsOneWidget);
    expect(find.text('What the notification said'), findsOneWidget);
    expect(find.textContaining('BURADA PAVAN KUMAR'), findsWidgets);
  });

  testWidgets('it names what is missing, and offers "Not a payment"',
      (tester) async {
    await open(tester, review());
    expect(find.textContaining('did not name an account'), findsOneWidget);
    expect(find.text('Not a payment'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
  });

  testWidgets('what the model read it as is shown when there is one',
      (tester) async {
    await open(tester,
        review(note: 'Tara Core read this as a completed payment.'));
    expect(find.text('Tara Core read this as a completed payment.'),
        findsOneWidget);
  });

  testWidgets('a hand-entered row opens without a notification block',
      (tester) async {
    await open(tester, review(raw: null));
    expect(find.text('What the notification said'), findsNothing);
    expect(find.text('Review Payment'), findsOneWidget);
  });

  testWidgets('an ordinary edit still offers Delete, not "Not a payment"',
      (tester) async {
    await open(
        tester,
        review().copyWith(
            status: 'success', accountId: 'kotak', categoryId: 'food'));
    expect(find.text('Edit Transaction'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Not a payment'), findsNothing);
  });
}
