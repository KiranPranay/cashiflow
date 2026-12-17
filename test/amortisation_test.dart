import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/amortisation.dart';

/// A loan's future is arithmetic, so it is worth being sure of the arithmetic.
/// The figures below are the ones a lender's own sheet would show.
void main() {
  group('the instalment', () {
    test('matches what a bank quotes', () {
      // ₹10,00,000 over 20 years at 8.5% is the textbook home loan. Banks
      // quote ₹8,678 for it.
      final emi = emiFor(principal: 1000000, annualRate: 8.5, months: 240);
      expect(emi, closeTo(8678, 1));
    });

    test('a short, dearer loan costs more a month', () {
      // ₹5,00,000 over 5 years at 11%.
      expect(emiFor(principal: 500000, annualRate: 11, months: 60),
          closeTo(10871, 1));
    });

    test('an interest-free loan is just the principal split up', () {
      expect(emiFor(principal: 60000, annualRate: 0, months: 12), 5000);
    });

    test('nothing borrowed costs nothing', () {
      expect(emiFor(principal: 0, annualRate: 9, months: 12), 0);
      expect(emiFor(principal: 50000, annualRate: 9, months: 0), 0);
    });

    test('the monthly rate is a twelfth of the quoted one', () {
      // Not the twelfth root: lenders here charge a plain twelfth on the
      // balance outstanding, and compounding it would overstate every figure.
      expect(monthlyRateOf(12), closeTo(0.01, 1e-12));
    });
  });

  group('the schedule', () {
    final terms = LoanTerms(
      principal: 100000,
      annualRate: 12,
      months: 12,
      start: DateTime(2026, 1, 5),
    );

    test('runs for the full term and clears the debt', () {
      final schedule = scheduleFor(terms);
      expect(schedule.length, 12);
      expect(schedule.last.balanceAfter, closeTo(0, 0.01));
    });

    test('the first instalment is mostly interest, the last mostly not', () {
      final schedule = scheduleFor(terms);
      expect(schedule.first.interest, closeTo(1000, 0.5),
          reason: '1% of ₹1,00,000 in the first month');
      expect(schedule.last.interest, lessThan(schedule.first.interest / 10));
      expect(schedule.first.principal + schedule.first.interest,
          closeTo(schedule.first.payment, 0.01));
    });

    test('every instalment reduces what is owed', () {
      var previous = double.infinity;
      for (final i in scheduleFor(terms)) {
        expect(i.balanceAfter, lessThan(previous));
        previous = i.balanceAfter;
      }
    });

    test('the last payment is what is left, not a full instalment', () {
      final schedule = scheduleFor(terms);
      expect(schedule.last.payment, lessThanOrEqualTo(terms.instalment + 0.01));
    });

    test('dates step a month at a time from the first due date', () {
      final schedule = scheduleFor(terms);
      expect(schedule[0].due, DateTime(2026, 1, 5));
      expect(schedule[1].due, DateTime(2026, 2, 5));
      expect(schedule[11].due, DateTime(2026, 12, 5));
    });

    test('a month end does not roll into the next month', () {
      // 31 January plus a month is the end of February, not the 3rd of March.
      expect(addMonths(DateTime(2026, 1, 31), 1), DateTime(2026, 2, 28));
      expect(addMonths(DateTime(2026, 1, 31), 13), DateTime(2027, 2, 28));
      expect(addMonths(DateTime(2026, 12, 15), 1), DateTime(2027, 1, 15));
    });

    test('the final instalment absorbs what rounding left behind', () {
      // A lender quoting ₹10,871 on a loan that needs ₹10,871.21 does not
      // leave ₹17 outstanding for ever; they take it with the last payment.
      final rounded = LoanTerms(
        principal: 500000,
        annualRate: 11,
        months: 60,
        start: DateTime(2026, 1, 5),
        emi: 10871,
      );
      final schedule = scheduleFor(rounded);
      expect(schedule.length, 60);
      expect(schedule.last.balanceAfter, 0);
      expect(schedule.last.payment, greaterThan(10871),
          reason: 'the tail is paid, not forgiven');
      expect(standingAt(rounded, DateTime(2031, 6, 1)).settles, isTrue);
    });

    test('terms that never clear are stopped, not looped over', () {
      // ₹1,00,000 at 24% costs ₹2,000 a month in interest alone.
      final silly = LoanTerms(
        principal: 100000,
        annualRate: 24,
        months: 240,
        start: DateTime(2026, 1, 5),
        emi: 1500,
      );
      final schedule = scheduleFor(silly);
      expect(schedule.length, lessThan(kMaxInstalments));
      expect(standingAt(silly, DateTime(2026, 6, 1)).settles, isFalse);
    });

    test("the lender's own instalment wins over the formula", () {
      final rounded = LoanTerms(
        principal: 100000,
        annualRate: 12,
        months: 12,
        start: DateTime(2026, 1, 5),
        emi: 8900,
      );
      expect(rounded.instalment, 8900);
      expect(scheduleFor(rounded).first.payment, 8900);
    });
  });

  group('where a loan stands', () {
    final terms = LoanTerms(
      principal: 100000,
      annualRate: 12,
      months: 12,
      start: DateTime(2026, 1, 5),
    );

    test('before the first instalment, the whole sum is owed', () {
      final now = standingAt(terms, DateTime(2026, 1, 1));
      expect(now.outstanding, 100000);
      expect(now.paidInstalments, 0);
      expect(now.remainingInstalments, 12);
      expect(now.nextDue, DateTime(2026, 1, 5));
    });

    test('halfway through, about half is gone', () {
      final now = standingAt(terms, DateTime(2026, 6, 20));
      expect(now.paidInstalments, 6);
      expect(now.remainingInstalments, 6);
      expect(now.outstanding, closeTo(51000, 1500));
      expect(now.nextDue, DateTime(2026, 7, 5));
    });

    test('at the end nothing is owed and nothing is due', () {
      final now = standingAt(terms, DateTime(2027, 3, 1));
      expect(now.isSettled, isTrue);
      expect(now.remainingInstalments, 0);
      expect(now.nextDue, isNull);
    });

    test('the remaining tenure reads the way a person would say it', () {
      final long = LoanTerms(
        principal: 1000000,
        annualRate: 8.5,
        months: 240,
        start: DateTime(2020, 1, 5),
      );
      expect(standingAt(long, DateTime(2026, 9, 10)).remainingTenureLabel,
          '13 yr 3 mo left');
      expect(standingAt(terms, DateTime(2026, 9, 10)).remainingTenureLabel,
          '3 months left');
      expect(standingAt(terms, DateTime(2027, 3, 1)).remainingTenureLabel,
          'Settled');
    });

    test('what is left to pay in interest is only what is left', () {
      final whole = totalInterestOf(terms);
      final halfway = standingAt(terms, DateTime(2026, 6, 20));
      expect(halfway.interestRemaining, lessThan(whole));
      expect(whole, closeTo(6619, 20), reason: '12% on a falling balance');
    });
  });

  group('a loan that was already running', () {
    // The honest case: the user has had this loan for three years and copies
    // one figure off a statement rather than re-deriving a start date that
    // makes the arithmetic come out.
    final partWay = LoanTerms(
      principal: 1000000,
      annualRate: 8.5,
      months: 240,
      start: DateTime(2020, 1, 5),
      emi: 8678,
      outstandingOverride: 880000,
      outstandingAsOf: DateTime(2026, 11, 5),
    );

    test('the schedule picks up from the stated balance', () {
      final schedule = scheduleFor(partWay);
      expect(schedule.first.due, DateTime(2026, 12, 5),
          reason: 'the next instalment after the statement');
      expect(schedule.first.interest, closeTo(880000 * 0.085 / 12, 0.5));
    });

    test('what is owed today is the stated figure, less what has since gone',
        () {
      final before = standingAt(partWay, DateTime(2026, 11, 20));
      expect(before.outstanding, 880000);
      expect(before.paidInstalments, 0);

      final after = standingAt(partWay, DateTime(2026, 12, 20));
      expect(after.paidInstalments, 1);
      expect(after.outstanding, lessThan(880000));
    });

    test('it still finishes, and says when', () {
      final now = standingAt(partWay, DateTime(2026, 12, 20));
      expect(now.settles, isTrue);
      expect(now.lastDue, isNotNull);
      expect(now.remainingInstalments, greaterThan(100));
    });
  });
}
