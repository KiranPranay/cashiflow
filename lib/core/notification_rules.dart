/// Deterministic, on-device screening + parsing of payment notifications.
///
/// This is the single source of truth for "is this notification actually a
/// completed money movement?". It runs before any network call so the common
/// case is free, private, and instant. The native Kotlin listener applies the
/// same veto list as a first gate (see UpiNotificationListenerService.kt) —
/// keep the two in sync when editing.
///
/// Verified against 81 hand-labelled notifications captured on-device: the
/// rules reject 41 of 49 promotional items outright with zero false accepts,
/// accept 29 of 32 real payments outright, and hard-reject none of them. The
/// remainder are left undecided, which stores them in the review inbox — seen
/// by the user, but not counted until confirmed.
library;

/// What the deterministic pass concluded about a notification.
enum ScreenVerdict {
  /// Clearly a completed money movement. Safe to record and to count.
  transaction,

  /// Clearly not a transaction (promo, reminder, OTP, mandate, chat, …).
  /// These are dropped and never stored.
  rejected,

  /// Neither list fired, or both did — a promo borrowing banking words, or a
  /// real debit whose text also mentions an offer. These are stored but always
  /// land in the review inbox, so they are visible without being counted until
  /// the user says what they are.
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

  // Money landing ON a credit card: a bill payment reduces what is owed, so it
  // is income to the card. Banks phrase it "received towards your card", which
  // the "received ... from" pattern above never matched, so these arrived as
  // undecided and were filed as card spends.
  RegExp('\\bpayment of\\s+$_cur\\s*$_amt\\b.{0,80}\\b(?:received|credited)\\b',
      caseSensitive: false),

  // Cashback that has actually landed. Cashback merely offered is vetoed
  // below; the two were previously lumped together and both thrown away,
  // which lost every real cashback credit.
  RegExp(r'\bcashback\b.{0,40}\b(?:earned|credited|received|added)\b',
      caseSensitive: false),
  RegExp(r'\b(?:earned|credited|received)\b.{0,20}\bcashback\b',
      caseSensitive: false),
];

/// Vetoes that settle the question. Each of these says the money has *not*
/// moved — not that the message looks like marketing, but that it describes an
/// authorisation, an obligation, or an attempt that failed.
///
/// Kept apart from the rest because nothing may argue with them. An on-device
/// model is allowed a second opinion on a notification the softer vetoes threw
/// away (see [isHardVeto]); it is not allowed one here, where the text itself
/// says no payment happened.
final List<RegExp> kHardVetoPatterns = [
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
  //
  // The word alone is not enough to veto on: an Auto-Pay that has already run
  // says so in the same breath ("Auto-Pay of Rs.199 debited via UPI"). Only
  // the setup, the schedule and the failure notices are vetoed, and the spelt
  // variant is matched too — "autopay" never matched the hyphenated "Auto-Pay"
  // that banks and UPI apps actually send.
  RegExp(r'\bmandate\b', caseSensitive: false),
  RegExp(
      r'\bauto[- ]?pay\b.{0,60}\b(?:set ?up|scheduled|enabled|activated'
      r'|registered|created|cancelled|paused)\b',
      caseSensitive: false),
  RegExp(r'\b(?:set ?up|scheduled|enable|enabled|activate|activated)\b'
      r'.{0,40}\bauto[- ]?pay\b', caseSensitive: false),
  RegExp(r'\bhas been set ?up\b', caseSensitive: false),
  RegExp(r'\bsetup successfully\b', caseSensitive: false),

  // ── Payments that did not go through ──
  // No money moved, but the text still carries the amount and often the word
  // "debited" ("could not be debited"), so without these a failed Auto-Pay or
  // a declined card swipe was stored as a real spend.
  RegExp(r'\bfailed\b', caseSensitive: false),
  RegExp(r'\bunsuccessful\b', caseSensitive: false),
  RegExp(r'\bdeclined\b', caseSensitive: false),
  RegExp(r'\b(?:could|couldn)\S*\s*(?:not\s*)?be\s+'
      r'(?:debited|processed|completed|charged|collected)\b',
      caseSensitive: false),
  RegExp(r'\binsufficient (?:balance|funds)\b', caseSensitive: false),
  RegExp(r'\bwill be attempted\b', caseSensitive: false),
];

