/// Works out which of the user's accounts a captured notification belongs to.
///
/// Matching on the bank's name alone is not enough once someone holds both a
/// bank account and a credit card at the same bank. "Kotak Mahindra Bank" and
/// "Kotak Credit Card" share their only distinguishing token — *kotak*, since
/// "bank", "credit" and "card" are too generic to score — so both tie, and the
/// tie was broken by whichever account happened to be stored first. In the
/// December reconciliation that filed 53 card spends against the bank account,
/// which understates the card's debt and overstates the money on hand by the
/// same amount.
///
/// So the text is read for *what kind* of instrument it names, and that is used
/// alongside the name. "on your Kotak Credit Card x8640" is the card; "from
/// Kotak Bank A/c X9198" is the bank; a debit card is the bank account it draws
/// on, not a card of its own.
library;

import 'package:cashi_flow/domain/models/account_model.dart';

/// The kind of instrument a notification names.
enum InstrumentKind {
  /// A credit card: the spend adds to what is owed.
  creditCard,

  /// A bank account, including spends on a debit card drawn against it.
  bankAccount,

  /// A wallet balance (Amazon Pay, MobiKwik, Paytm …).
  wallet,

  /// The text does not say.
  unknown,
}

/// A debit card, which is not an instrument of its own: the spend comes off the
/// bank account it draws on. Checked before [kCreditCardRe], because a masked
/// debit card tail looks exactly like a masked credit card tail.
final RegExp kDebitCardRe = RegExp(r'\bdebit\s*card\b', caseSensitive: false);

/// A credit card, named as such — either in words, or as a masked card tail.
final RegExp kCreditCardRe = RegExp(
  r'\bcredit\s*card\b|\bcc\s*(?:no\.?|xx|\*{2,})|\bcard\s*(?:no\.?)?\s*'
  r'(?:xx|\*{2,})\s*[0-9]{4}\b',
  caseSensitive: false,
);

/// A bank account, or a debit card drawn on one.
final RegExp kBankAccountRe = RegExp(
  r'\ba/?c(?:count)?\b|\bdebit\s*card\b|\bsavings\b|\bupi\b|\bnetbanking\b',
  caseSensitive: false,
);

/// A stored-value wallet.
final RegExp kWalletRe = RegExp(r'\bwallet\b', caseSensitive: false);

/// Where the clause naming the *other* party begins.
///
/// Everything from here on describes who was paid, not what the money moved
/// on: "debited from your A/c XX9198 towards AXIS BANK CREDIT CARD" is a bank
/// debit whose payee happens to be a card, and reading the whole string at once
/// would file it against the card instead.
final RegExp kPayeeClauseRe =
    RegExp(r'\b(?:towards|in favour of|to)\s', caseSensitive: false);

String _subjectPartOf(String text) {
  final m = kPayeeClauseRe.firstMatch(text);
  return m == null ? text : text.substring(0, m.start);
}

String? _payeePartOf(String text) {
  final m = kPayeeClauseRe.firstMatch(text);
  return m == null ? null : text.substring(m.end);
}

/// What kind of instrument the money moved on.
///
/// The part of [text] before the payee clause is read first, because that is
/// where the instrument belongs. When it says nothing — an incoming card
/// payment reads "Payment of INR 500 has been received towards your card", so
/// the whole instrument sits in the payee clause — the full text is used.
InstrumentKind instrumentKindIn(String text) {
  final subject = _kindNamedIn(_subjectPartOf(text));
  return subject == InstrumentKind.unknown ? _kindNamedIn(text) : subject;
}

/// A credit card wins over a bank account within one clause: a card alert
/// routinely quotes the UPI reference it arrived by, and the card is still what
/// the money moved on.
InstrumentKind _kindNamedIn(String text) {
  if (kDebitCardRe.hasMatch(text)) return InstrumentKind.bankAccount;
  if (kCreditCardRe.hasMatch(text)) return InstrumentKind.creditCard;
  if (kWalletRe.hasMatch(text)) return InstrumentKind.wallet;
  if (kBankAccountRe.hasMatch(text)) return InstrumentKind.bankAccount;
  return InstrumentKind.unknown;
}

