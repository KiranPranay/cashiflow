/// Money that only passes through, and what it costs to move it.
///
/// Some money lands in an account without ever being the account holder's to
/// spend, and leaves again without being a purchase. It is handled on someone
/// else's behalf, or routed through one instrument to reach another. In the
/// ledger those movements are real and the balances must show them. In any
/// summary of how much was spent or earned they are noise, and loud noise: a
/// single arrangement running a lakh through an account each month will bury
/// every genuine figure on the screen.
///
/// The ledger here carried 131 outgoing and 18 incoming rows of exactly this
/// kind. Because each was typed as an ordinary expense or income, every total
/// the app reported counted them, and one month's "spending" was inflated by
/// about ₹1.19 lakh of money that was never spent.
///
/// Two ideas fix that, and they are deliberately separate:
///
///  - **Pass-through.** The money itself. It moves a balance and nothing else.
///    Excluded from spending and from income, never from a balance.
///  - **Service charge.** What a third party charges for handling it, as a
///    fee, commission or convenience charge. This is a genuine cost — it
///    leaves and does not return — so it stays inside spending. It is reported
///    separately as well, because the cost of an arrangement is worth seeing
///    on its own rather than scattered through a category list.
///
/// A charge arrives in one of two shapes, and the difference matters:
///
///  - **Billed separately.** The money goes out and comes back in full, and
///    the fee is paid as its own payment. That payment is spending like any
///    other, and it is counted as such.
///  - **Deducted first.** The money comes back already short. There is no
///    payment to record anywhere: the cost shows up only as the gap between
///    what went out and what returned. It is just as real — the balances feel
///    it — but it can never appear in a spending total, because nothing was
///    ever spent. [HandlingGroup] is what makes it visible.
///
/// Arrangements are reported one by one rather than pooled. Somebody who
/// moves money this way tends to have several routes running at once, each
/// with a different counterparty and a different rate; a single combined
/// figure would describe none of them.
///
/// Both are marked on the *category*, not on each transaction. Somebody who
/// handles money this way does it repeatedly and already sorts those payments
/// together; asking them to flag a hundred and fifty rows one at a time, and
/// every future row too, would be work for nothing. Marking the category once
/// settles every row that is in it and every row that ever joins it.
library;

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// Which categories hold money that passes through, and which hold the fees
/// charged for moving it.
///
/// Held as ids rather than as the categories themselves so the test is a set
/// lookup per transaction — these functions run over the whole ledger.
class PassThroughRules {
  const PassThroughRules({
    this.passThrough = const <String>{},
    this.serviceCharge = const <String>{},
  });

  /// Reads the rules off the category list.
  factory PassThroughRules.from(Iterable<CategoryModel> categories) {
    final through = <String>{};
    final charges = <String>{};
    for (final c in categories) {
      if (c.isPassThrough) through.add(c.id);
      if (c.isServiceCharge) charges.add(c.id);
    }
    return PassThroughRules(passThrough: through, serviceCharge: charges);
  }

  /// Nobody has marked anything, which is the case for most ledgers and must
  /// stay the case until somebody says otherwise. Every total then behaves
  /// exactly as it did before this idea existed.
  static const PassThroughRules none = PassThroughRules();

  /// Categories whose money is not the user's to spend or earn.
  final Set<String> passThrough;

  /// Categories holding fees charged for handling that money.
  final Set<String> serviceCharge;

  /// True when nothing is marked, so the caller can skip the work entirely.
  bool get isEmpty => passThrough.isEmpty && serviceCharge.isEmpty;

  /// True when this transaction's category says the money only passed through.
  ///
  /// A category marked both ways counts as a charge, not as pass-through: a
  /// fee is the one part of the arrangement that is really gone, and treating
  /// it as pass-through would hide the only figure worth watching.
  bool movesThrough(String? categoryId) =>
      categoryId != null &&
      passThrough.contains(categoryId) &&
      !serviceCharge.contains(categoryId);

  /// True when this transaction's category says it is a fee for handling money.
  bool isCharge(String? categoryId) =>
      categoryId != null && serviceCharge.contains(categoryId);
}

/// The agreed rate, as a percentage, or null when there is no usable figure.
///
/// Zero is rejected along with the negatives: a zero-rate arrangement has no
/// charge to track, and storing it would only put an empty line on the screen.
/// The ceiling is loose on purpose — some charges really are steep, and the
/// app is in no position to tell somebody their own fee is wrong.
double? validServiceChargeRate(double? percent) =>
    (percent == null || percent <= 0 || percent > 100) ? null : percent;

/// What [percent] of [amount] comes to, rounded to the paisa.
double serviceChargeOn(double amount, double percent) =>
    (amount * percent / 100 * 100).roundToDouble() / 100;

/// The rate [charged] works out to against [handled], as a percentage.
///
/// Null when nothing was handled, because a rate on nothing is not a number.
double? effectiveRate({required double charged, required double handled}) =>
    handled <= 0 ? null : charged / handled * 100;

/// The name an arrangement is reported under when none was given.
const String kUnnamedArrangement = 'Money you handled';

