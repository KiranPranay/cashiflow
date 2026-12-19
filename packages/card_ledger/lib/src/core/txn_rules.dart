import 'models.dart';

/// The Type picker on the add/edit form. 'auto' follows the amount's sign.
abstract final class KindChoice {
  static const auto = 'auto';
  static const spend = TxnKind.spend;
  static const refund = TxnKind.refund;
  static const payment = TxnKind.payment;
  static const cashback = TxnKind.cashback;
}

String kindFromAmount(double a) => a < 0 ? TxnKind.refund : TxnKind.spend;

/// What a form entry saves as: its kind, and the amount with the sign that
/// kind needs. An imported row's kind is kept unless the sign contradicts it.
({String kind, double amount}) resolveTxn(String choice, double amount, Txn? existing) {
  switch (choice) {
    case KindChoice.spend:
      return (kind: TxnKind.spend, amount: amount.abs());
    case KindChoice.refund:
      return (kind: TxnKind.refund, amount: -amount.abs());
    case KindChoice.payment:
      return (kind: TxnKind.payment, amount: -amount.abs());
    case KindChoice.cashback:
      return (kind: TxnKind.cashback, amount: amount);
  }
  final k = existing?.kind;
  if (k == null) return (kind: kindFromAmount(amount), amount: amount);
  if (k == TxnKind.cashback) return (kind: TxnKind.cashback, amount: amount);
  if (k == TxnKind.payment) return (kind: amount <= 0 ? TxnKind.payment : TxnKind.spend, amount: amount);
  if (k == TxnKind.refund) return (kind: amount < 0 ? TxnKind.refund : TxnKind.spend, amount: amount);
  return (kind: kindFromAmount(amount), amount: amount);
}

/// Why a form entry cannot be saved, or '' when it can.
String txnFormError({required String date, required double amount, required String choice, required double cashback, Txn? existing}) {
  if (date.isEmpty) return 'Pick a date.';
  if (!amount.isFinite) return 'Enter an amount.';
  final r = resolveTxn(choice, amount, existing);
  if (r.amount == 0 && r.kind != TxnKind.cashback && !(cashback > 0)) {
    return 'A ₹0 entry can’t be saved — enter an amount (negative for a refund), or set Type to “Cashback credit”.';
  }
  return '';
}
