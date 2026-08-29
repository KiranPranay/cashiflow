/// Balance arithmetic for accounts.
///
/// Balances are DERIVED, never stored. An account carries an opening balance;
/// every displayed figure is that opening balance plus the signed sum of the
/// account's settled transactions. This is what makes a balance checkable: any
/// number on screen can be traced to the rows above it, and correcting one row
/// re-flows every figure after it automatically.
///
/// The previous design stored a running total on the account and patched it
/// by hand from six call sites, while notification-captured transactions never
/// patched it at all — so it drifted and could not be reconciled.
library;

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// Marks a reconciliation entry created when the user overrides a closing
/// balance to match their statement. Carries a SIGNED [TransactionModel.amount]
/// (negative when the statement was lower than the ledger).
const String kAdjustmentType = 'Adjustment';

/// Title given to those entries. "Balance adjustment" is the plain-language
/// form of the standard bookkeeping reconciling entry — the same thing
/// QuickBooks calls a reconciliation discrepancy and YNAB a reconciliation
/// balance adjustment — and it reads clearly in a transaction list.
const String kAdjustmentTitle = 'Balance adjustment';

/// Statuses whose money has actually moved. 'pending' is a Pay Hub intent that
/// has not been confirmed yet, and 'cancelled' never happened; neither counts.
bool isSettled(TransactionModel tx) =>
    tx.status == 'success' || tx.status == 'needs_review';

/// How much [tx] moves the balance of [accountId], with sign. Returns 0 when
/// the transaction does not touch that account.
double signedAmountFor(TransactionModel tx, String accountId) {
  if (!isSettled(tx)) return 0;

  // Adjustments already carry their sign.
  if (tx.type == kAdjustmentType) {
    return tx.accountId == accountId ? tx.amount : 0;
  }

  // A two-legged transfer leaves the source and lands in the destination.
  if (tx.type == 'Transfer') {
    if (tx.destinationAccountId == accountId) return tx.amount;
    if (tx.accountId == accountId) return -tx.amount;
    return 0;
  }

  if (tx.accountId != accountId) return 0;
  return tx.type == 'Income' ? tx.amount : -tx.amount;
}

/// True when [tx] appears on [accountId]'s statement at all.
bool touchesAccount(TransactionModel tx, String accountId) =>
    tx.accountId == accountId || tx.destinationAccountId == accountId;

/// Transactions that belong on [accountId]'s statement, oldest first — the
/// order a bank statement uses, and the order a running balance requires.
List<TransactionModel> ledgerFor(
  Iterable<TransactionModel> all,
  String accountId,
) {
  final rows = all.where((t) => touchesAccount(t, accountId) && isSettled(t)).toList();
  rows.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return rows;
}

/// The account's balance right now: opening balance plus everything settled.
double currentBalanceOf(AccountModel account, Iterable<TransactionModel> all) =>
    balanceOfAsAt(account, all, null);

/// The account's balance as at [cutoff] (inclusive), or now when [cutoff] is
/// null. This is the figure a statement for that period should show.
double balanceOfAsAt(
  AccountModel account,
  Iterable<TransactionModel> all,
  DateTime? cutoff,
) {
  var balance = account.openingBalance;
  for (final tx in all) {
    if (cutoff != null && tx.timestamp.isAfter(cutoff)) continue;
    balance += signedAmountFor(tx, account.id);
  }
  return balance;
}

/// Sum of every account's derived balance.
double totalBalance(
  Iterable<AccountModel> accounts,
  Iterable<TransactionModel> all,
) =>
    accounts.fold<double>(0, (sum, a) => sum + currentBalanceOf(a, all));

/// One line of an account statement: a transaction and the balance left after
/// it was applied.
class LedgerEntry {
  final TransactionModel tx;

  /// Signed effect of [tx] on this account.
  final double delta;

  /// Account balance immediately after [tx].
  final double balanceAfter;

  /// The balance the bank stated in this notification, when it did. A gap
  /// between this and [balanceAfter] means the ledger is missing something.
  final double? statedBalance;

  const LedgerEntry({
    required this.tx,
    required this.delta,
    required this.balanceAfter,
    this.statedBalance,
  });

  /// How far the ledger is from what the bank said at this point, or null when
  /// the bank said nothing.
  double? get drift =>
      statedBalance == null ? null : statedBalance! - balanceAfter;

  /// True when the bank's own figure disagrees with the running balance.
  bool get disagreesWithBank => (drift?.abs() ?? 0) > 0.01;
}

