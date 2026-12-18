import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// A card and a loan are the same thing from the user's side: somebody else's
/// money with a cost attached. These are the rules for putting them in one
/// list without either one lying about the total.
void main() {
  final asOf = DateTime(2026, 12, 17);

  AccountModel card(String id,
          {double limit = 100000,
          double available = 60000,
          int? billsOn}) =>
      AccountModel(
        id: id,
        name: id,
        type: 'Credit',
        balance: 0,
        creditLimit: limit,
        openingBalance: available,
        statementDay: billsOn,
      );

  AccountModel bank(String id, {double opening = 50000}) => AccountModel(
        id: id,
        name: id,
        type: 'Bank',
        balance: 0,
        openingBalance: opening,
      );

  LoanModel loan({
    String id = 'car',
    String name = 'Car loan',
    String lender = 'Kotak',
    double principal = 500000,
    double rate = 11,
    double emi = 10871,
    int months = 60,
    DateTime? start,
    bool closed = false,
  }) =>
      LoanModel(
        id: id,
        name: name,
        lender: lender,
        principal: principal,
        annualInterestRate: rate,
        emiAmount: emi,
        tenureMonths: months,
        startDate: start ?? DateTime(2026, 1, 5),
        closed: closed,
      );

  group('a card as a debt', () {
    test('what is owed is the limit less what is left', () {
      final lines = cardLiabilities([card('axis')], const <TransactionModel>[]);
      expect(lines.single.outstanding, 40000);
      expect(lines.single.utilisation, closeTo(0.4, 0.001));
      expect(lines.single.kind, LiabilityKind.creditCard);
    });

    test('a card with no limit is left out, not counted as nothing', () {
      // Without a limit the debt is genuinely unknown, and a total that
      // treats it as zero claims the card is paid off.
      final lines =
          cardLiabilities([card('x', limit: 0)], const <TransactionModel>[]);
      expect(lines, isEmpty);
    });

    test('a card paid ahead of itself owes nothing, not less than nothing',
        () {
      final lines = cardLiabilities(
          [card('x', limit: 50000, available: 60000)],
          const <TransactionModel>[]);
      expect(lines.single.outstanding, 0);
    });

    test('carries the day its bill is cut, and how far off that is', () {
      final lines = cardLiabilities(
        [card('axis', billsOn: 20)],
        const <TransactionModel>[],
        asOf: asOf,
      );
      expect(lines.single.nextStatement, DateTime(2026, 12, 20));
      expect(lines.single.daysToNextStatement, 3);
    });

    test('a card with no billing day recorded states none', () {
      final lines = cardLiabilities(
        [card('axis')],
        const <TransactionModel>[],
        asOf: asOf,
      );
      expect(lines.single.nextStatement, isNull);
      expect(lines.single.daysToNextStatement, isNull);
    });

    test('without a reference day the billing date is left unsaid', () {
      // A day of the month only becomes a date relative to some given day.
      final lines =
          cardLiabilities([card('axis', billsOn: 20)], const <TransactionModel>[]);
      expect(lines.single.nextStatement, isNull);
    });

    test('a bill date is never read as a payment due date', () {
      // The two are different dates and only one of them is money leaving.
      final lines = cardLiabilities(
        [card('axis', billsOn: 20)],
        const <TransactionModel>[],
        asOf: asOf,
      );
      expect(lines.single.nextDue, isNull);
      expect(nextDueAmong(lines), isNull);
    });

    test('a card states no monthly commitment', () {
      // What goes on a card next month is a choice; quoting a minimum due as
      // a commitment would flatter the figure.
      final lines = cardLiabilities([card('x')], const <TransactionModel>[]);
      expect(lines.single.monthlyPayment, isNull);
      expect(lines.single.annualRate, isNull);
    });
  });

  group('a loan as a debt', () {
    test('carries the rate, the instalment and the tenure left', () {
      final lines = loanLiabilities([loan()], asOf);
      final line = lines.single;
      expect(line.kind, LiabilityKind.loan);
      expect(line.annualRate, 11);
      expect(line.monthlyPayment, 10871);
      expect(line.remainingMonths, 48, reason: '12 of 60 paid by December');
      expect(line.remainingLabel, '4 years left');
      expect(line.nextDue, DateTime(2027, 1, 5));
      expect(line.subtitle, 'Kotak');
    });

    test('what is owed falls as it is paid', () {
      final early = loanLiabilities([loan()], DateTime(2026, 2, 1)).single;
      final later = loanLiabilities([loan()], DateTime(2026, 12, 17)).single;
      expect(later.outstanding, lessThan(early.outstanding));
      expect(later.paidShare, greaterThan(early.paidShare!));
    });

    test('a loan entered part way through counts what is already paid', () {
      // A real repayment schedule: 40,000 at 22.98% over 12 instalments of
      // 3,758, first due 2 Mar 2026, with 7,305 left after the 2 Dec one. The
      // lender's own rounding in the first month puts its balance about 60
      // rupees below the formula's, which is why the balance can be stated
      // outright rather than always derived.
      final midLife = LoanModel(
        id: 'personal',
        name: 'Personal loan',
        lender: 'Kotak',
        principal: 40000,
        annualInterestRate: 22.98,
        emiAmount: 3758,
        tenureMonths: 12,
        startDate: DateTime(2026, 3, 2),
        outstandingOverride: 7305,
        outstandingAsOf: DateTime(2026, 12, 2),
      );
      final line = loanLiabilities([midLife], DateTime(2026, 12, 18)).single;
      expect(line.outstanding, 7305);
      expect(line.remainingMonths, 2, reason: '2 Jan and 2 Feb are left');
      expect(line.nextDue, DateTime(2027, 1, 2));
      // Ten of the twelve instalments are behind it. Measured against the
      // balance it was entered with, this would read as nothing paid off.
      expect(line.paidShare, closeTo(0.817, 0.001));
    });

    test('a settled or closed loan is not a debt', () {
      expect(loanLiabilities([loan(closed: true)], asOf), isEmpty);
      expect(loanLiabilities([loan()], DateTime(2032, 1, 1)), isEmpty);
    });

    test('terms that never clear are listed, and say so', () {
      final silly = loan(rate: 24, emi: 1500, principal: 100000, months: 240);
      final line = loanLiabilities([silly], asOf).single;
      expect(line.settles, isFalse);
      expect(line.remainingLabel, 'These terms never clear');
    });
  });

  group('naming a debt on its own', () {
    test('a loan is named with its lender', () {
      // Two personal loans from two banks are both "Personal loan". On a line
      // that names only one of them, that is no name at all.
      final kotak = loanLiabilities([loan(name: 'Personal loan')], asOf).single;
      expect(kotak.sentenceName, 'Personal loan (Kotak)');
    });

    test('two loans of the same name are told apart', () {
      final both = loanLiabilities([
        loan(id: 'a', name: 'Personal loan', lender: 'Kotak'),
        loan(id: 'b', name: 'Personal loan', lender: 'Axis Bank'),
      ], asOf);
      expect(both.map((l) => l.sentenceName),
          ['Personal loan (Kotak)', 'Personal loan (Axis Bank)']);
    });

    test('a loan with no lender is named plainly', () {
      final line =
          loanLiabilities([loan(name: 'Personal loan', lender: '')], asOf)
              .single;
      expect(line.sentenceName, 'Personal loan');
    });

    test('a loan named after its lender is not said twice', () {
      final line =
          loanLiabilities([loan(name: 'Kotak', lender: 'Kotak')], asOf).single;
      expect(line.sentenceName, 'Kotak');
    });

    test('a card is named plainly, not "(Credit card)"', () {
      final line = cardLiabilities([card('Axis')], const <TransactionModel>[])
          .single;
      expect(line.subtitle, 'Credit card');
      expect(line.sentenceName, 'Axis');
    });
  });

  group('everything owed, together', () {
    final accounts = [card('axis'), card('kotak', limit: 50000, available: 50000), bank('sb')];
    final loans = [loan(), loan(id: 'home', name: 'Flat', principal: 2000000, rate: 8.5, emi: 17356, months: 240)];

    test('the list is ordered by what is owed, not by what kind it is', () {
      final all = liabilitiesFrom(
        accounts: accounts,
        transactions: const [],
        loans: loans,
        asOf: asOf,
      );
      expect(all.first.name, 'Flat');
      final amounts = all.map((l) => l.outstanding).toList();
      final sorted = [...amounts]..sort((a, b) => b.compareTo(a));
      expect(amounts, sorted);
    });

    test('the total is every card and every loan', () {
      final all = liabilitiesFrom(
        accounts: accounts,
        transactions: const [],
        loans: loans,
        asOf: asOf,
      );
      // The second card is untouched, so it contributes nothing.
      expect(all.where((l) => l.outstanding == 0).length, 1);
      expect(totalOutstanding(all), greaterThan(2000000));
    });

    test('the monthly commitment counts instalments, not cards', () {
      final all = liabilitiesFrom(
        accounts: accounts,
        transactions: const [],
        loans: loans,
        asOf: asOf,
      );
      expect(monthlyCommitment(all), 10871 + 17356);
    });

    test('the soonest instalment due is found across the loans', () {
      final all = liabilitiesFrom(
        accounts: accounts,
        transactions: const [],
        loans: [
          loan(id: 'late', start: DateTime(2026, 1, 20)),
          loan(id: 'early', name: 'Early', start: DateTime(2026, 1, 3)),
        ],
        asOf: asOf,
      );
      // The 20th of the month falls due before the 3rd of the next one, so
      // the loan that started later in January is the one due sooner.
      expect(nextDueAmong(all)!.nextDue, DateTime(2026, 12, 20));
    });

    test('with nothing owed there is nothing due', () {
      expect(nextDueAmong(const <Liability>[]), isNull);
      expect(totalOutstanding(const <Liability>[]), 0);
      expect(monthlyCommitment(const <Liability>[]), 0);
    });
  });

  group('what is actually mine', () {
    test('net worth is what is owned less what is owed', () {
      // The app could always show a healthy balance while a car loan quietly
      // ate the whole of it.
      final worth = netWorthOf(
        accounts: [bank('sb', opening: 300000), card('axis')],
        transactions: const [],
        loans: [loan()],
        asOf: asOf,
      );
      // ₹3,00,000 in the bank, ₹40,000 on the card, and most of a car loan.
      expect(worth, lessThan(0));
    });

    test('a card does not count twice, as both an asset and a debt', () {
      final worth = netWorthOf(
        accounts: [bank('sb', opening: 100000), card('axis')],
        transactions: const [],
        loans: const [],
        asOf: asOf,
      );
      expect(worth, 100000 - 40000);
    });
  });
}
