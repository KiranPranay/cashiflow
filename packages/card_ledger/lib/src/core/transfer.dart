import 'format.dart';

/// Card → bank transfer charges.
///
/// A transfer service takes its charge OUT of what you transact:
///     charge   = gross × rate + fixed        (+ 18% GST on that charge)
///     credited = gross − charge
/// Working back from what must reach the bank:
///     gross = (net + fixed·k) / (1 − rate·k),  k = 1 + GST
class TransferResult {
  const TransferResult.fail(this.why)
      : ok = false,
        gross = 0,
        fee = 0,
        gstAmt = 0,
        charges = 0,
        net = 0,
        effPct = 0;
  const TransferResult({
    required this.gross,
    required this.fee,
    required this.gstAmt,
    required this.charges,
    required this.net,
    required this.effPct,
  })  : ok = true,
        why = '';

  final bool ok;
  final String why;

  /// What you transact (and what goes on the card bill).
  final double gross;
  final double fee;
  final double gstAmt;
  final double charges;

  /// What reaches the bank.
  final double net;

  /// Charges as a share of what you receive.
  final double effPct;
}

/// [toBank] = true: [amount] is what must reach the bank; false: what you transact.
TransferResult transferMath({
  required double amount,
  required double ratePct,
  double flat = 0,
  bool gst = false,
  bool toBank = true,
}) {
  final rate = (ratePct.isFinite && ratePct > 0 ? ratePct : 0) / 100;
  final fixed = flat.isFinite && flat > 0 ? flat : 0.0;
  final k = gst ? 1.18 : 1.0;
  if (!amount.isFinite || amount <= 0) return const TransferResult.fail('Enter an amount.');
  double gross;
  if (!toBank) {
    gross = amount;
  } else {
    final denom = 1 - rate * k;
    if (denom <= 0) {
      return TransferResult.fail('A charge of ${fmtPct(rate * k * 100)} leaves nothing to credit, whatever the amount.');
    }
    gross = (amount + fixed * k) / denom;
  }
  final fee = gross * rate + fixed;
  final gstAmt = fee * (k - 1);
  final charges = fee + gstAmt;
  final net = gross - charges;
  if (net <= 0) {
    return const TransferResult.fail('The charges come to more than the transaction — nothing would reach your bank.');
  }
  return TransferResult(gross: gross, fee: fee, gstAmt: gstAmt, charges: charges, net: net, effPct: charges / net * 100);
}

/// Rounding UP can only put a little more in the bank, never less.
double roundUpTo(double v, double step) => (v / step - 1e-9).ceil() * step;
