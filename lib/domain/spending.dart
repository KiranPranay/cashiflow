/// What counts as spending, and the figures the My Spending screen reports.
///
/// Kept out of the widgets because the hard part here is not drawing: it is
/// deciding which rows are spending at all. Three kinds of transaction move a
/// balance without being money spent or earned, and every one of them is
/// common enough in a real ledger to swamp the totals:
///
///  - **Self transfers.** Moving ₹5,000 from one of your own accounts to
///    another is not ₹5,000 spent. There were 50 of these in a single
///    reconciled cycle.
///  - **Credit card rotations.** Paying the card bill is not a spend either —
///    the purchases it settles were already recorded on the card, so counting
///    the payment shows the same money leaving twice. 47 of these in the same
///    cycle.
///  - **Money that only passes through.** Funds handled on someone else's
///    behalf, or routed through one instrument to reach another, typed as
///    ordinary income and expense because that is how the bank reported them.
///    See [PassThroughRules]; the user marks the categories these land in.
///  - **Balance adjustments.** A reconciliation entry exists to make a derived
///    balance agree with a bank statement. It is bookkeeping, not behaviour.
///
/// Counting those would have put roughly ₹1.7 lakh of phantom spending into a
/// four-month chart, which is why the old screen's figures could not be
/// trusted and the chart was never worth reading.
///
/// Captures still awaiting review are also left out: they are probably real,
/// but nobody has checked them, and the headline figure should not be the
/// least-verified number on the screen. [MonthOverview.awaitingReview]
/// discloses what is being held back.
library;

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/pass_through.dart';

/// True when [tx] is money that genuinely left the user's hands.
///
/// [rules] defaults to marking nothing, so a ledger where the user has said
/// nothing about pass-through money behaves exactly as it always did.
bool countsAsSpending(
  TransactionModel tx, {
  PassThroughRules rules = PassThroughRules.none,
}) =>
    isConfirmed(tx) &&
    tx.type == 'Expense' &&
    !_isInternal(tx) &&
    !rules.movesThrough(tx.categoryId);

/// True when [tx] is money that genuinely arrived.
bool countsAsEarning(
  TransactionModel tx, {
  PassThroughRules rules = PassThroughRules.none,
}) =>
    isConfirmed(tx) &&
    tx.type == 'Income' &&
    !_isInternal(tx) &&
    !rules.movesThrough(tx.categoryId);

/// Money shuffled between the user's own accounts, or written in to reconcile
/// a balance. Real in the ledger, but not spending or earning.
bool _isInternal(TransactionModel tx) =>
    tx.isSelfTransfer ||
    tx.type == 'Transfer' ||
    tx.type == kAdjustmentType;

/// First microsecond of the month containing [d].
DateTime startOfMonth(DateTime d) => DateTime(d.year, d.month);

/// The month [offset] months before the one containing [d].
DateTime monthBefore(DateTime d, int offset) =>
    DateTime(d.year, d.month - offset);

/// Number of days in the month containing [d].
int daysInMonth(DateTime d) => DateTime(d.year, d.month + 1, 0).day;

/// "Dec" — the label a chart axis wants.
String shortMonthLabel(DateTime d) => kShortMonths[d.month - 1];

/// One month's totals.
class MonthSpend {
  const MonthSpend({
    required this.month,
    required this.spent,
    required this.earned,
  });

  /// First day of the month these totals cover.
  final DateTime month;
  final double spent;
  final double earned;

  /// What was kept. Negative means the month spent more than it took in.
  double get net => earned - spent;
}

/// [months] months of totals ending with the month containing [upTo], oldest
/// first. Months with nothing in them are present and zero, so a chart has a
/// point for every month rather than a gap that reads as "no data".
List<MonthSpend> monthlySpend(
  Iterable<TransactionModel> transactions, {
  required DateTime upTo,
  int months = 6,
  PassThroughRules rules = PassThroughRules.none,
}) {
  final spent = List<double>.filled(months, 0);
  final earned = List<double>.filled(months, 0);
  final last = startOfMonth(upTo);

  for (final tx in transactions) {
    // How many whole months back this transaction sits. Computed on the
    // calendar rather than by subtracting dates, so a short February and a
    // 31-day January do not shift anything into the wrong bucket.
    final back = (last.year - tx.timestamp.year) * 12 +
        (last.month - tx.timestamp.month);
    if (back < 0 || back >= months) continue;
    final i = months - 1 - back;
    if (countsAsSpending(tx, rules: rules)) spent[i] += tx.amount;
    if (countsAsEarning(tx, rules: rules)) earned[i] += tx.amount;
  }

  return [
    for (var i = 0; i < months; i++)
      MonthSpend(
        month: monthBefore(last, months - 1 - i),
        spent: spent[i],
        earned: earned[i],
      ),
  ];
}

