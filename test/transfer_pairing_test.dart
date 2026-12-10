import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/transfer_pairing.dart';

/// One transfer between the user's own accounts is announced twice — the bank
/// says money left, the wallet says money arrived. Recorded as two rows it is
/// counted as both spending and income, and asks to be reviewed twice.
void main() {
  AccountModel acc(String id, {double opening = 0}) =>
      AccountModel(id: id, name: id, type: 'Bank', balance: 0, openingBalance: opening);

  TransactionModel leg(String id, String type, String account, {int minute = 45}) =>
      TransactionModel(
        id: id,
        amount: 100,
        timestamp: DateTime(2026, 9, 2, 17, minute),
        title: type == 'Expense' ? 'block' : 'Amazon Pay Wallet',
        type: type,
        accountId: account,
        categoryId: 'cat_2',
        status: 'needs_review',
      );

  test('two one-sided legs double-count the money', () {
    // What the bug looked like: Rs.100 left Axis and arrived in the wallet, and
    // the ledger showed a Rs.100 expense AND a Rs.100 income.
    final axis = acc('axis', opening: 1000);
    final wallet = acc('wallet', opening: 0);
    final legs = [
      leg('a', 'Expense', 'axis').copyWith(status: 'success'),
      leg('b', 'Income', 'wallet', minute: 46).copyWith(status: 'success'),
    ];
    expect(currentBalanceOf(axis, legs), 900);
    expect(currentBalanceOf(wallet, legs), 100);
    // Both appear as ordinary spending/earning rather than as one movement.
    expect(legs.every((t) => t.type != 'Transfer'), isTrue);
  });

  test('merged into one transfer, the money only moves once', () {
    final axis = acc('axis', opening: 1000);
    final wallet = acc('wallet', opening: 0);
    final merged = TransactionModel(
      id: 'a',
      amount: 100,
      timestamp: DateTime(2026, 9, 2, 17, 45),
      title: 'Moved between your accounts',
      type: 'Transfer',
      accountId: 'axis',
      destinationAccountId: 'wallet',
      categoryId: null,
      status: 'success',
      isSelfTransfer: true,
    );
    expect(currentBalanceOf(axis, [merged]), 900);
    expect(currentBalanceOf(wallet, [merged]), 100);

    // ...and it is not spending, so it stays out of the month's totals.
    expect(merged.type, 'Transfer');
    expect(merged.categoryId, isNull,
        reason: 'moving your own money is not a category of spending');
  });

  test('a transfer carries no category, which copyWith cannot express', () {
    // copyWith reads null as "keep what is there", so the merged row has to be
    // built outright or it silently keeps the category of the leg it replaced.
    final withCategory = leg('a', 'Expense', 'axis');
    expect(withCategory.copyWith(categoryId: null).categoryId, 'cat_2',
        reason: 'this is exactly the trap the merge has to avoid');
  });

  test('a transfer is excluded from spending totals on both sides', () {
    final merged = TransactionModel(
      id: 'a',
      amount: 100,
      timestamp: DateTime(2026, 9, 2),
      title: 'Moved between your accounts',
      type: 'Transfer',
      accountId: 'axis',
      destinationAccountId: 'wallet',
      status: 'success',
      isSelfTransfer: true,
    );
    // Neither leg reads as Income or Expense, which is what the dashboard sums.
    expect(merged.type, isNot('Income'));
    expect(merged.type, isNot('Expense'));
    expect(signedAmountFor(merged, 'axis'), -100);
    expect(signedAmountFor(merged, 'wallet'), 100);
    expect(signedAmountFor(merged, 'someone_else'), 0);
  });

  group('recognising the two halves', _matching);
  group('a reference seen before', _duplicates);
  group('the notifications behind a merged transfer', _sourceText);
}

