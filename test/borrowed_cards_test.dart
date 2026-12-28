import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/billing_cycle.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/shared_limits.dart';

/// Cards that belong to somebody else.
///
/// Rotating a friend's cards is borrowing: the debt is the user's and must be
/// counted as theirs, while the limit stays the cardholder's and must not be
/// counted as headroom the user can spend. The four cards this was written
/// for are Nithin's — 32,740 + 28,170 + 34,635 + 34,889 drawn on them, with
/// the 2% rotation charge rolled back onto the same card each month.
void main() {
  AccountModel card(
    String id, {
    double limit = 32740,
    double creditLeft = 0,
    String? heldBy,
    String? group,
  }) =>
      AccountModel(
        id: id,
        name: id,
        type: 'Credit',
        balance: 0,
        creditLimit: limit,
        openingBalance: creditLeft,
        limitGroup: group,
        heldBy: heldBy,
      );

  const none = <TransactionModel>[];
  final mine = card('My card', limit: 147000, creditLeft: 70);
  final nithins = card('Amazon Pay ICICI', heldBy: 'Nithin');

  group('whose card it is', () {
    test("a card with nobody named on it is the user's own", () {
      expect(mine.isOwnCard, isTrue);
      expect(card('blank', heldBy: '   ').isOwnCard, isTrue,
          reason: 'a name of only spaces names nobody');
    });

    test('a card held by somebody else is not', () {
      expect(nithins.isOwnCard, isFalse);
    });
  });

  group('what the debt counts towards', () {
    test('a borrowed card is still owed in full', () {
      expect(owedOn(nithins, none), 32740);
      expect(totalOwed([mine, nithins], none), 146930 + 32740,
          reason: 'borrowing it does not make the debt less real');
    });

    test('a borrowed limit is not headroom the user has', () {
      expect(totalCreditLimit([mine]), 147000);
      expect(totalCreditLimit([mine, nithins]), 147000,
          reason: "Nithin's 32,740 is his to withdraw, not the user's to spend");
    });

    test('the card still reports its own utilisation', () {
      expect(creditUtilisationOf(nithins, none), 1.0,
          reason: 'a fact about the card, true whoever holds it');
    });
  });

  group('pools', () {
    test('two people labelling a pool the same do not share it', () {
      final hers = card('Her Axis', group: 'axis', heldBy: 'Nithin');
      final his = card('My Axis', group: 'axis');
      expect(limitPoolMembers(his, [his, hers]).map((a) => a.id), ['My Axis']);
      expect(limitPoolMembers(hers, [his, hers]).map((a) => a.id), ['Her Axis']);
    });

    test('cards one person holds still pool together', () {
      final a = card('Nithin A', group: 'icici', heldBy: 'Nithin');
      final b = card('Nithin B', group: 'icici', heldBy: 'Nithin');
      expect(limitPoolMembers(a, [a, b]).length, 2);
    });
  });

  group('how it reads as a debt', () {
    final asOf = DateTime(2026, 12, 28);

    test('a borrowed card says whose it is', () {
      final debt = cardLiabilities([nithins], none, asOf: asOf).single;
      expect(debt.subtitle, "Nithin's card");
      expect(debt.lender, 'Nithin');
      expect(debt.outstanding, 32740);
    });

    test("the user's own card names nobody", () {
      final debt = cardLiabilities([mine], none, asOf: asOf).single;
      expect(debt.subtitle, 'Credit card');
      expect(debt.lender, isNull);
    });
  });

  group('what one person is owed', () {
    final asOf = DateTime(2026, 12, 28);
    final loan = LoanModel(
      id: 'nithin-personal',
      name: 'Borrowed from Nithin',
      lender: 'Nithin',
      principal: 28500,
      annualInterestRate: 24,
      emiAmount: 500,
      tenureMonths: 0,
      startDate: DateTime(2027, 1, 23),
    );
    final cards = [
      card('Amazon Pay ICICI', limit: 32740, heldBy: 'Nithin'),
      card('One Card', limit: 28170, heldBy: 'Nithin'),
      card('ICICI Coral Rupay', limit: 34635, heldBy: 'Nithin'),
      card('Axis Airtel Rupay', limit: 34889, heldBy: 'Nithin'),
      mine,
    ];
    final all = liabilitiesFrom(
      accounts: cards,
      loans: [loan],
      transactions: none,
      asOf: asOf,
    );

    test('a loan and four of his cards add up to one figure', () {
      expect(owedTo('Nithin', all), 130434 + 28500);
    });

    test('the name is matched however it was typed', () {
      expect(owedTo('  nithin  ', all), 130434 + 28500);
    });

    test('everyone owed is listed, dearest first', () {
      final people = owedByPerson(all);
      expect(people.first.who, 'Nithin');
      expect(people.first.debts, 5, reason: 'four cards and the loan');
      expect(people.first.owed, 130434 + 28500);
    });

    test("the user's own card is not filed under anybody", () {
      final people = owedByPerson(all);
      expect(people.map((p) => p.who), ['Nithin'],
          reason: "a card of the user's own has no one to group it under");
    });

    test('somebody who is owed nothing is not listed', () {
      expect(owedTo('Sriram', all), 0);
    });
  });

  group('the day the payment is due', () {
    test('the next due date is the next time that day comes round', () {
      // One Card: cut on the 5th, due on the 20th. On 28 Dec the 20 Dec
      // payment has gone; the one still ahead is 20 Jan.
      expect(nextDueOn(20, DateTime(2026, 12, 28)), DateTime(2027, 1, 20));
    });

    test('money due today is still due', () {
      expect(nextDueOn(30, DateTime(2026, 12, 30)), DateTime(2026, 12, 30));
    });

    test('a due day past the end of a short month lands on its last day', () {
      expect(nextDueOn(31, DateTime(2027, 2, 1)), DateTime(2027, 2, 28));
    });

    test('a card with no due day recorded says so rather than guessing', () {
      expect(nextDueOn(null, DateTime(2026, 12, 28)), isNull);
      expect(validDueDay(0), isNull);
      expect(validDueDay(32), isNull);
    });

    test('a borrowed card joins what is due next', () {
      final oneCard = AccountModel(
        id: 'One Card',
        name: 'One Card',
        type: 'Credit',
        balance: 0,
        creditLimit: 28170,
        openingBalance: 0,
        heldBy: 'Nithin',
        statementDay: 5,
        dueDay: 20,
      );
      final debts = cardLiabilities(
        [oneCard],
        none,
        asOf: DateTime(2026, 12, 28),
      );
      expect(debts.single.nextDue, DateTime(2027, 1, 20));
      expect(nextDueAmong(debts)?.name, 'One Card',
          reason: 'a card with a due day is something that falls due');
    });

    test('a card with no due day does not claim to fall due', () {
      final debts = cardLiabilities([mine], none, asOf: DateTime(2026, 12, 28));
      expect(debts.single.nextDue, isNull);
      expect(nextDueAmong(debts), isNull);
    });
  });
}
