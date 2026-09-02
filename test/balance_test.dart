import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

AccountModel acc(String id, {double opening = 0}) => AccountModel(
      id: id,
      name: id,
      type: 'Bank',
      balance: 0,
      openingBalance: opening,
    );

TransactionModel tx({
  required String id,
  required double amount,
  required String type,
  required String accountId,
  String? destinationAccountId,
  String status = 'success',
  bool isSelfTransfer = false,
  int day = 1,
  int hour = 12,
}) =>
    TransactionModel(
      id: id,
      amount: amount,
      timestamp: DateTime(2026, 9, day, hour),
      title: id,
      type: type,
      accountId: accountId,
      destinationAccountId: destinationAccountId,
      status: status,
      isSelfTransfer: isSelfTransfer,
    );

void main() {
  group('signed amounts', () {
    test('income adds and expense subtracts on the owning account', () {
      expect(signedAmountFor(tx(id: 'a', amount: 100, type: 'Income', accountId: 'k'), 'k'), 100);
      expect(signedAmountFor(tx(id: 'b', amount: 100, type: 'Expense', accountId: 'k'), 'k'), -100);
    });

    test('ignores transactions belonging to another account', () {
      expect(signedAmountFor(tx(id: 'a', amount: 100, type: 'Expense', accountId: 'k'), 'x'), 0);
    });

    test('a two-legged transfer leaves the source and lands in the destination', () {
      final t = tx(
          id: 't', amount: 250, type: 'Transfer', accountId: 'k', destinationAccountId: 'a');
      expect(signedAmountFor(t, 'k'), -250);
      expect(signedAmountFor(t, 'a'), 250);
      expect(signedAmountFor(t, 'other'), 0);
    });

    test('a one-legged self transfer keeps its real direction', () {
      // "Received Rs.500 in your Kotak from <your own name>" is money IN, even
      // though it is a transfer between the user's own accounts.
      final incoming = tx(
          id: 's', amount: 500, type: 'Income', accountId: 'k', isSelfTransfer: true);
      expect(signedAmountFor(incoming, 'k'), 500);

      final outgoing = tx(
          id: 's2', amount: 80, type: 'Expense', accountId: 'a', isSelfTransfer: true);
      expect(signedAmountFor(outgoing, 'a'), -80);
    });

    test('unsettled transactions do not move the balance', () {
      expect(
          signedAmountFor(
              tx(id: 'p', amount: 100, type: 'Expense', accountId: 'k', status: 'pending'), 'k'),
          0);
      expect(
          signedAmountFor(
              tx(id: 'c', amount: 100, type: 'Expense', accountId: 'k', status: 'cancelled'), 'k'),
          0);
    });

    test('a capture nobody has checked does not move the balance', () {
      // It has not been verified: it may be a duplicate, a misread amount, or
      // something that was never a payment. Letting it move the headline figure
      // would build the number the user trusts most on the least-checked data.
      final unchecked =
          tx(id: 'r', amount: 40, type: 'Expense', accountId: 'k', status: 'needs_review');
      expect(signedAmountFor(unchecked, 'k'), 0);
      // It is still shown, and still says what it would do once confirmed.
      expect(isVisible(unchecked), isTrue);
      expect(provisionalAmountFor(unchecked, 'k'), -40);
    });

    test('confirming a capture is what lets it count', () {
      final unchecked =
          tx(id: 'r', amount: 40, type: 'Expense', accountId: 'k', status: 'needs_review');
      expect(signedAmountFor(unchecked, 'k'), 0);
      final confirmed = unchecked.copyWith(status: 'success');
      expect(signedAmountFor(confirmed, 'k'), -40);
      expect(provisionalAmountFor(confirmed, 'k'), 0);
    });
  });

  group('what is waiting to be checked', () {
    test('totals the unchecked captures so the gap can be shown', () {
      final account = acc('k', opening: 1000);
      final txs = [
        tx(id: '1', amount: 200, type: 'Expense', accountId: 'k', status: 'success'),
        tx(id: '2', amount: 50, type: 'Expense', accountId: 'k', status: 'needs_review'),
        tx(id: '3', amount: 30, type: 'Income', accountId: 'k', status: 'needs_review'),
      ];
      expect(currentBalanceOf(account, txs), 800);
      expect(awaitingReviewTotal(txs, accountId: 'k'), -20);
    });

    test('ignores pending and cancelled, which are not captures at all', () {
      final txs = [
        tx(id: 'p', amount: 99, type: 'Expense', accountId: 'k', status: 'pending'),
        tx(id: 'c', amount: 99, type: 'Expense', accountId: 'k', status: 'cancelled'),
      ];
      expect(awaitingReviewTotal(txs, accountId: 'k'), 0);
    });

    test('sums across every account when asked for the whole picture', () {
      final accounts = [acc('k'), acc('a')];
      final txs = [
        tx(id: '1', amount: 60, type: 'Expense', accountId: 'k', status: 'needs_review'),
        tx(id: '2', amount: 25, type: 'Expense', accountId: 'a', status: 'needs_review'),
      ];
      expect(awaitingReviewTotal(txs, accounts: accounts), -85);
    });
  });

  group('running balance', () {
    final account = acc('k', opening: 1000);
    final txs = [
      tx(id: '1', amount: 200, type: 'Expense', accountId: 'k', day: 1),
      tx(id: '2', amount: 500, type: 'Income', accountId: 'k', day: 2),
      tx(id: '3', amount: 50, type: 'Expense', accountId: 'k', day: 2, hour: 18),
    ];

    test('each row shows the balance left after it', () {
      final ledger = buildLedger(account, txs);
      expect(ledger.map((e) => e.balanceAfter).toList(), [800, 1300, 1250]);
    });

    test('current balance equals the last running balance', () {
      expect(currentBalanceOf(account, txs), 1250);
    });

    test('balance as at a cutoff ignores anything later', () {
      expect(balanceOfAsAt(account, txs, endOfDay(DateTime(2026, 9, 1))), 800);
      expect(balanceOfAsAt(account, txs, endOfDay(DateTime(2026, 9, 2))), 1250);
    });

    test('statement order is oldest first regardless of input order', () {
      final shuffled = [txs[2], txs[0], txs[1]];
      expect(buildLedger(account, shuffled).map((e) => e.tx.id).toList(), ['1', '2', '3']);
    });
  });

  group('override', () {
    final account = acc('k', opening: 1000);
    final txs = [
      tx(id: '1', amount: 200, type: 'Expense', accountId: 'k', day: 1),
      tx(id: '2', amount: 500, type: 'Income', accountId: 'k', day: 5),
    ];

    test('an override makes the closing balance match the statement exactly', () {
      final cutoff = endOfDay(DateTime(2026, 9, 1));
      final ledgerBalance = balanceOfAsAt(account, txs, cutoff);
      expect(ledgerBalance, 800);

      // The statement says 750 — something was missed.
      final adj = buildAdjustment(
        accountId: 'k',
        asAt: cutoff,
        ledgerBalance: ledgerBalance,
        statementBalance: 750,
      );
      expect(adj.amount, -50);
      expect(adj.title, kAdjustmentTitle);

      final corrected = [...txs, adj];
      expect(balanceOfAsAt(account, corrected, cutoff), 750);
    });

    test('later transactions keep their own amounts and simply re-flow', () {
      final cutoff = endOfDay(DateTime(2026, 9, 1));
      final adj = buildAdjustment(
        accountId: 'k',
        asAt: cutoff,
        ledgerBalance: balanceOfAsAt(account, txs, cutoff),
        statementBalance: 750,
      );
      final corrected = [...txs, adj];

      // The Sep 5 income is untouched...
      final later = buildLedger(account, corrected).firstWhere((e) => e.tx.id == '2');
      expect(later.delta, 500);
      // ...and the closing balance is the corrected base plus it.
      expect(currentBalanceOf(account, corrected), 1250);
    });

    test('an override that already matches records a zero adjustment', () {
      final cutoff = endOfDay(DateTime(2026, 9, 1));
      final adj = buildAdjustment(
        accountId: 'k',
        asAt: cutoff,
        ledgerBalance: 800,
        statementBalance: 800,
      );
      expect(adj.amount, 0);
    });

    test('adjustments are excluded from another account', () {
      final adj = buildAdjustment(
        accountId: 'k',
        asAt: DateTime(2026, 9, 1),
        ledgerBalance: 800,
        statementBalance: 750,
      );
      expect(signedAmountFor(adj, 'other'), 0);
    });
  });

  group('bank-stated balance', () {
    test('flags a row where the bank disagrees with the running balance', () {
      final account = acc('k', opening: 1000);
      final txs = [
        TransactionModel(
          id: '1',
          amount: 948,
          timestamp: DateTime(2026, 9, 1, 16, 25),
          title: 'Swiggy',
          type: 'Expense',
          accountId: 'k',
          status: 'success',
          rawNotificationText:
              'Rs.948.00 spent via Kotak Debit Card XX0000. Avl bal Rs.52.00',
        ),
      ];
      final entry = buildLedger(account, txs).single;
      expect(entry.balanceAfter, 52.0);
      expect(entry.statedBalance, 52.0);
      expect(entry.disagreesWithBank, isFalse);

      // Now with an opening balance that cannot be right.
      final wrong = buildLedger(acc('k', opening: 100), txs).single;
      expect(wrong.balanceAfter, -848.0);
      expect(wrong.drift, 900.0);
      expect(wrong.disagreesWithBank, isTrue);
    });

    test('offers the latest stated balance at or before a cutoff', () {
      final account = acc('k', opening: 0);
      TransactionModel withBal(String id, int hour, double amt, String raw) =>
          TransactionModel(
            id: id,
            amount: amt,
            timestamp: DateTime(2026, 9, 1, hour),
            title: id,
            type: 'Expense',
            accountId: 'k',
            status: 'success',
            rawNotificationText: raw,
          );
      final ledger = buildLedger(account, [
        withBal('a', 9, 10, 'debited. Avl bal Rs.500.00'),
        withBal('b', 15, 20, 'debited. Avl bal Rs.480.00'),
        withBal('c', 20, 30, 'debited. Avl bal Rs.450.00'),
      ]);
      expect(bankStatedBalanceAt(ledger, DateTime(2026, 9, 1, 16)), 480.0);
      expect(bankStatedBalanceAt(ledger, endOfDay(DateTime(2026, 9, 1))), 450.0);
      expect(bankStatedBalanceAt(ledger, DateTime(2026, 9, 1, 8)), isNull);
    });

    test('never trusts a stated balance on a transfer', () {
      // "Rs 200.00 added to Amazon Pay Wallet. Updated Balance: 663.84" states
      // the DESTINATION's balance while the transaction is filed against the
      // source, so neither leg may use it.
      final t = TransactionModel(
        id: 't',
        amount: 200,
        timestamp: DateTime(2026, 9, 1),
        title: 'move',
        type: 'Transfer',
        accountId: 'k',
        destinationAccountId: 'a',
        status: 'success',
        rawNotificationText:
            'Rs 200.00 added to Amazon Pay Wallet. Updated Balance: 663.84',
      );
      expect(buildLedger(acc('k'), [t]).single.statedBalance, isNull);
      expect(buildLedger(acc('a'), [t]).single.statedBalance, isNull);
      expect(buildLedger(acc('k'), [t]).single.disagreesWithBank, isFalse);
    });
  });

  group('re-pinning overrides when the opening balance changes', () {
    // An override says "my statement read X on this date". Moving the opening
    // balance must not quietly break that promise.
    final txs = [
      tx(id: '1', amount: 200, type: 'Expense', accountId: 'k', day: 1),
      tx(id: '2', amount: 500, type: 'Income', accountId: 'k', day: 5),
    ];

    test('keeps the pinned closing balance after the opening balance moves', () {
      final before = acc('k', opening: 1000);
      final cutoff = endOfDay(DateTime(2026, 9, 1));
      final adj = buildAdjustment(
        accountId: 'k',
        asAt: cutoff,
        ledgerBalance: balanceOfAsAt(before, txs, cutoff),
        statementBalance: 750,
      );
      final all = [...txs, adj];
      expect(balanceOfAsAt(before, all, cutoff), 750);

      final targets = adjustmentTargets(before, all);
      expect(targets[adj.id], 750);

      // The user corrects the opening balance to 400.
      final after = acc('k', opening: 400);
      // Without re-pinning the promise breaks...
      expect(balanceOfAsAt(after, all, cutoff), 150);

      // ...so re-solve the override.
      final repinned = repinAdjustments(account: after, all: all, targets: targets);
      expect(repinned, hasLength(1));
      final fixed = [...txs, repinned.single];
      expect(balanceOfAsAt(after, fixed, cutoff), 750);
      // The delta changed, the promise did not.
      expect(repinned.single.amount, 550);
    });

    test('re-pins several overrides in order', () {
      final before = acc('k', opening: 1000);
      final c1 = endOfDay(DateTime(2026, 9, 1));
      final c2 = endOfDay(DateTime(2026, 9, 5));
      var all = [...txs];
      all = [
        ...all,
        buildAdjustment(
            accountId: 'k',
            asAt: c1,
            ledgerBalance: balanceOfAsAt(before, all, c1),
            statementBalance: 750),
      ];
      all = [
        ...all,
        buildAdjustment(
            accountId: 'k',
            asAt: c2,
            ledgerBalance: balanceOfAsAt(before, all, c2),
            statementBalance: 1300),
      ];
      expect(balanceOfAsAt(before, all, c1), 750);
      expect(balanceOfAsAt(before, all, c2), 1300);

      final targets = adjustmentTargets(before, all);
      final after = acc('k', opening: 25);
      final repinned = repinAdjustments(account: after, all: all, targets: targets);
      final byId = {for (final t in repinned) t.id: t};
      final fixed = [for (final t in all) byId[t.id] ?? t];

      expect(balanceOfAsAt(after, fixed, c1), 750);
      expect(balanceOfAsAt(after, fixed, c2), 1300);
    });

    test('returns nothing to write when the opening balance is unchanged', () {
      final account = acc('k', opening: 1000);
      final cutoff = endOfDay(DateTime(2026, 9, 1));
      final all = [
        ...txs,
        buildAdjustment(
            accountId: 'k',
            asAt: cutoff,
            ledgerBalance: balanceOfAsAt(account, txs, cutoff),
            statementBalance: 750),
      ];
      final targets = adjustmentTargets(account, all);
      expect(repinAdjustments(account: account, all: all, targets: targets), isEmpty);
    });
  });

  _creditCardTests();

  group('period boundaries', () {
    test('endOfMonth lands on the last instant of the month', () {
      expect(endOfMonth(DateTime(2026, 9, 3)), DateTime(2026, 9, 30, 23, 59, 59, 999));
      expect(endOfMonth(DateTime(2026, 12, 3)), DateTime(2026, 12, 31, 23, 59, 59, 999));
      // February in a leap year.
      expect(endOfMonth(DateTime(2028, 2, 3)), DateTime(2028, 2, 29, 23, 59, 59, 999));
    });

    test('totalBalance sums every account from its own opening balance', () {
      final accounts = [acc('k', opening: 100), acc('a', opening: 200)];
      final txs = [
        tx(id: '1', amount: 50, type: 'Expense', accountId: 'k'),
        tx(id: '2', amount: 25, type: 'Income', accountId: 'a'),
      ];
      expect(totalBalance(accounts, txs), 275);
    });
  });
}