/// Builds the running-balance statement for [account], oldest first.
List<LedgerEntry> buildLedger(
  AccountModel account,
  Iterable<TransactionModel> all,
) {
  final rows = ledgerFor(all, account.id);
  var running = account.openingBalance;
  return [
    for (final tx in rows)
      () {
        final delta = signedAmountFor(tx, account.id);
        running += delta;
        return LedgerEntry(
          tx: tx,
          delta: delta,
          balanceAfter: running,
          // Only trust the bank's figure when the message unambiguously
          // describes this account. A transfer's notification may state the
          // balance of either leg ("Rs 200 added to Amazon Pay Wallet.
          // Updated Balance: 663.84" is the wallet's balance, not the bank
          // account the money left), so transfers are never trusted.
          statedBalance: tx.type != 'Transfer' && tx.accountId == account.id
              ? statedBalanceIn(tx.rawNotificationText)
              : null,
        );
      }()
  ];
}

/// The last instant of [day], used as the cutoff for a day's closing balance.
DateTime endOfDay(DateTime day) =>
    DateTime(day.year, day.month, day.day, 23, 59, 59, 999);

/// The last instant of the month containing [day].
DateTime endOfMonth(DateTime day) {
  final firstOfNext = day.month == 12
      ? DateTime(day.year + 1, 1, 1)
      : DateTime(day.year, day.month + 1, 1);
  return firstOfNext.subtract(const Duration(milliseconds: 1));
}

/// True when [a] and [b] fall on the same calendar day.
bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// True when [a] and [b] fall in the same calendar month.
bool isSameMonth(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month;

/// Builds the reconciliation entry recorded when the user says a closing
/// balance should have been [statementBalance] rather than [ledgerBalance].
///
/// The entry is stamped at [asAt] so it lands inside the period being
/// corrected; because balances are derived, every later row simply re-flows
/// from the corrected base and keeps its own amount.
TransactionModel buildAdjustment({
  required String accountId,
  required DateTime asAt,
  required double ledgerBalance,
  required double statementBalance,
  String? note,
}) {
  final delta = statementBalance - ledgerBalance;
  return TransactionModel(
    id: 'adj_${asAt.millisecondsSinceEpoch}_$accountId',
    amount: delta,
    timestamp: asAt,
    title: kAdjustmentTitle,
    type: kAdjustmentType,
    accountId: accountId,
    description: note ??
        'Reconciled to statement: ledger showed '
            '${ledgerBalance.toStringAsFixed(2)}, statement '
            '${statementBalance.toStringAsFixed(2)}.',
    status: 'success',
  );
}


/// The most recent balance a bank stated at or before [cutoff], which is the
/// best default to offer when reconciling that period's closing balance.
double? bankStatedBalanceAt(List<LedgerEntry> ledger, DateTime cutoff) {
  double? latest;
  for (final entry in ledger) {
    if (entry.tx.timestamp.isAfter(cutoff)) break;
    if (entry.statedBalance != null) latest = entry.statedBalance;
  }
  return latest;
}

/// The absolute balance each override was created to pin its period to.
///
/// An override means "my statement said X on this date". That promise is an
/// absolute figure, not the delta stored on the entry — so whenever the
/// opening balance moves, the deltas must be re-solved to keep the same
/// promise. Capture the targets BEFORE changing the opening balance.
Map<String, double> adjustmentTargets(
  AccountModel account,
  Iterable<TransactionModel> all,
) =>
    {
      for (final entry in buildLedger(account, all))
        if (entry.tx.type == kAdjustmentType) entry.tx.id: entry.balanceAfter,
    };

/// Re-solves each override's amount so its period still closes on the figure
/// in [targets], given [account]'s new opening balance. Returns only the
/// entries whose amount actually changed, ready to be written back.
List<TransactionModel> repinAdjustments({
  required AccountModel account,
  required Iterable<TransactionModel> all,
  required Map<String, double> targets,
}) {
  final rows = ledgerFor(all, account.id);
  var running = account.openingBalance;
  final updated = <TransactionModel>[];

  for (final tx in rows) {
    final target = tx.type == kAdjustmentType ? targets[tx.id] : null;
    if (target == null) {
      running += signedAmountFor(tx, account.id);
      continue;
    }
    final amount = target - running;
    running = target;
    if ((amount - tx.amount).abs() > 0.005) {
      updated.add(tx.copyWith(amount: amount));
    }
  }
  return updated;
}
