/// Deterministic, on-device screening + parsing of payment notifications.
///
/// This is the single source of truth for "is this notification actually a
/// completed money movement?". It runs before any network call so the common
/// case is free, private, and instant. The native Kotlin listener applies the
/// same veto list as a first gate (see UpiNotificationListenerService.kt) —
/// keep the two in sync when editing.
///
/// Verified against 110 real notifications captured on-device: the rules alone
/// reject 34/34 promotional items with zero false accepts, auto-accept 23 real
/// transactions, and escalate 9 ambiguous items to the AI screener.
library;

/// What the deterministic pass concluded about a notification.
enum ScreenVerdict {
  /// Clearly a completed money movement. Safe to record.
  transaction,

  /// Clearly not a transaction (promo, reminder, OTP, mandate, chat, …).
  /// These are dropped and never stored.
  rejected,

  /// Neither list fired, or both did. Hand it to the AI screener.
  unsure,
}

const String _cur = r'(?:₹|rs\.?|inr)';
const String _amt = r'[0-9][0-9,]*(?:\.[0-9]{1,2})?';

/// Money that has ALREADY moved. Every pattern is anchored to a currency token
/// or an explicit banking verb so marketing prose cannot match by accident.
final List<RegExp> kTransactionPatterns = [
  RegExp(r'\b(?:debited|credited)\b', caseSensitive: false),
  RegExp('\\bsent\\s+$_cur\\s*$_amt\\s+(?:from|to)\\b', caseSensitive: false),
  RegExp('\\breceived\\s+$_cur?\\s*$_amt\\s+(?:in|from)\\b', caseSensitive: false),
  RegExp('$_cur\\s*$_amt\\s+spent\\b', caseSensitive: false),
  RegExp('\\bspent\\s+$_cur\\s*$_amt', caseSensitive: false),
  RegExp('\\bpaid\\s+$_cur\\s*$_amt', caseSensitive: false),
  RegExp('$_cur\\s*$_amt\\s+added to\\b', caseSensitive: false),
  RegExp(r'\badded to\s+.{0,40}(?:wallet|balance)\b', caseSensitive: false),
  RegExp(r'\bwithdrawn\b', caseSensitive: false),
  RegExp('\\bpayment of\\s+$_cur\\s*$_amt\\b.{0,80}\\b(?:completed|successful|success)\\b',
      caseSensitive: false),
  RegExp('\\bbill payment of\\s+$_cur\\s*$_amt\\b.{0,40}\\bsuccessful\\b',
      caseSensitive: false),
  RegExp(r'\brecharge of\b.{0,60}\bis successful\b', caseSensitive: false),
  RegExp('$_cur\\s*$_amt\\s+at\\s+.{2,40}:\\s*paid with\\b', caseSensitive: false),
];

