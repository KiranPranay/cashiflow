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
/// Both are marked on the *category*, not on each transaction. Somebody who
/// handles money this way does it repeatedly and already sorts those payments
/// together; asking them to flag a hundred and fifty rows one at a time, and
/// every future row too, would be work for nothing. Marking the category once
/// settles every row that is in it and every row that ever joins it.
library;

import 'package:cashi_flow/domain/models/category_model.dart';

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
