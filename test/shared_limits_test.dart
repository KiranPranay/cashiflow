import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/shared_limits.dart';

/// Two cards on one sanctioned limit.
///
/// The real pair this was written for: an Axis Privilege card with 1,46,930
/// outstanding and a Flipkart Axis card opened beside it owing nothing, both
/// drawing on the same 1,47,000 limit with 70 left between them.
void main() {
  AccountModel card(
    String id, {
    double limit = 147000,
    double creditLeft = 70,
    String? group,
    int? billsOn,
  }) =>
      AccountModel(
        id: id,
        name: id,
        type: 'Credit',
        balance: 0,
        creditLimit: limit,
        openingBalance: creditLeft,
        limitGroup: group,
        statementDay: billsOn,
      );

  // Privilege has used all but 70 of the pool; Flipkart has spent nothing, so
  // the whole limit is still "left" as far as its own ledger knows.
  final privilege = card('Axis Privilege', creditLeft: 70, group: 'axis');
  final flipkart = card('Flipkart Axis', creditLeft: 147000, group: 'axis');
  final pair = [privilege, flipkart];
  const none = <TransactionModel>[];

  group('the pool', () {
    test('a card with no label is a pool of one', () {
      final alone = card('Kotak', limit: 27000, creditLeft: 54);
      expect(limitPoolOf(alone), isNull);
      expect(limitPoolMembers(alone, [alone]).single.id, 'Kotak');
      expect(otherCardsOnTheLimit(alone, [alone]), isEmpty);
    });

    test('a blank label shares with nobody', () {
      // Otherwise every card left blank would be pooled with every other.
      final a = card('a', group: '');
      final b = card('b', group: '   ');
      expect(limitPoolOf(a), isNull);
      expect(otherCardsOnTheLimit(a, [a, b]), isEmpty);
    });

    test('cards with the same label find each other', () {
      expect(limitPoolMembers(privilege, pair).map((a) => a.id),
          ['Axis Privilege', 'Flipkart Axis']);
      expect(otherCardsOnTheLimit(privilege, pair).single.id, 'Flipkart Axis');
    });

    test('the sanctioned limit is counted once, not added up', () {
      expect(poolLimitOf(pair), 147000);
      expect(totalCreditLimit(pair), 147000);
    });

    test('a member left blank does not shrink the pool', () {
      final blank = card('Flipkart Axis', limit: 0, group: 'axis');
      expect(poolLimitOf([privilege, blank]), 147000);
    });

    test('a card standing alone still counts its own limit', () {
      final kotak = card('Kotak', limit: 27000);
      expect(totalCreditLimit([...pair, kotak]), 147000 + 27000);
    });
  });

  group('what is owed', () {
    test('each card owes what its own ledger says', () {
      expect(owedOn(privilege, none), 146930);
      expect(owedOn(flipkart, none), 0);
    });

    test('the debt is not counted twice', () {
      // The bug this guards: two cards carrying the same limit used to report
      // the same debt each, turning 1.46L owed into nearly 3L.
      expect(poolOwed(pair, none), 146930);
      expect(totalOwed(pair, none), 146930);
      expect(totalOutstanding(liabilitiesFrom(
        accounts: pair,
        transactions: none,
        loans: const <LoanModel>[],
        asOf: DateTime(2026, 12, 18),
      )), 146930);
    });

    test('the headroom is the pool\'s, not each card\'s', () {
      expect(poolAvailable(pair, none), 70);
      expect(availableCreditFor(privilege, pair, none), 70);
      // The one that matters: Flipkart's own ledger says 1,47,000 is free.
      expect(currentBalanceOf(flipkart, none), 147000);
      expect(availableCreditFor(flipkart, pair, none), 70);
    });

    test('a card on its own reports its own headroom', () {
      final kotak = card('Kotak', limit: 27000, creditLeft: 54);
      expect(availableCreditFor(kotak, [kotak], none), 54);
    });
  });

  group('on the liabilities list', () {
    final lines = cardLiabilities(pair, none);
    final priv = lines.firstWhere((l) => l.id == 'Axis Privilege');
    final flip = lines.firstWhere((l) => l.id == 'Flipkart Axis');

    test('both cards are listed, each with its own debt', () {
      expect(lines.length, 2);
      expect(priv.outstanding, 146930);
      expect(flip.outstanding, 0);
    });

    test('share of the limit is measured against the pool', () {
      // Flipkart owes nothing and is still against the ceiling, because the
      // card beside it has used the lot. Measured on its own it would read 0%.
      expect(priv.utilisation, closeTo(0.9995, 0.0005));
      expect(flip.utilisation, closeTo(0.9995, 0.0005));
    });

    test('each says who it shares with, and what is left between them', () {
      expect(priv.sharedLimitNote, 'Shares this limit with Flipkart Axis');
      expect(flip.sharedLimitNote, 'Shares this limit with Axis Privilege');
      expect(priv.sharedAvailable, 70);
      expect(flip.sharedAvailable, 70);
      expect(priv.creditLimit, 147000);
    });

    test('a card on its own says nothing about sharing', () {
      final kotak = card('Kotak', limit: 27000, creditLeft: 54);
      final line = cardLiabilities([kotak], none).single;
      expect(line.sharedLimitNote, isNull);
      expect(line.sharedAvailable, isNull);
      expect(line.utilisation, closeTo(0.998, 0.001));
    });

    test('one limit, two billing days', () {
      // The real pair is billed eleven days apart. The limit is shared; the
      // statement is not, so neither card may take the other's date.
      final privDec = card('Axis Privilege',
          creditLeft: 70, group: 'axis', billsOn: 20);
      final flipJan = card('Flipkart Axis',
          creditLeft: 147000, group: 'axis', billsOn: 10);
      final asOf = DateTime(2026, 12, 18);
      final billed = cardLiabilities([privDec, flipJan], none, asOf: asOf);

      final p = billed.firstWhere((l) => l.id == 'Axis Privilege');
      final f = billed.firstWhere((l) => l.id == 'Flipkart Axis');
      expect(p.nextStatement, DateTime(2026, 12, 20));
      expect(f.nextStatement, DateTime(2027, 1, 10));
      // Still one shared limit, whatever the dates say.
      expect(p.sharedAvailable, 70);
      expect(f.sharedAvailable, 70);
      expect(totalCreditLimit([privDec, flipJan]), 147000);
    });

    test('three cards on one limit name both of the others', () {
      final third = card('Axis Ace', creditLeft: 147000, group: 'axis');
      final all = [...pair, third];
      final line = cardLiabilities(all, none)
          .firstWhere((l) => l.id == 'Axis Privilege');
      expect(line.sharedLimitNote,
          'Shares this limit with Axis Ace and Flipkart Axis');
    });
  });

  test('spending on one card leaves less on the other', () {
    // The whole point of a shared limit, stated as a test.
    final spend = TransactionModel(
      id: 'tx1',
      amount: 50,
      timestamp: DateTime(2026, 12, 18),
      title: 'Something on the new card',
      type: 'Expense',
      accountId: 'Flipkart Axis',
      status: 'success',
    );
    expect(poolAvailable(pair, [spend]), 20);
    expect(availableCreditFor(privilege, pair, [spend]), 20,
        reason: 'the other card has 50 less to spend, though it was not used');
    expect(owedOn(privilege, [spend]), 146930, reason: 'but it owes no more');
    expect(owedOn(flipkart, [spend]), 50);
  });
}