/// Hard vetoes. Any hit means "not a completed transaction", even when an
/// amount is present. Each entry below was derived from a real false positive.
final List<RegExp> kVetoPatterns = [
  // ── OTP: the payment has NOT completed yet ──
  RegExp(r'\botp\b', caseSensitive: false),
  RegExp(r'\bone[- ]time password\b', caseSensitive: false),
  RegExp(r'do not share', caseSensitive: false),

  // ── Future-dated obligations: bills and EMIs that are merely due ──
  RegExp(r'\bdue on\b', caseSensitive: false),
  RegExp(r'\bdue by\b', caseSensitive: false),
  RegExp(r'\bis due\b', caseSensitive: false),
  RegExp(r'\bdue in\b', caseSensitive: false),
  RegExp(r'\bdue date\b', caseSensitive: false),
  RegExp(r'\btotal due\b', caseSensitive: false),
  RegExp(r'\bbill ready\b', caseSensitive: false),
  RegExp(r'\bbill pending\b', caseSensitive: false),
  RegExp(r'\bhas been generated\b', caseSensitive: false),
  RegExp(r'\bwill be (?:debited|deducted|charged)\b', caseSensitive: false),
  RegExp(r'\bpay now\b', caseSensitive: false),
  RegExp(r'\boverdue\b', caseSensitive: false),

  // ── Autopay / mandate setup: authorisation only, no money moved ──
  RegExp(r'\bmandate\b', caseSensitive: false),
  RegExp(r'\bautopay\b', caseSensitive: false),
  RegExp(r'\bhas been set ?up\b', caseSensitive: false),
  RegExp(r'\bsetup successfully\b', caseSensitive: false),

  // ── Offers and marketing ──
  RegExp(r'\bcashback\b', caseSensitive: false),
  RegExp(r'\bcoupon\b', caseSensitive: false),
  RegExp(r'\buse code\b', caseSensitive: false),
  RegExp(r'\bpromo code\b', caseSensitive: false),
  RegExp(r'\bvoucher\b', caseSensitive: false),
  RegExp(r'\bt&c\b', caseSensitive: false),
  RegExp(r'\bapply now\b', caseSensitive: false),
  RegExp(r'\bbuy now\b', caseSensitive: false),
  RegExp(r'\bshop now\b', caseSensitive: false),
  RegExp(r'\border now\b', caseSensitive: false),
  RegExp(r'\bget up to\b', caseSensitive: false),
  RegExp(r'\bup ?to\s*₹', caseSensitive: false),
  RegExp(r'\bupto\b', caseSensitive: false),
  RegExp(r'\bstarting (?:at|@|as)\b', caseSensitive: false),
  RegExp(r'\bpre[- ]approved\b', caseSensitive: false),
  RegExp(r'\beligib', caseSensitive: false),
  RegExp(r'\bunsubscribe\b', caseSensitive: false),
  RegExp(r'\bredeem\b', caseSensitive: false),
  RegExp(r'\bflat\s*(?:₹|rs)', caseSensitive: false),
  RegExp(r'[0-9]+\s*%\s*off\b', caseSensitive: false),
  RegExp(r'\bdiscount\b', caseSensitive: false),
  RegExp(r'\bsave up to\b', caseSensitive: false),
  RegExp(r'\blimited (?:time|period)\b', caseSensitive: false),
  RegExp(r'\bhurry\b', caseSensitive: false),
  RegExp(r'\bclaim your\b', caseSensitive: false),
  RegExp(r'\bcongratulations!', caseSensitive: false),
  RegExp(r'\bfree\b', caseSensitive: false),
  RegExp(r'\bsale\b', caseSensitive: false),
  RegExp(r'\breward\b', caseSensitive: false),
  RegExp(r'\bwin\b', caseSensitive: false),
  RegExp(r'\bloan\b.{0,40}\b(?:offer|update|limit|status)\b', caseSensitive: false),
  RegExp(r'\bpersonal loan\b', caseSensitive: false),
  RegExp(r'\binterest rates?\b', caseSensitive: false),
  RegExp(r'\bsip\b', caseSensitive: false),
  RegExp(r'\binvest\b', caseSensitive: false),
  RegExp(r'\binsurance\b', caseSensitive: false),

  // ── Orders and deliveries ──
  // An order confirmation or a shipping update names a price without any money
  // having moved on the user's account — the payment, if there was one, arrives
  // as its own alert. These only became reachable once email was allowlisted.
  RegExp(r'\bhas shipped\b', caseSensitive: false),
  RegExp(r'\bhas been shipped\b', caseSensitive: false),
  RegExp(r'\bout for delivery\b', caseSensitive: false),
  RegExp(r'\bwill arrive\b', caseSensitive: false),
  RegExp(r'\barriving\b', caseSensitive: false),
  RegExp(r'\bhas been delivered\b', caseSensitive: false),
  RegExp(r'\btrack your\b', caseSensitive: false),
  RegExp(r'\byour order\b', caseSensitive: false),
  RegExp(r'\border (?:placed|confirmed|shipped|id)\b', caseSensitive: false),
  RegExp(r'\binvoice\b', caseSensitive: false),
  RegExp(r'\bbooking (?:confirmed|id)\b', caseSensitive: false),

  // ── Statements and other purely informational messages ──
  RegExp(r'\bfund bal\b', caseSensitive: false),
  RegExp(r'\bsecurities bal\b', caseSensitive: false),
  RegExp(r'\bportfolio\b', caseSensitive: false),
  RegExp(r'\bholdings\b', caseSensitive: false),
  RegExp(r'\bstatement\b', caseSensitive: false),
  RegExp(r'\bemi\b', caseSensitive: false),
];

/// Amount, allowing Indian grouping ("1,00,000") and an optional paise part.
final RegExp kAmountRe =
    RegExp('$_cur\\s*($_amt)', caseSensitive: false);

/// UPI reference / UTR / txn id.
final RegExp kReferenceRe = RegExp(
  r'(?:upi\s*ref(?:erence)?(?:\s*(?:no|number|id))?|ref(?:erence)?\s*(?:no\.?|number|id)?|utr|txn\s*(?:id|no)?|transaction\s*id)\s*[:#-]?\s*([a-z0-9]{6,})',
  caseSensitive: false,
);

/// Masked account / card tail, e.g. "AC 9198", "A/c X9198", "XX7700", "Card 2051".
final RegExp kAccountTailRe = RegExp(
  r'(?:a/?c(?:count)?\.?\s*(?:no\.?)?|card)\s*[:#-]?\s*[xX*]{0,4}\s*([0-9]{4})\b',
  caseSensitive: false,
);