/// Spending in one category over a window.
class CategorySpend {
  const CategorySpend({
    required this.categoryId,
    required this.name,
    required this.amount,
    required this.count,
    required this.share,
  });

  /// Null for spending with no category on it yet.
  final String? categoryId;

  /// The category's name, or "Uncategorised".
  final String name;
  final double amount;

  /// How many transactions make up [amount].
  final int count;

  /// Fraction of the window's total spending, 0..1.
  final double share;
}

/// Label used for spending that has no category yet. Named so the screen and
/// the tests cannot drift apart on the wording.
const String kUncategorisedLabel = 'Uncategorised';

/// Spending between [from] and [to] grouped by category, largest first.
///
/// [to] is exclusive, so a month is `startOfMonth(d)` to `startOfMonth(next)`
/// and nothing can be counted in two months at once.
List<CategorySpend> spendByCategory(
  Iterable<TransactionModel> transactions,
  Iterable<CategoryModel> categories, {
  required DateTime from,
  required DateTime to,
}) {
  // The categories are already here, so the rules come free rather than being
  // threaded in from the caller and risking a mismatch with the names.
  final rules = PassThroughRules.from(categories);
  final names = {for (final c in categories) c.id: c.name};
  final totals = <String?, double>{};
  final counts = <String?, int>{};
  var overall = 0.0;

  for (final tx in transactions) {
    if (!countsAsSpending(tx, rules: rules)) continue;
    if (tx.timestamp.isBefore(from) || !tx.timestamp.isBefore(to)) continue;
    // A category that has since been deleted is as good as none at all, and
    // showing its raw id would be meaningless.
    final key = names.containsKey(tx.categoryId) ? tx.categoryId : null;
    totals[key] = (totals[key] ?? 0) + tx.amount;
    counts[key] = (counts[key] ?? 0) + 1;
    overall += tx.amount;
  }

  final rows = [
    for (final entry in totals.entries)
      CategorySpend(
        categoryId: entry.key,
        name: entry.key == null ? kUncategorisedLabel : names[entry.key]!,
        amount: entry.value,
        count: counts[entry.key] ?? 0,
        share: overall == 0 ? 0 : entry.value / overall,
      ),
  ]..sort((a, b) => b.amount.compareTo(a.amount));
  return rows;
}

/// Spending with one payee over a window.
class MerchantSpend {
  const MerchantSpend({
    required this.name,
    required this.amount,
    required this.count,
  });

  final String name;
  final double amount;
  final int count;
}

/// The payees the most money went to between [from] and [to], largest first.
///
/// Titles are grouped case-insensitively because the same shop arrives spelled
/// differently depending on which bank reported it — "SWIGGY" from one, "Swiggy
/// Instamart" from another — and the name shown is the first spelling seen.
List<MerchantSpend> topMerchants(
  Iterable<TransactionModel> transactions, {
  required DateTime from,
  required DateTime to,
  int limit = 5,
  PassThroughRules rules = PassThroughRules.none,
}) {
  final totals = <String, double>{};
  final counts = <String, int>{};
  final display = <String, String>{};

  for (final tx in transactions) {
    if (!countsAsSpending(tx, rules: rules)) continue;
    if (tx.timestamp.isBefore(from) || !tx.timestamp.isBefore(to)) continue;
    final name = tx.title.trim();
    if (name.isEmpty) continue;
    final key = name.toLowerCase();
    totals[key] = (totals[key] ?? 0) + tx.amount;
    counts[key] = (counts[key] ?? 0) + 1;
    display[key] ??= name;
  }

  final rows = [
    for (final entry in totals.entries)
      MerchantSpend(
        name: display[entry.key]!,
        amount: entry.value,
        count: counts[entry.key] ?? 0,
      ),
  ]..sort((a, b) => b.amount.compareTo(a.amount));
  return rows.take(limit).toList();
}

/// Everything the top of the My Spending screen needs about one month.
class MonthOverview {
  const MonthOverview({
    required this.month,
    required this.spent,
    required this.earned,
    required this.previousSpent,
    required this.daysElapsed,
    required this.daysInThisMonth,
    required this.awaitingReview,
    required this.transactionCount,
    this.handledIn = 0,
    this.handledOut = 0,
    this.serviceCharges = 0,
  });

  /// First day of the month being reported.
  final DateTime month;
  final double spent;
  final double earned;

  /// The previous month's spending, for the comparison line.
  final double previousSpent;

  /// Days of this month that have happened, counting today. Equal to
  /// [daysInThisMonth] for any month already over.
  final int daysElapsed;
  final int daysInThisMonth;