/// The account types each instrument kind can live on. An account's `type` is
/// one of 'Bank', 'Credit', 'Wallet', 'Cash'.
const Map<InstrumentKind, Set<String>> _typesFor = {
  InstrumentKind.creditCard: {'Credit'},
  InstrumentKind.bankAccount: {'Bank'},
  InstrumentKind.wallet: {'Wallet'},
  InstrumentKind.unknown: {},
};

/// Tokens that identify no particular account, so they must never score.
const Set<String> _generic = {
  'bank', 'card', 'account', 'credit', 'wallet', 'cash', 'savings', 'current',
};

/// How strongly [account]'s name is present in [lowerText].
int nameScoreOf(AccountModel account, String lowerText) {
  var score = 0;
  for (final token in account.name.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
    if (token.length < 4 || _generic.contains(token)) continue;
    if (lowerText.contains(token)) score++;
  }
  return score;
}

/// The account [text] is about, or null when nothing matches it.
///
/// The name has to match first — a notification naming no account the user
/// holds belongs to none of them, whatever instrument it mentions. Among the
/// accounts whose names match equally well, the one whose type agrees with the
/// instrument wins; the kind alone never promotes an account the text does not
/// name.
AccountModel? resolveAccountFor(String text, List<AccountModel> accounts) {
  final lower = text.toLowerCase();
  final wanted = _typesFor[instrumentKindIn(text)] ?? const <String>{};

  AccountModel? best;
  var bestName = 0;
  var bestKindAgrees = false;

  for (final account in accounts) {
    if (account.id == 'unknown_bank') continue;
    final score = nameScoreOf(account, lower);
    if (score == 0) continue;
    final kindAgrees = wanted.contains(account.type);

    // A better name match always wins. On a tie, the instrument decides.
    final better = score > bestName ||
        (score == bestName && kindAgrees && !bestKindAgrees);
    if (better) {
      best = account;
      bestName = score;
      bestKindAgrees = kindAgrees;
    }
  }
  return best;
}

/// Phrasings that mean a credit card bill was settled, in either direction:
/// the bank reporting the money leaving, or the card reporting it arriving.
final RegExp kCardBillPaymentRe = RegExp(
  r'\bpayment\b.{0,60}\b(?:received|credited|successful|processed)\b'
  r'|\btowards\b.{0,40}\bcredit\s*card\b'
  r'|\bcredit\s*card\s+(?:bill\s+)?payment\b'
  r'|\bbill\s+payment\b.{0,40}\bcard\b',
  caseSensitive: false,
);

/// True when [text] describes the user settling one of their own credit cards.
///
/// That is a rotation, not a spend: the money moves from one account they own
/// to another, so counting it as an expense would double-count the original
/// purchases the card already recorded. Both legs qualify — the bank saying
/// money left and the card saying money arrived — so each is kept out of the
/// spending totals whether or not the pair is ever joined up.
bool looksLikeOwnCardPayment(String text, List<AccountModel> accounts) {
  if (!kCardBillPaymentRe.hasMatch(text)) return false;
  // A card has to be named as a card. "Payment received towards your A/c" is
  // somebody paying the user, not a rotation.
  if (!kCreditCardRe.hasMatch(text)) return false;

  // And it has to be one the user holds: a bill settled for someone else's
  // card is a genuine expense. The clause naming the card is resolved on its
  // own, so "Axis Bank" the account is not mistaken for "Axis Credit Card".
  for (final clause in [_payeePartOf(text), text]) {
    if (clause == null || !kCreditCardRe.hasMatch(clause)) continue;
    if (resolveAccountFor(clause, accounts)?.type == 'Credit') return true;
  }
  return false;
}
