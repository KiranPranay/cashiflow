import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/presentation/liabilities/loan_detail_sheet.dart';

/// Looking at a loan, without being one thumb's width from changing it.
///
/// Tapping a loan used to open the editor, every figure already in a live
/// text field. Reading what you owe should not be the same gesture as editing
/// the rate on it.
void main() {
  final asOf = DateTime(2026, 12, 18);

  // The real Axis loan, with its balance pinned to the lender's statement.
  LoanModel axis({String? notes, double emi = 11693}) => LoanModel(
        id: 'axis',
        name: 'Personal loan',
        lender: 'Axis Bank',
        principal: 490000,
        annualInterestRate: 15.14,
        emiAmount: emi,
        tenureMonths: 60,
        startDate: DateTime(2024, 12, 5),
        outstandingOverride: 323358,
        outstandingAsOf: DateTime(2026, 12, 5),
        notes: notes,
      );

  Future<int> pump(WidgetTester tester, LoanModel loan) async {
    var edits = 0;
    await tester.binding.setSurfaceSize(const Size(1200, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LoanDetailSheet(
          loan: loan,
          asOf: asOf,
          onEdit: () => edits++,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return edits;
  }

  testWidgets('shows the loan without a single editable field', (tester) async {
    await pump(tester, axis());

    expect(find.text('Personal loan'), findsOneWidget);
    expect(find.text('Axis Bank'), findsOneWidget);
    expect(find.text(formatMoney(323358, withPaise: false)), findsOneWidget);
    // Nothing on this screen takes typing.
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
  });

  testWidgets('states the terms as they stand', (tester) async {
    await pump(tester, axis());

    expect(find.text('15.14% a year'), findsOneWidget);
    expect(find.text('2 yr 11 mo left'), findsOneWidget);
    expect(find.text('Next due'), findsOneWidget);
    // Twice on purpose: once as the summary fact, once as the first row of
    // the schedule below, which also says what that instalment costs.
    expect(find.text('5 Jan 2027'), findsNWidgets(2));
    expect(find.text('5 Nov 2029'), findsOneWidget); // last instalment
    expect(find.text('34% paid off · ₹1,66,642 of ₹4,90,000'), findsOneWidget);
    // The pinned balance is worth saying: it is why the figure is exact.
    expect(find.text('Balance pinned to'), findsOneWidget);
  });

  testWidgets('shows what the next instalments actually cost', (tester) async {
    await pump(tester, axis());

    expect(find.text('What comes next'), findsOneWidget);
    // First instalment after today, straight off the lender's schedule.
    expect(find.text('₹4,080 interest'), findsOneWidget);
    expect(find.textContaining('₹11,693'), findsWidgets);
  });

  testWidgets('editing takes a second, deliberate press', (tester) async {
    var edits = 0;
    await tester.binding.setSurfaceSize(const Size(1200, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LoanDetailSheet(
          loan: axis(),
          asOf: asOf,
          onEdit: () => edits++,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(edits, 0, reason: 'opening a loan must not open the editor');
    await tester.tap(find.text('Edit this loan'));
    await tester.pumpAndSettle();
    expect(edits, 1);
  });

  testWidgets('notes are shown, so the record is readable', (tester) async {
    await pump(tester, axis(notes: 'Agreement PPR000812022583.'));
    expect(find.text('Agreement PPR000812022583.'), findsOneWidget);
  });

  testWidgets('says plainly when the terms never clear the debt',
      (tester) async {
    // An instalment smaller than one month's interest on the balance.
    await pump(tester, axis(emi: 100));
    expect(
        find.textContaining('never clear the debt'), findsOneWidget);
  });

  // An interest-only arrangement: a standing charge that runs until the
  // principal is repaid in its own time, with no instalment count and no end
  // date. 2% a month on 28,500 is 570, and 500 is what is actually charged.
  LoanModel nithin() => LoanModel(
        id: 'nithin',
        name: 'Borrowed from Nithin',
        lender: 'Nithin',
        principal: 28500,
        annualInterestRate: 24,
        emiAmount: 500,
        tenureMonths: 0,
        startDate: DateTime(2027, 1, 23),
      );

  testWidgets('a loan with no term does not claim to be over', (tester) async {
    await pump(tester, nithin());

    expect(find.text('No fixed term'), findsOneWidget);
    expect(find.text('0 months'), findsNothing,
        reason: 'no term is not a term of nothing');
    expect(find.textContaining('never clear the debt'), findsOneWidget);
  });

  testWidgets('interest still to pay is not invented for a loan that never '
      'ends', (tester) async {
    // The instalment a hair above the interest: the schedule runs to its hard
    // stop rather than to a payoff, and whatever interest it piles up on the
    // way is an artefact of that stop.
    await pump(
      tester,
      LoanModel(
        id: 'sliver',
        name: 'Barely covering the interest',
        lender: 'Nithin',
        principal: 28500,
        annualInterestRate: 21.0526,
        emiAmount: 500,
        tenureMonths: 0,
        startDate: DateTime(2027, 1, 23),
      ),
    );

    expect(find.text('Interest still to pay'), findsNothing);
    expect(find.textContaining('never clear the debt'), findsOneWidget);
  });
}
