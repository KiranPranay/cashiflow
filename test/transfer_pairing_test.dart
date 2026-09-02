import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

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
}