/// A credit card is money owed, not money held. Keeping that straight matters
/// in two places: it must never be added to the headline balance, and it must
/// never be shown to the user as a negative number.
void _creditCardTests() {
  AccountModel card(String id, {double opening = 0}) => AccountModel(
      id: id, name: id, type: 'Credit', balance: 0, openingBalance: opening);
  AccountModel bank(String id, {double opening = 0}) => AccountModel(
      id: id, name: id, type: 'Bank', balance: 0, openingBalance: opening);

  TransactionModel spend(String id, String account, double amount) =>
      TransactionModel(
        id: id,
        amount: amount,
        timestamp: DateTime(2026, 9, 2),
        title: id,
        type: 'Expense',
        accountId: account,
        status: 'success',
      );

  group('credit cards', () {
    test('what you owe on a card stays out of what you have', () {
      final accounts = [bank('hdfc', opening: 10000), card('visa', opening: -25000)];
      const txs = <TransactionModel>[];
      // The old total was 10000 + (-25000) = -15000, which read as though the
      // user had less than nothing in the bank.
      expect(totalBalance(accounts, txs), 10000);
      expect(totalOwed(accounts, txs), 25000);
    });

    test('spending on a card increases what is owed, not what is held', () {
      final accounts = [bank('hdfc', opening: 10000), card('visa', opening: -25000)];
      final txs = [spend('t', 'visa', 3000)];
      expect(totalBalance(accounts, txs), 10000, reason: 'the bank is untouched');
      expect(totalOwed(accounts, txs), 28000);
    });

    test('paying the bill lowers what is owed and what is held', () {
      final accounts = [bank('hdfc', opening: 10000), card('visa', opening: -25000)];
      final payment = TransactionModel(
        id: 'bill',
        amount: 5000,
        timestamp: DateTime(2026, 9, 2),
        title: 'card bill',
        type: 'Transfer',
        accountId: 'hdfc',
        destinationAccountId: 'visa',
        status: 'success',
      );
      expect(totalBalance(accounts, [payment]), 5000);
      expect(totalOwed(accounts, [payment]), 20000);
    });

    test('a card is shown as a positive amount owed', () {
      final visa = card('visa', opening: -25000);
      expect(currentBalanceOf(visa, const []), -25000, reason: 'stored as debt');
      expect(displayBalanceOf(visa, const []), 25000, reason: 'shown as owed');
      // A normal account is untouched by the flip.
      expect(displayBalanceOf(bank('hdfc', opening: 500), const []), 500);
    });

    test('what the user types for a card is stored as debt', () {
      // They enter what they owe; the ledger needs it negative.
      expect(openingBalanceFromInput('Credit', 25000), -25000);
      expect(openingBalanceFromInput('Credit', -25000), -25000,
          reason: 'a minus sign they added themselves must not double-negate');
      expect(openingBalanceFromInput('Bank', 500), 500);
      expect(openingBalanceFromInput('Bank', -500), -500,
          reason: 'a bank account really can be overdrawn');
    });
  });
}
