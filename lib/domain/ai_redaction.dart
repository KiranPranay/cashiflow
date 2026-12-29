/// What never leaves the phone, and what is blunted before it does.
///
/// An export meant for an assistant is a different thing to a backup, and the
/// difference is the whole point of keeping them apart. A backup exists to put
/// the phone back exactly as it was, so it must carry everything — the Gemini
/// key, the account holder's name, the raw text of every bank notification.
/// An export meant to be pasted into somebody else's chat window must carry
/// as little as will still answer the question.
///
/// So the rule here is an allowlist, not a blocklist. A field is exported
/// because it was named, never because nobody remembered to exclude it. That
/// ordering matters: the backup already grew three fields this year, and a
/// blocklist would have quietly leaked each one on the day it was added.
///
/// On top of the allowlist, every free-text value that does get exported is
/// blunted. Titles and notes come from bank notifications and from whatever
/// the user typed, and both have been observed to carry account numbers, UPI
/// handles and email addresses — "NEFT 50100123456789 SWIGGY" is a real shape.
/// The allowlist cannot see inside a string, so [maskFreeText] does.
library;

/// Field names that no AI export may ever carry, whatever else changes.
///
/// Not the mechanism — the allowlists below are the mechanism — but a named
/// list the tests can assert against, so that adding one of these to an export
/// fails loudly instead of shipping.
const Set<String> kNeverExported = {
  // A credential. Nothing else needs saying.
  'geminiApiKey',
  // The bank's own words, in full: balances, account numbers, names of people
  // who paid the user, and the odd one-time password.
  'rawNotificationText',
  // UTRs and UPI reference numbers. They identify a payment to the bank, and
  // to anyone else holding the other half of it.
  'referenceNumber',
  // What the on-device model made of a notification, which quotes it.
  'screeningNote',
  // The user's own name, kept so the app can recognise payments they made to
  // themselves. An assistant does not need to know who it is talking about.
  'accountHolderName',
  // Settings generally: which account is the base one, what income is
  // expected, when the last cleanup ran. None of it is a financial fact.
  'baseBankAccountId',
  'expectedIncomes',
  'localAiBackend',
  'lastNotificationCleanup',
  'onboardingCompleted',
  // The legacy stored running total. It drifted from the ledger for months
  // before balances were derived, so exporting it would export a wrong number.
  'balance',
};

/// The fields an exported account may carry.
const Set<String> kAccountFields = {
  'id',
  'name',
  'type',
  'balance_available',
  'opening_balance',
  'credit_limit',
  'owed',
  'available_credit',
  'utilisation',
  'limit_group',
  'shares_limit_with',
  'is_own_card',
  'held_by',
  'statement_day',
  'due_day',
  'next_statement',
  'next_due',
};

/// The fields an exported transaction may carry.
///
/// No reference number, no notification text, no screening note. What is left
/// is what a person would read off their own statement: when, how much, what
/// for, which account, which category.
const Set<String> kTransactionFields = {
  'id',
  'date',
  'amount',
  'title',
  'type',
  'account',
  'account_id',
  'to_account',
  'to_account_id',
  'category',
  'category_id',
  'note',
  'status',
  'is_self_transfer',
  'counts_as_spending',
  'counts_as_earning',
  'passes_through',
};

/// The fields an exported loan may carry.
const Set<String> kLoanFields = {
  'id',
  'name',
  'lender',
  'outstanding',
  'instalment',
  'annual_rate',
  'instalments_paid',
  'instalments_left',
  'interest_remaining',
  'next_due',
  'last_due',
  'settles',
  'paid_share',
};

/// The fields an exported category may carry.
const Set<String> kCategoryFields = {
  'id',
  'name',
  'type',
  'passes_through',
  'is_service_charge',
  'handling_group',
  'expected_rate',
};

/// The keys whose values are free text, and so must be masked.
///
/// Named because it is what the tests walk. Everything else an export carries
/// is structured — an id, a date, a figure, a flag — and a digit inside one of
/// those is the value itself, not something that leaked into it.
///
/// Ids are deliberately not in here and deliberately not masked. They are
/// millisecond stamps from when the record was made; an assistant needs them
/// to tie a transaction to an account, and they say nothing about a bank.
const Set<String> kFreeTextFields = {
  'name',
  'title',
  'note',
  'account',
  'to_account',
  'category',
  'lender',
  'held_by',
  'who',
  'limit_group',
  'handling_group',
  'shares_limit_with',
  'cards',
};

/// How long a free-text value may be before it is cut.
///
/// A note is a note. Anything longer than this is a pasted statement, a
/// forwarded message or a log, and none of those were meant to be exported.
const int kMaxFreeTextLength = 120;

/// What a masked value is cut down to when it is too long.
const String kTruncationMark = '…';

/// Stands in for an email address or a payment handle that was found inside a
/// free-text value. The shape is kept, the address is not.
const String kContactMask = '[contact]';

/// Runs of digits long enough to be an account number, a card number or a
/// reference. Six is the floor: a five-digit figure is a price.
final RegExp _digitRun = RegExp(r'\d{6,}');

/// An email address, masked before the handle rule gets to it — otherwise
/// "name@gmail.com" would be read as a UPI handle and half-masked.
final RegExp _email = RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}');