/// Vetoes that describe what a message is *about*: an advert, an order update,
/// a statement, a sales pitch. Each was derived from a real false positive and
/// each is right nearly always — but a genuine payment can be phrased in these
/// words too ("Your a/c was charged Rs.499. Invoice attached."), and when no
/// accept pattern fires that payment is thrown away.
///
/// So these are the ones a reasoning model on the device is allowed to appeal
/// against, and only as far as the review inbox.
final List<RegExp> kSoftVetoPatterns = [
  // ── Offers and marketing ──
  // Cashback being dangled, not cashback received. The accept patterns above
  // take the ones that landed.
  RegExp(r'\bcashback\s+up ?to\b', caseSensitive: false),
  RegExp(
      r'\bcashback\b.{0,40}\b(?:awaits|is here|offer|on every|on your next'
      r'|guaranteed|assured)\b',
      caseSensitive: false),
  RegExp(r'\b(?:earn|get|win|unlock|avail|claim|enjoy)\b.{0,30}\bcashback\b',
      caseSensitive: false),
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

  // ── EMI being offered or merely scheduled ──
  // A real EMI instalment is a debit like any other and must be recorded; the
  // blanket "emi" veto threw away every one of them. Reminders are already
  // covered by the due-date vetoes above, so only the sales pitch is left.
  RegExp(r'\bconvert\b.{0,40}\bto emi\b', caseSensitive: false),
  RegExp(r'\bno[- ]cost emi\b', caseSensitive: false),
  RegExp(r'\bemi\b.{0,30}\b(?:option|offer|plan|plans|tenure|available)\b',
      caseSensitive: false),
  RegExp(r'\b(?:avail|choose|select|convert)\b.{0,20}\bemi\b',
      caseSensitive: false),
];

/// Every veto, hard ones first. This is the list the screen applies and the
/// list the native Kotlin gate mirrors, in this order.
final List<RegExp> kVetoPatterns = [
  ...kHardVetoPatterns,
  ...kSoftVetoPatterns,
];

/// Whether [rejectReason] — the pattern source [LocalScreenResult] reports —
/// names a veto that cannot be appealed.
///
/// Hard vetoes come first in [kVetoPatterns] and the screen reports the first
/// one that matched, so a soft reason means no hard veto fired at all.
bool isHardVeto(String? rejectReason) =>
    rejectReason != null &&
    kHardVetoPatterns.any((r) => r.pattern == rejectReason);

/// Amount, allowing Indian grouping ("1,00,000") and an optional paise part.
final RegExp kAmountRe =
    RegExp('$_cur\\s*($_amt)', caseSensitive: false);

/// Figures that state a position rather than a movement.
///
/// Banks volunteer the resulting balance and the remaining credit in the same
/// message as the payment, and a card alert sometimes leads with the limit.
/// Taking the first currency figure in the text therefore recorded a
/// ₹22,009.91 spend out of "your available credit limit is INR 22,009.91".
final List<RegExp> kPositionSpans = [
  kStatedBalanceRe,
  RegExp(
      r'\b(?:available|avl|total|current|remaining|unutilised|unutilized)\s*'
      r'(?:credit\s*)?limit\s*(?:is|:)?\s*[:\-]?\s*'
      '$_cur?'
      '\\s*$_amt',
      caseSensitive: false),
  RegExp('\\bcredit limit\\s*(?:is|of|:)?\\s*[:\\-]?\\s*$_cur?\\s*$_amt',
      caseSensitive: false),
];

/// The amount that actually moved: the first currency figure in [text] that is
/// not part of a stated balance or limit. Null when every figure is a position,
/// which is what a balance-only alert is.
double? movedAmountIn(String text) {
  final spans = <(int, int)>[];
  for (final re in kPositionSpans) {
    for (final m in re.allMatches(text)) {
      spans.add((m.start, m.end));
    }
  }
  for (final m in kAmountRe.allMatches(text)) {
    final stated = spans.any((s) => m.start >= s.$1 && m.start < s.$2);
    if (stated) continue;
    return parseIndianAmount(m.group(1)!);
  }
  return null;
}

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

/// Who sent the money, when the message names them before the verb instead of
/// after it: "PCHINNI has sent ₹150 to your bank account Axis Bank-7700".
///
/// [kCounterpartyRe] reads the name that follows "to", "from" or "at", and in
/// a sentence shaped like this one there is nothing after "to" but my own
/// account, so the payment arrived titled "Unknown Transfer" with the sender's
/// name sitting in the text unread.
///
/// "has" is required rather than optional. Without it "You have sent Rs.500
/// from your account to Ramesh" yields a sender of "You have", and nobody
/// writes "You has sent".
final RegExp kSenderRe = RegExp(
  r'\b([A-Za-z][A-Za-z0-9&.]{1,30}(?:\s+[A-Za-z0-9&.]{1,20}){0,3})'
  r'\s+has\s+(?:sent|paid|transferred|credited)\b',
  caseSensitive: false,
);

