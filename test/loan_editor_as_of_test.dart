import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/presentation/liabilities/loan_editor_dialog.dart';

/// Typing what is owed, without saying when that was true.
///
/// The form used to take the silence literally: the schedule ran from the
/// loan's own start date, so a balance entered off today's statement came back
/// as some other figure entirely, years further on. The day it is typed is the
/// only sensible reading, and it has to show.
void main() {
  Future<void> pumpEditor(WidgetTester tester) async {
    // The form is a ListView and the rows that matter sit below the fold of a
    // default test window, where they are never built.
    await tester.binding.setSurfaceSize(const Size(1200, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountsStreamProvider.overrideWith(
              (ref) => const Stream<List<AccountModel>>.empty()),
        ],
        child: const MaterialApp(home: LoanEditorDialog()),
      ),
    );
    await tester.pump();
  }

  Future<void> fillTerms(WidgetTester tester) async {
    // The real Axis loan: the one whose preview went wrong.
    await tester.enterText(
        find.widgetWithText(TextField, 'What is it?'), 'Personal loan');
    await tester.enterText(
        find.widgetWithText(TextField, 'Amount borrowed'), '490000');
    await tester.enterText(
        find.widgetWithText(TextField, 'Rate % a year'), '15.14');
    await tester.enterText(find.widgetWithText(TextField, 'Months'), '60');
    await tester.enterText(
        find.widgetWithText(TextField, 'Instalment the lender charges'),
        '11693');
    await tester.pump();
  }

  testWidgets('a balance typed in is as of today, and says so', (tester) async {
    await pumpEditor(tester);
    await fillTerms(tester);

    // No balance yet, so nothing to be "as of".
    expect(find.text('That figure is as of'), findsNothing);

    await tester.enterText(
        find.widgetWithText(TextField, 'Owed now (optional)'), '323358');
    await tester.pump();

    final today = DateTime.now();
    expect(find.text('That figure is as of'), findsOneWidget);
    expect(find.text('Pick a date'), findsNothing);
    // Scoped to this row: the first-instalment row above also shows today,
    // which is how the date it carries is reached in the first place.
    final asOfRow = find.ancestor(
      of: find.text('That figure is as of'),
      matching: find.byType(InkWell),
    );
    expect(
      find.descendant(
        of: asOfRow,
        matching:
            find.text(formatDay(DateTime(today.year, today.month, today.day))),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the preview owes what was typed, not a figure derived from it',
      (tester) async {
    await pumpEditor(tester);
    await fillTerms(tester);
    await tester.enterText(
        find.widgetWithText(TextField, 'Owed now (optional)'), '323358');
    await tester.pump();

    // Before the fix this read 1,01,218 — the balance walked forward two
    // years from the loan's start, which is not a number the user ever saw.
    expect(find.text(formatMoney(323358, withPaise: false)), findsOneWidget);
  });

  testWidgets('clearing the balance takes the date away again', (tester) async {
    await pumpEditor(tester);
    await fillTerms(tester);
    await tester.enterText(
        find.widgetWithText(TextField, 'Owed now (optional)'), '323358');
    await tester.pump();
    expect(find.text('That figure is as of'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Owed now (optional)'), '');
    await tester.pump();
    expect(find.text('That figure is as of'), findsNothing);
  });
}