/// Any whitespace-delimited token with an "@" inside it: a UPI handle, or the
/// remains of one.
///
/// Written as a token rule rather than as a handle shape because the shapes
/// are not predictable. A real notification in this ledger ended
/// "...b7oga49 sr@m", which no sensible pattern for a UPI id matches, and a
/// rule that waited for a sensible one let it through. Anything with an "@"
/// between two characters goes, and the cost of that is a payment titled
/// "Lunch@Taj" reading as [contact] — which is the right way round.
final RegExp _handle =
    RegExp(r'[^\s]*[A-Za-z0-9]@[A-Za-z0-9][^\s]*');

/// [text] with anything identifying blunted, ready to export.
///
/// Digit runs keep their last four characters. That is deliberate: "HDFC
/// ···6789" is how the user names the account to themselves, and a mask that
/// swallowed the tail would make two of their accounts read identically.
String maskFreeText(String text) {
  var out = text.trim();
  if (out.isEmpty) return out;

  out = out.replaceAll(_email, kContactMask);
  out = out.replaceAll(_handle, kContactMask);
  out = out.replaceAllMapped(_digitRun, (m) {
    final digits = m[0]!;
    return '••••${digits.substring(digits.length - 4)}';
  });

  // Whitespace inside a notification is arbitrary; collapse it so the result
  // is one readable line rather than a shape that hints at the original.
  out = out.replaceAll(RegExp(r'\s+'), ' ').trim();

  if (out.length > kMaxFreeTextLength) {
    out = '${out.substring(0, kMaxFreeTextLength).trimRight()}$kTruncationMark';
  }
  return out;
}

/// [text] masked, or null when there was nothing there.
///
/// Null is kept as null rather than becoming an empty string: "no note" and
/// "an empty note" read the same to a person but not to a schema check.
String? maskOptional(String? text) {
  final value = (text ?? '').trim();
  if (value.isEmpty) return null;
  return maskFreeText(value);
}

/// A person's name as it should appear in an export, given the user's choice.
///
/// Whose card is being rotated is a financial fact — "what do I owe Nithin" is
/// the question the figure answers — but it is also somebody else's name, and
/// they did not agree to be in anybody's chat window. So it is the user's call,
/// and when they say no the debt is still reported, just not whose it is.
String? holderLabel(
  String? who, {
  required bool includeNames,
  Map<String, String> standIns = const {},
}) {
  final name = (who ?? '').trim();
  if (name.isEmpty) return null;
  if (includeNames) return maskFreeText(name);
  return standIns[name] ?? kSomeoneElse;
}

/// The label for a person whose name is being withheld and who has no number.
const String kSomeoneElse = 'someone else';

/// Numbered stand-ins, so withholding names does not also lose who is who.
///
/// Four debts all reported as "someone else" are worse than useless: they read
/// as four rows that might be one person, and the one question the figures are
/// there to answer — who do I owe the most to — cannot be asked of them.
///
/// Numbered by sorted name rather than by the order they happen to be met, so
/// every answer built from the same ledger numbers the same people the same
/// way. A reader can carry "someone else 2" from the card list to the dues
/// total and be right. The number is not a name: it says two rows are the same
/// person, and nothing else.
Map<String, String> standInsFor(Iterable<String?> holders) {
  final distinct = <String>{};
  for (final who in holders) {
    final name = (who ?? '').trim();
    if (name.isNotEmpty) distinct.add(name);
  }
  final ordered = distinct.toList()..sort();
  return {
    for (var i = 0; i < ordered.length; i++) ordered[i]: '$kSomeoneElse ${i + 1}',
  };
}

/// Every key used anywhere in [value], however deeply nested.
///
/// Exists for the tests: an export is checked by walking what was actually
/// produced, not by trusting that the code which produced it was careful.
Set<String> keysIn(Object? value) {
  final found = <String>{};
  void walk(Object? node) {
    if (node is Map) {
      for (final entry in node.entries) {
        found.add(entry.key.toString());
        walk(entry.value);
      }
    } else if (node is List) {
      for (final item in node) {
        walk(item);
      }
    }
  }

  walk(value);
  return found;
}

/// Every free-text value anywhere in [value], by the keys in
/// [kFreeTextFields].
///
/// This is what a leak check should walk. Walking every string instead sounds
/// stricter and is in fact useless: it trips on the ids and the ISO dates,
/// which is noise, and a check that always fails gets deleted.
List<String> freeTextIn(Object? value) {
  final found = <String>[];
  void walk(Object? node, {bool inFreeText = false}) {
    if (node is Map) {
      for (final entry in node.entries) {
        walk(entry.value,
            inFreeText: kFreeTextFields.contains(entry.key.toString()));
      }
    } else if (node is List) {
      for (final item in node) {
        walk(item, inFreeText: inFreeText);
      }
    } else if (node is String && inFreeText) {
      found.add(node);
    }
  }

  walk(value);
  return found;
}

/// Every string anywhere in [value], however deeply nested. For the tests, as
/// [keysIn] is: a leaked value matters even when the key it sits under is
/// innocent.
List<String> stringsIn(Object? value) {
  final found = <String>[];
  void walk(Object? node) {
    if (node is Map) {
      for (final entry in node.entries) {
        walk(entry.value);
      }
    } else if (node is List) {
      for (final item in node) {
        walk(item);
      }
    } else if (node is String) {
      found.add(node);
    }
  }

  walk(value);
  return found;
}
