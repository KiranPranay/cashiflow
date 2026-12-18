import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/billing_cycle.dart';

void main() {
  group('a day of the month', () {
    test('1 to 31 is a day; anything else is not recorded', () {
      expect(validStatementDay(1), 1);
      expect(validStatementDay(20), 20);
      expect(validStatementDay(31), 31);
      expect(validStatementDay(0), isNull);
      expect(validStatementDay(32), isNull);
      expect(validStatementDay(-5), isNull);
      expect(validStatementDay(null), isNull);
    });
  });

  group('when the bill is next cut', () {
    test('later this month', () {
      // The real pair: today is 18 December, the Privilege card bills on the
      // 20th and the Flipkart card on the 10th.
      expect(nextStatementOn(20, DateTime(2026, 12, 18)), DateTime(2026, 12, 20));
    });

    test('a day already past this month rolls to the next', () {
      expect(nextStatementOn(10, DateTime(2026, 12, 18)), DateTime(2027, 1, 10));
    });

    test('the day itself still counts as due', () {
      // A statement cut today is today's news. Rolling it forward a month
      // would hide the bill on the one day it matters most.
      expect(nextStatementOn(20, DateTime(2026, 12, 20)), DateTime(2026, 12, 20));
    });

    test('December rolls into the next year', () {
      expect(nextStatementOn(5, DateTime(2026, 12, 18)), DateTime(2027, 1, 5));
    });

    test('a 31st bills on the last day of a short month', () {
      // The bank does not skip February, and it does not bill on 3 March.
      expect(nextStatementOn(31, DateTime(2027, 2, 1)), DateTime(2027, 2, 28));
      expect(nextStatementOn(31, DateTime(2028, 2, 1)), DateTime(2028, 2, 29));
      expect(nextStatementOn(31, DateTime(2027, 4, 1)), DateTime(2027, 4, 30));
    });

    test('a 31st pulled back to the last day still counts as due that day', () {
      expect(nextStatementOn(31, DateTime(2027, 2, 28)), DateTime(2027, 2, 28));
    });

    test('the day after a short month ends moves to the next month', () {
      expect(nextStatementOn(31, DateTime(2027, 3, 1)), DateTime(2027, 3, 31));
    });

    test('no day recorded is no date', () {
      expect(nextStatementOn(null, DateTime(2026, 12, 18)), isNull);
      expect(nextStatementOn(0, DateTime(2026, 12, 18)), isNull);
    });

    test('the time of day on the reference day is ignored', () {
      expect(
        nextStatementOn(20, DateTime(2026, 12, 20, 23, 59)),
        DateTime(2026, 12, 20),
      );
    });
  });

  group('how long until the bill', () {
    test('counts whole days', () {
      expect(daysToStatement(20, DateTime(2026, 12, 18)), 2);
      expect(daysToStatement(19, DateTime(2026, 12, 18)), 1);
    });

    test('is zero on the day itself', () {
      expect(daysToStatement(20, DateTime(2026, 12, 20)), 0);
      expect(daysToStatement(20, DateTime(2026, 12, 20, 18, 30)), 0);
    });

    test('is never negative', () {
      for (var day = 1; day <= 31; day++) {
        for (var d = 1; d <= 31; d++) {
          expect(daysToStatement(day, DateTime(2027, 1, d)),
              greaterThanOrEqualTo(0),
              reason: 'bill on $day, asked on 2027-01-$d');
        }
      }
    });

    test('no day recorded is not the same as none left', () {
      // Null and zero have to read differently: one means the cycle was never
      // recorded, the other means the bill is cut today.
      expect(daysToStatement(null, DateTime(2026, 12, 18)), isNull);
    });
  });
}