/// Which two captures are the same movement, and how sure we are.
void _matching() {
  final at = DateTime(2026, 12, 9, 17, 45);

  TransactionModel row({
    String id = 'other',
    double amount = 100,
    String type = 'Income',
    String accountId = 'wallet',
    String? reference,
    String status = 'needs_review',
    String? destination,
    DateTime? when,
    String? raw = 'Rs.100 credited to your Amazon Pay wallet.',
  }) =>
      TransactionModel(
        id: id,
        amount: amount,
        timestamp: when ?? at,
        title: 'Amazon Pay',
        type: type,
        accountId: accountId,
        destinationAccountId: destination,
        categoryId: 'cat_2',
        referenceNumber: reference,
        status: status,
        rawNotificationText: raw,
      );

  TransferLeg leg({
    double amount = 100,
    String type = 'Expense',
    String accountId = 'axis',
    String? reference,
    Duration after = Duration.zero,
  }) =>
      TransferLeg(
        amount: amount,
        type: type,
        accountId: accountId,
        timestamp: at.add(after),
        reference: reference,
      );

  test('a shared reference joins the halves however far apart they arrive', () {
    // The bank texts at once, the other bank emails the next morning.
    final pair = findTransferPair(
      leg: leg(reference: 'UPI632089', after: const Duration(hours: 14)),
      ledger: [row(reference: 'UPI632089')],
    );
    expect(pair, isNotNull);
    expect(pair!.evidence, PairEvidence.sharedReference);
    expect(pair.canFileWithoutChecking, isTrue,
        reason: 'the reference is the bank saying these are one movement');
  });

  test('beyond two days even a shared reference is left alone', () {
    expect(
      findTransferPair(
        leg: leg(reference: 'UPI632089', after: const Duration(hours: 60)),
        ledger: [row(reference: 'UPI632089')],
      ),
      isNull,
    );
  });

  test('without a reference, the amount and direction carry it for an hour',
      () {
    final pair = findTransferPair(
      leg: leg(after: const Duration(minutes: 50)),
      ledger: [row()],
    );
    expect(pair, isNotNull);
    expect(pair!.evidence, PairEvidence.amountAndDirection);
    expect(pair.canFileWithoutChecking, isFalse,
        reason: 'circumstantial, and a transfer moves two balances');
  });

  test('an hour was the old ten minutes: a late second leg still pairs', () {
    expect(findTransferPair(leg: leg(after: const Duration(minutes: 25)),
            ledger: [row()]),
        isNotNull);
    expect(findTransferPair(leg: leg(after: const Duration(hours: 3)),
            ledger: [row()]),
        isNull);
  });

  test('two references that disagree are two different payments', () {
    // This is the pairing the amount-and-window rule used to make wrongly.
    expect(
      findTransferPair(
        leg: leg(reference: 'UPI111', after: const Duration(minutes: 2)),
        ledger: [row(reference: 'UPI222')],
      ),
      isNull,
    );
  });

  test('a leg whose bank could not be read still joins a placed one', () {
    final pair = findTransferPair(
      leg: leg(accountId: 'unknown_bank', reference: 'UPI632089'),
      ledger: [row(reference: 'UPI632089')],
    );
    expect(pair, isNotNull);
    expect(pair!.canFileWithoutChecking, isFalse,
        reason: 'one side has no account, so it has to be checked');
  });

  test('joining one unplaced capture to another teaches nothing', () {
    expect(
      findTransferPair(
        leg: leg(accountId: 'unknown_bank', reference: 'UPI632089'),
        ledger: [row(accountId: 'unknown_bank', reference: 'UPI632089')],
      ),
      isNull,
    );
  });

  test('a transfer already built is finished business', () {
    expect(
      findTransferPair(
        leg: leg(reference: 'UPI632089'),
        ledger: [row(reference: 'UPI632089', destination: 'axis')],
      ),
      isNull,
    );
  });

  test('a dropped or unfulfilled row is not money that moved', () {
    for (final status in ['cancelled', 'pending']) {
      expect(
        findTransferPair(
          leg: leg(reference: 'UPI632089'),
          ledger: [row(reference: 'UPI632089', status: status)],
        ),
        isNull,
        reason: status,
      );
    }
  });

  test('one account cannot be both sides of a movement', () {
    expect(
      findTransferPair(
        leg: leg(accountId: 'wallet', reference: 'UPI632089'),
        ledger: [row(accountId: 'wallet', reference: 'UPI632089')],
      ),
      isNull,
    );
  });

  test('two payments the same way round are not a transfer', () {
    expect(
      findTransferPair(
        leg: leg(reference: 'UPI632089'),
        ledger: [row(type: 'Expense', reference: 'UPI632089')],
      ),
      isNull,
    );
  });

  test('a shared reference beats a closer guess', () {
    final pair = findTransferPair(
      leg: leg(reference: 'UPI632089', after: const Duration(minutes: 30)),
      ledger: [
        row(id: 'close', when: at.add(const Duration(minutes: 29))),
        row(
            id: 'referenced',
            reference: 'UPI632089',
            when: at.subtract(const Duration(hours: 6))),
      ],
    );
    expect(pair!.other.id, 'referenced');
  });

  test('among equal guesses, the nearest in time wins', () {
    final pair = findTransferPair(
      leg: leg(after: const Duration(minutes: 30)),
      ledger: [
        row(id: 'far', when: at.subtract(const Duration(minutes: 20))),
        row(id: 'near', when: at.add(const Duration(minutes: 28))),
      ],
    );
    expect(pair!.other.id, 'near');
  });

  test('only money in or out can be half of a transfer', () {
    expect(
      findTransferPair(
          leg: leg(type: 'Transfer', reference: 'UPI632089'),
          ledger: [row(reference: 'UPI632089')]),
      isNull,
    );
  });
}

/// A reference seen before is only a duplicate if it was seen going the same
/// way. Getting this wrong is how the arriving half of a transfer vanished.
void _duplicates() {
  TransactionModel seen({
    String type = 'Expense',
    String? destination,
    String status = 'needs_review',
  }) =>
      TransactionModel(
        id: 'seen',
        amount: 100,
        timestamp: DateTime(2026, 12, 9),
        title: 'Axis',
        type: type,
        accountId: 'axis',
        destinationAccountId: destination,
        status: status,
      );

  test('the opposite direction is the other half, not a re-post', () {
    expect(referenceMeansDuplicate(existing: seen(), type: 'Income'), isFalse);
  });

  test('the same direction is the same notification again', () {
    expect(referenceMeansDuplicate(existing: seen(), type: 'Expense'), isTrue);
  });

  test('once the halves are joined, either one arriving again is a re-post',
      () {
    expect(
      referenceMeansDuplicate(
          existing: seen(type: 'Transfer', destination: 'wallet'),
          type: 'Income'),
      isTrue,
    );
  });

  test('a capture dropped during review does not reopen as a transfer leg', () {
    expect(
      referenceMeansDuplicate(
          existing: seen(status: 'cancelled'), type: 'Income'),
      isTrue,
    );
  });
}

/// The merged row has to carry both notifications: the review inbox shows the
/// text a decision rests on, and a transfer has two sides to show.
void _sourceText() {
  test('keeps both messages, in the order they arrived', () {
    expect(mergedSourceText('left Axis', 'arrived in wallet'),
        'left Axis\n\narrived in wallet');
  });

  test('does not pad out a half that is missing', () {
    expect(mergedSourceText(null, 'arrived'), 'arrived');
    expect(mergedSourceText('left', '   '), 'left');
    expect(mergedSourceText(null, null), isNull);
  });

  test('does not print the same message twice', () {
    expect(mergedSourceText('same text', 'same text'), 'same text');
  });
}