/// Money-direction keywords.
const List<String> kIncomeWords = [
  'credited', 'received', 'added to', 'refund', 'refunded', 'reversed',
  'cashback', 'deposited'
];
const List<String> kExpenseWords = [
  'debited', 'paid', 'sent', 'spent', 'transferred', 'withdrawn', 'purchase'
];

/// Whose account the money ended up in, which settles the direction when the
/// words above do not.
///
/// A real message: "Money received : PCHINNI has sent ₹150 to your bank
/// account Axis Bank-7700". That is "received" and "sent" in one breath, so
/// both lists fire, and a tie used to fall to Expense — ₹150 arriving from my
/// father was recorded as ₹150 going out of the same account, a ₹300 error on
/// one small payment.
///
/// What settles it is not the verb but the possessive. Money sent *to your*
/// account came in, whoever sent it and whatever verb carried it; money taken
/// *from your* account went out.
///
/// A moving verb is required in front of the phrase, within the same sentence,
/// because "to your account" on its own attaches to things that are not
/// destinations — "Rs 299 debited for a subscription linked to your account"
/// is money leaving, and reading its tail as an arrival would be worse than
/// the tie it replaced.
final RegExp kIntoYourAccountRe = RegExp(
  r'\b(?:sent|credited|transferred|added|deposited|remitted|received)\b'
  r'[^.]{0,60}?\b(?:to|in|into)\s+your\s+(?:bank\s+)?'
  r'(?:a/?c|acc(?:oun)?t|wallet|card)\b',
  caseSensitive: false,
);

/// The other direction: money leaving an account named as the reader's own.
final RegExp kOutOfYourAccountRe = RegExp(
  r'\b(?:debited|deducted|withdrawn|sent|paid|transferred|spent)\b'
  r'[^.]{0,60}?\bfrom\s+your\s+(?:bank\s+)?'
  r'(?:a/?c|acc(?:oun)?t|wallet|card)\b',
  caseSensitive: false,
);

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
  String? rejectReason;
  if (hits.isNotEmpty && veto.isEmpty) {
    verdict = ScreenVerdict.transaction;
  } else if (veto.isNotEmpty && hits.isEmpty) {
    // Nothing looks like a completed payment and at least one veto fired.
    verdict = ScreenVerdict.rejected;
    rejectReason = veto.first.pattern;
  } else {
    // No signal either way, or a veto conflicting with a transaction pattern
    // (e.g. a real debit whose text also mentions "cashback").
    verdict = ScreenVerdict.unsure;
  }

  // The fields are read even out of a rejection. A soft veto is appealable (see
  // [isHardVeto]), and an appeal that wins has to have something to record —
  // this used to return the verdict alone, so a capture brought back arrived
  // with no amount and was skipped as unparseable.
  final amount = movedAmountIn(text);

  final lower = text.toLowerCase();
  final isIncome = kIncomeWords.any(lower.contains);
  final isExpense = kExpenseWords.any(lower.contains);
  // Where the money came to rest beats which verb moved it. Only one side can
  // win; a message naming both reverts to the keywords. See
  // [kIntoYourAccountRe].
  final intoYours = kIntoYourAccountRe.hasMatch(text);
  final outOfYours = kOutOfYourAccountRe.hasMatch(text);
  final String type;
  if (intoYours && !outOfYours) {
    type = 'Income';
  } else if (outOfYours && !intoYours) {
    type = 'Expense';
  } else {
    type = (isIncome && !isExpense) ? 'Income' : 'Expense';
  }

  return LocalScreenResult(
    verdict: verdict,
    rejectReason: rejectReason,
    amount: amount,
    type: type,
    merchant: _counterpartyIn(text),
    reference: kReferenceRe.firstMatch(text)?.group(1),
    accountTail: kAccountTailRe.firstMatch(text)?.group(1),
  );
}

/// Who the payment was with, by whichever of the two readings finds a name.
///
/// The "to X" reading is tried first because it is the common shape; the
/// sender reading only answers when that one came back empty, so an ordinary
/// payment cannot have its payee replaced by something found earlier in the
/// sentence.
String _counterpartyIn(String text) {
  final after = kCounterpartyRe.firstMatch(text)?.group(1)?.trim() ?? '';
  if (after.isNotEmpty) return after;
  return kSenderRe.firstMatch(text)?.group(1)?.trim() ?? '';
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