  /// Captured spending nobody has confirmed yet, so excluded from [spent].
  /// Disclosed on screen rather than quietly dropped.
  final double awaitingReview;

  /// How many payments [spent] is made of.
  final int transactionCount;

  /// Money that arrived this month and only passed through. Not in [earned].
  final double handledIn;

  /// Money that left again the same way. Not in [spent].
  final double handledOut;

  /// What third parties charged this month for handling it.
  ///
  /// A subset of [spent], not an addition to it: a charge is money genuinely
  /// gone, so it belongs in the spending total as well as on its own line.
  final double serviceCharges;

  /// True when there is a pass-through arrangement worth reporting this month.
  bool get hasPassThrough =>
      handledIn > 0 || handledOut > 0 || serviceCharges > 0;

  /// What the handling actually cost, as a percentage of the money that came
  /// in. Null when nothing came in, so there is no base to charge against.
  ///
  /// Measured against the incoming side because that is what a handler is
  /// paid on, and because the outgoing side of one arrangement can span
  /// several legs — a payment in, a bill settled, a withdrawal — which would
  /// count the same money more than once.
  double? get chargeRate =>
      effectiveRate(charged: serviceCharges, handled: handledIn);

  /// What was kept this month.
  double get net => earned - spent;

  /// Change against last month as a fraction: 0.2 means a fifth more went out.
  ///
  /// Null when last month had no spending to compare with — a percentage
  /// against zero is either infinite or meaningless, and "+∞%" helps nobody.
  double? get changeOnLastMonth =>
      previousSpent <= 0 ? null : (spent - previousSpent) / previousSpent;

  /// Average spend per day so far.
  double get dailyAverage => daysElapsed == 0 ? 0 : spent / daysElapsed;

  /// What the month ends at if the rest of it looks like the part so far.
  ///
  /// Deliberately plain arithmetic rather than a model: it is a projection the
  /// user can check in their head, which is the only kind worth showing.
  double get projected => dailyAverage * daysInThisMonth;

  /// Whether the month is still running, which is what makes [projected]
  /// worth showing at all.
  bool get isPartial => daysElapsed < daysInThisMonth;
}

/// The overview for the month containing [now].
///
/// [now] is passed in rather than read from the clock so the figures are
/// reproducible — the same ledger and the same instant always give the same
/// screen, which is what makes this testable at all.
MonthOverview overviewFor(
  Iterable<TransactionModel> transactions, {
  required DateTime now,
  PassThroughRules rules = PassThroughRules.none,
}) {
  final thisMonth = startOfMonth(now);
  final nextMonth = monthBefore(now, -1);
  final lastMonth = monthBefore(now, 1);

  var spent = 0.0, earned = 0.0, previous = 0.0, waiting = 0.0;
  var handledIn = 0.0, handledOut = 0.0, charges = 0.0;
  var count = 0;

  for (final tx in transactions) {
    final inThisMonth =
        !tx.timestamp.isBefore(thisMonth) && tx.timestamp.isBefore(nextMonth);

    if (inThisMonth &&
        isAwaitingReview(tx) &&
        tx.type == 'Expense' &&
        !_isInternal(tx) &&
        !rules.movesThrough(tx.categoryId)) {
      waiting += tx.amount;
    }

    if (inThisMonth && isConfirmed(tx) && rules.movesThrough(tx.categoryId)) {
      if (tx.type == 'Income') handledIn += tx.amount;
      if (tx.type == 'Expense') handledOut += tx.amount;
    }

    if (inThisMonth &&
        isConfirmed(tx) &&
        tx.type == 'Expense' &&
        rules.isCharge(tx.categoryId)) {
      charges += tx.amount;
    }

    if (countsAsSpending(tx, rules: rules)) {
      if (inThisMonth) {
        spent += tx.amount;
        count++;
      } else if (!tx.timestamp.isBefore(lastMonth) &&
          tx.timestamp.isBefore(thisMonth)) {
        previous += tx.amount;
      }
    } else if (countsAsEarning(tx, rules: rules) && inThisMonth) {
      earned += tx.amount;
    }
  }

  final total = daysInMonth(now);
  return MonthOverview(
    month: thisMonth,
    spent: spent,
    earned: earned,
    previousSpent: previous,
    // A month already behind us is fully elapsed; the current one is elapsed
    // up to today, and today counts because money can still be spent in it.
    daysElapsed: now.day.clamp(1, total),
    daysInThisMonth: total,
    awaitingReview: waiting,
    transactionCount: count,
    handledIn: handledIn,
    handledOut: handledOut,
    serviceCharges: charges,
  );
}