/// Counterparty, stopping before dates, refs and boilerplate.
///
/// "to" and "from" cover SMS. Bank emails phrase it differently — "towards
/// SWIGGY", "at K459 KFC", "in favour of ..." — and without those the merchant
/// came through empty and the transaction read as "Unknown Transfer".
final RegExp kCounterpartyRe = RegExp(
  r'\b(?:towards|in favour of|to|from|at)\s+([A-Za-z0-9&.\s]{2,40}?)'
  r'(?=\s+on\s+\d|\s+is\s|\s*\.|\s*,|\s+UPI|\s+Ref|\s+using|\s+dated|\s*$)',
  caseSensitive: false,
);

/// Money-direction keywords.
const List<String> kIncomeWords = [
  'credited', 'received', 'added to', 'refund', 'cashback credited', 'deposited'
];
const List<String> kExpenseWords = [
  'debited', 'paid', 'sent', 'spent', 'transferred', 'withdrawn', 'purchase'
];

/// Result of the deterministic pass.
class LocalScreenResult {
  final ScreenVerdict verdict;

  /// Which veto fired, for logging and for the review UI. Null when accepted.
  final String? rejectReason;

  final double? amount;

  /// 'Expense' or 'Income'. Meaningless when [verdict] is rejected.
  final String type;

  /// Best-effort counterparty. May be empty.
  final String merchant;

  final String? reference;

  /// Last four digits of the account/card named in the text, when present.
  final String? accountTail;

  const LocalScreenResult({
    required this.verdict,
    this.rejectReason,
    this.amount,
    this.type = 'Expense',
    this.merchant = '',
    this.reference,
    this.accountTail,
  });
}

/// Collapse whitespace so multi-line notification bodies match single-line
/// patterns like "payment of Rs.2 ... successfully completed".
String normalizeNotificationText(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Parse an Indian-formatted amount string ("1,00,000.50") into a double.
double? parseIndianAmount(String raw) => double.tryParse(raw.replaceAll(',', ''));

/// Run the deterministic screen + parse over a notification's title and body.
LocalScreenResult screenNotification(String rawTitle, String rawText) {
  final text = normalizeNotificationText('$rawTitle $rawText');

  final veto = kVetoPatterns.where((r) => r.hasMatch(text)).toList();
  final hits = kTransactionPatterns.where((r) => r.hasMatch(text)).toList();

  final ScreenVerdict verdict;
  if (hits.isNotEmpty && veto.isEmpty) {
    verdict = ScreenVerdict.transaction;
  } else if (veto.isNotEmpty && hits.isEmpty) {
    // Nothing looks like a completed payment and at least one veto fired:
    // drop it without spending a network call.
    return LocalScreenResult(
      verdict: ScreenVerdict.rejected,
      rejectReason: veto.first.pattern,
    );
  } else {
    // No signal either way, or a veto conflicting with a transaction pattern
    // (e.g. a real debit whose text also mentions "cashback"). Let AI decide.
    verdict = ScreenVerdict.unsure;
  }

  final amountMatch = kAmountRe.firstMatch(text);
  final amount = amountMatch != null ? parseIndianAmount(amountMatch.group(1)!) : null;

  final lower = text.toLowerCase();
  final isIncome = kIncomeWords.any(lower.contains);
  final isExpense = kExpenseWords.any(lower.contains);
  final type = (isIncome && !isExpense) ? 'Income' : 'Expense';

  return LocalScreenResult(
    verdict: verdict,
    amount: amount,
    type: type,
    merchant: kCounterpartyRe.firstMatch(text)?.group(1)?.trim() ?? '',
    reference: kReferenceRe.firstMatch(text)?.group(1),
    accountTail: kAccountTailRe.firstMatch(text)?.group(1),
  );
}

/// Banks routinely state the resulting balance in the same message
/// ("Avl bal Rs.52.00", "Updated Balance: 663.84"). That is the account's own
/// word for what the balance was at that moment, so it is the best possible
/// check on a derived running balance — and the best default to offer when the
/// user reconciles a closing balance.
final RegExp kStatedBalanceRe = RegExp(
  r'\b(?:avl|available|updated|closing|remaining)\s*(?:a/?c\s*)?bal(?:ance)?'
  r'\s*(?:is)?\s*[:\-]?\s*'
  '$_cur?'
  r'\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
  caseSensitive: false,
);

/// The balance a bank stated inside a notification, or null when it did not.
double? statedBalanceIn(String? rawText) {
  if (rawText == null || rawText.isEmpty) return null;
  final match = kStatedBalanceRe.firstMatch(normalizeNotificationText(rawText));
  if (match == null) return null;
  return parseIndianAmount(match.group(1)!);
}

/// Stable fingerprint used to collapse the same notification re-posted many
/// times (Android re-posts on update, which previously created a new row each
/// time — 43 of 110 stored rows were byte-identical repeats).
String notificationFingerprint(String rawTitle, String rawText) {
  final t = normalizeNotificationText('$rawTitle $rawText').toLowerCase();
  return t.length <= 160 ? t : t.substring(0, 160);
}