/// One arrangement over a window: what moved through it, and what it cost.
class HandlingGroup {
  const HandlingGroup({
    required this.name,
    required this.handledIn,
    required this.handledOut,
    required this.chargedSeparately,
    this.expectedRate,
  });

  /// What the user calls this route.
  final String name;

  /// Money that arrived through it.
  final double handledIn;

  /// Money that left through it.
  final double handledOut;

  /// Fees billed as payments of their own. Zero when the fee is deducted
  /// before the money comes back.
  final double chargedSeparately;

  /// The rate agreed for this arrangement, as a percentage, when known.
  final double? expectedRate;

  /// The sum that actually moved.
  ///
  /// The larger of the two sides, because whichever side has not had a fee
  /// taken out of it is the gross. When the fee is billed separately both
  /// sides are gross and this is simply the round trip; when it is deducted
  /// first, the outgoing side is the only honest base for a rate.
  double get gross => handledIn > handledOut ? handledIn : handledOut;

  /// What went out and has not come back. Negative means more returned than
  /// left, which happens when a cycle started before the window did.
  double get keptBack => handledOut - handledIn;

  /// True when the fee was never a payment, so the only trace of it is the
  /// gap between the two sides.
  bool get feeWasDeducted => chargedSeparately <= 0 && keptBack > 0;

  /// What the arrangement cost over the window.
  ///
  /// A separately billed fee is known exactly, so it is used as it stands.
  /// Where the fee was deducted the agreed rate is preferred to the gap,
  /// because a cycle that has not finished leaves money outstanding that is
  /// owed back rather than spent — reading that gap as a cost would report a
  /// loan to somebody else as money burned.
  double get cost {
    if (chargedSeparately > 0) return chargedSeparately;
    final rate = expectedRate;
    if (rate != null) return gross * rate / 100;
    return keptBack > 0 ? keptBack : 0;
  }

  /// Money that went out, is not explained by the fee, and has not returned.
  ///
  /// Nearly always a cycle still running rather than anything wrong, which is
  /// exactly why it is named instead of being folded into the cost.
  double get stillToComeBack {
    final owed = keptBack - cost;
    return owed > 0 ? owed : 0;
  }

  /// What [cost] works out at against [gross], as a percentage.
  double? get rate => effectiveRate(charged: cost, handled: gross);

  /// True when there is anything here worth putting on a screen.
  bool get hasActivity => handledIn > 0 || handledOut > 0 || cost > 0;
}

/// Every arrangement with activity between [from] and [to], busiest first.
///
/// [to] is exclusive, matching the rest of the month arithmetic, so nothing
/// can be counted in two windows at once.
///
/// [fallbackRate] stands in for an arrangement that names no rate of its own.
List<HandlingGroup> handlingBetween(
  Iterable<TransactionModel> transactions,
  Iterable<CategoryModel> categories, {
  required DateTime from,
  required DateTime to,
  double? fallbackRate,
}) {
  // Category id -> the arrangement it belongs to, for the two kinds of row.
  final groupOf = <String, String>{};
  final rates = <String, double?>{};
  for (final c in categories) {
    if (!c.isPassThrough && !c.isServiceCharge) continue;
    final name = c.handlingGroup?.trim();
    final group = (name == null || name.isEmpty) ? kUnnamedArrangement : name;
    groupOf[c.id] = group;
    // The rate lives on whichever category of the arrangement carries one;
    // the charges category is the natural home, but any of them will do.
    rates[group] ??= validServiceChargeRate(c.expectedRate);
  }
  if (groupOf.isEmpty) return const [];

  final rules = PassThroughRules.from(categories);
  final into = <String, double>{};
  final outOf = <String, double>{};
  final charged = <String, double>{};

  for (final tx in transactions) {
    final group = groupOf[tx.categoryId];
    if (group == null) continue;
    if (!isConfirmed(tx)) continue;
    if (tx.timestamp.isBefore(from) || !tx.timestamp.isBefore(to)) continue;

    if (rules.isCharge(tx.categoryId)) {
      // Only an expense is a charge paid. A transfer filed here is a payment
      // that landed in the wrong category, and counting it would invent a cost.
      if (tx.type == 'Expense') {
        charged[group] = (charged[group] ?? 0) + tx.amount;
      }
      continue;
    }
    if (tx.type == 'Income') into[group] = (into[group] ?? 0) + tx.amount;
    if (tx.type == 'Expense') outOf[group] = (outOf[group] ?? 0) + tx.amount;
  }

  final rows = [
    for (final group in {...into.keys, ...outOf.keys, ...charged.keys})
      HandlingGroup(
        name: group,
        handledIn: into[group] ?? 0,
        handledOut: outOf[group] ?? 0,
        chargedSeparately: charged[group] ?? 0,
        expectedRate: rates[group] ?? validServiceChargeRate(fallbackRate),
      ),
  ].where((g) => g.hasActivity).toList()
    ..sort((a, b) => b.gross.compareTo(a.gross));
  return rows;
}
