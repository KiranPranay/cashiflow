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

/// Whether [tx] counts toward a balance.
///
/// Only a confirmed transaction does. A capture still awaiting review is real
/// money in all likelihood, but it has not been checked by anyone: it may be a
/// duplicate, a misread amount, or something that was never a payment. Letting
/// it move the headline balance means the figure the user trusts most is the
/// one built on the least-verified data, so it is shown separately instead —
/// see [awaitingReviewTotal].
bool isConfirmed(TransactionModel tx) => tx.status == 'success';

/// A capture the app has recorded but nobody has checked yet. Shown on the
/// statement, deliberately not counted.
bool isAwaitingReview(TransactionModel tx) => tx.status == 'needs_review';

/// Whether [tx] belongs on a statement at all. 'pending' is a Pay Hub intent
/// that has not been confirmed, and 'cancelled' never happened.
bool isVisible(TransactionModel tx) => isConfirmed(tx) || isAwaitingReview(tx);

/// How much [tx] moves the balance of [accountId], with sign. Returns 0 when
/// the transaction does not touch that account.
double signedAmountFor(TransactionModel tx, String accountId) {
  if (!isConfirmed(tx)) return 0;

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

/// What [tx] would do to [accountId] once confirmed. Used to show an unchecked
/// capture its amount without letting it move the balance.
double provisionalAmountFor(TransactionModel tx, String accountId) {
  if (!isAwaitingReview(tx)) return 0;
  if (tx.type == kAdjustmentType) return tx.accountId == accountId ? tx.amount : 0;
  if (tx.type == 'Transfer') {
    if (tx.destinationAccountId == accountId) return tx.amount;
    if (tx.accountId == accountId) return -tx.amount;
    return 0;
  }
  if (tx.accountId != accountId) return 0;
  return tx.type == 'Income' ? tx.amount : -tx.amount;
}

/// Net effect of everything still waiting to be checked, for one account or —
/// with [accountId] null — for all of them. Lets the UI disclose the gap
/// between the confirmed balance and what the app thinks it has seen.
double awaitingReviewTotal(
  Iterable<TransactionModel> all, {
  String? accountId,
  Iterable<AccountModel>? accounts,
}) {
  final ids = accountId != null
      ? [accountId]
      : (accounts ?? const <AccountModel>[]).map((a) => a.id).toList();
  var total = 0.0;
  for (final tx in all) {
    for (final id in ids) {
      total += provisionalAmountFor(tx, id);
    }
  }
  return total;
}

/// Transactions that belong on [accountId]'s statement, oldest first — the
/// order a bank statement uses, and the order a running balance requires.
List<TransactionModel> ledgerFor(
  Iterable<TransactionModel> all,
  String accountId,
) {
  final rows = all.where((t) => touchesAccount(t, accountId) && isVisible(t)).toList();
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

/// A card's balance is credit still available to spend, not money held.
bool isCreditAccount(AccountModel a) => a.type == 'Credit';

/// Money the user actually has: banks, wallets and cash, never cards.
///
/// A card's balance is headroom on someone else's money. Adding it to the
/// others inflated the figure by the size of the card's unused limit, which is
/// not money the user owns.
double totalBalance(
  Iterable<AccountModel> accounts,
  Iterable<TransactionModel> all,
) =>
    accounts
        .where((a) => !isCreditAccount(a))
        .fold<double>(0, (sum, a) => sum + currentBalanceOf(a, all));

/// What is still free to spend on [account], which for a card is simply its
/// balance. Null for anything that is not a card.
double? availableCreditOn(AccountModel account, Iterable<TransactionModel> all) =>
    isCreditAccount(account) ? currentBalanceOf(account, all) : null;

/// What is owed on a card: the limit less the credit still available.
///
/// This is the figure the user is liable for, and it is a *derived* one. The
/// balance falls as the card is used and rises again when the bill is paid, so
/// the ledger arithmetic is the same as every other account and needs no
/// special case — the debt is the gap between the limit and what is left.
///
/// Null when no limit is recorded: without one the debt is genuinely unknown,
/// and showing zero would claim the card is paid off.
double? owedOn(AccountModel account, Iterable<TransactionModel> all) {
  if (!isCreditAccount(account) || account.creditLimit <= 0) return null;
  return account.creditLimit - currentBalanceOf(account, all);
}

/// Total owed across every card whose limit is known.
double totalOwed(
  Iterable<AccountModel> accounts,
  Iterable<TransactionModel> all,
) =>
    accounts.fold<double>(0, (sum, a) => sum + (owedOn(a, all) ?? 0));

/// Share of the limit in use, 0..1, or null when there is no limit to measure
/// against. Kept here rather than in a widget because it is a figure worth
/// reporting on, not only drawing.
double? creditUtilisationOf(AccountModel account, Iterable<TransactionModel> all) {
  final owed = owedOn(account, all);
  if (owed == null) return null;
  return owed / account.creditLimit;
}

/// The figure to put on screen for [account]. A card shows the credit it has
/// left, which is what its balance already is, so nothing is flipped anywhere.
double displayBalanceOf(AccountModel account, Iterable<TransactionModel> all) =>
    currentBalanceOf(account, all);

/// How an opening balance is stored, given what the user typed.
///
/// Nothing is transformed: for a card the user enters the credit they had left,
/// which is exactly what the ledger holds. This exists as a named seam so that
/// every form goes through one place if that ever stops being true.
double openingBalanceFromInput(String accountType, double entered) => entered;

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
    this.provisionalAmount = 0,
  });

  /// How far the ledger is from what the bank said at this point, or null when
  /// the bank said nothing.
  double? get drift =>
      statedBalance == null ? null : statedBalance! - balanceAfter;

  /// True when the bank's own figure disagrees with the running balance.
  bool get disagreesWithBank => (drift?.abs() ?? 0) > 0.01;

  /// False for a capture nobody has checked yet: it is listed, with its amount,
  /// but [balanceAfter] is unchanged by it.
  bool get countsTowardBalance => isConfirmed(tx);

  /// What this row will do to the balance once confirmed.
  double get provisionalDelta => provisionalAmount;

  /// Set for an unchecked capture; zero once confirmed.
  final double provisionalAmount;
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
          provisionalAmount: provisionalAmountFor(tx, account.id),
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
