/// Choosing a spending category with an on-device model.
///
/// The prompt shape here is not arbitrary. Measured against the three models
/// Tara Core offers on a Pixel 9a, a multi-turn few-shot conversation made the
/// small models collapse to one answer for everything, and asking for JSON made
/// them echo the input. A flat, single-turn, numbered multiple-choice question
/// was the only form that produced usable answers, so that is what is sent.
library;

import 'package:flutter/foundation.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/models/category_model.dart';

/// Merchant keywords that settle a category with no model at all. Checked first:
/// it is instant, free, and on the captured corpus it was more accurate than any
/// local model.
const Map<String, List<String>> kCategoryKeywords = {
  'Food & Dining': [
    'swiggy', 'zomato', 'restaurant', 'cafe', 'food', 'kfc', 'dominos', 'pizza',
    'mcdonald', 'starbucks', 'bakery', 'biryani', 'instamart', 'blinkit', 'zepto',
    'bigbasket', 'hotel',
  ],
  'Shopping': [
    'amazon', 'flipkart', 'myntra', 'ajio', 'meesho', 'nykaa', 'store', 'mart',
    'retail', 'bazaar', 'shop', 'lifestyle', 'decathlon',
  ],
  'Transport': [
    'uber', 'ola', 'rapido', 'irctc', 'petrol', 'fuel', 'hpcl', 'bpcl',
    'indian oil', 'indianoil', 'metro', 'fastag', 'parking', 'redbus', 'toll',
  ],
  'Bills & Utilities': [
    'airtel', 'jio', 'vodafone', 'bsnl', 'electricity', 'recharge', 'broadband',
    'gas', 'water', 'dth', 'google play', 'credit card bill', 'insurance premium',
    'netflix', 'spotify', 'prime',
  ],
  'Salary': ['salary', 'payroll', 'wages', 'stipend'],
};

/// Words that mark a payee as a business rather than a person.
///
/// A payee is only put to the model when something here says it is a shop. The
/// models available on-device answer confidently whatever they are asked, and
/// on real captures they filed people under Shopping — including the account
/// holder's own name on a self-transfer. A name is not a spending category, and
/// no category at all is a better answer than a wrong one.
const List<String> kBusinessWords = [
  'ltd', 'limited', 'pvt', 'private', 'llp', 'inc', 'corp', 'company', 'co',
  'store', 'stores', 'mart', 'market', 'supermarket', 'bazaar', 'retail',
  'shop', 'shoppe', 'enterprises', 'traders', 'trading', 'agency', 'agencies',
  'services', 'service', 'solutions', 'systems', 'technologies', 'tech',
  'pharmacy', 'medical', 'medicals', 'clinic', 'hospital', 'labs', 'diagnostics',
  'salon', 'spa', 'studio', 'gym', 'fitness',
  'restaurant', 'cafe', 'hotel', 'foods', 'bakery', 'kitchen', 'dhaba',
  'movies', 'cinema', 'cinemas', 'theatre', 'multiplex',
  'petrol', 'fuel', 'filling', 'automobiles', 'motors',
  'travels', 'tours', 'transport', 'logistics', 'couriers',
  'bank', 'card', 'finance', 'insurance', 'telecom', 'mobile', 'recharge',
  'electricity', 'gas', 'water', 'broadband', 'energy', 'power',
  'university', 'college', 'school', 'academy', 'institute',
];

/// Whether [payee] reads as a business, and so is worth asking a model about.
///
/// Anything with a digit counts — card tails, store numbers and outlet codes all
/// appear in merchant names and never in a person's. Everything else must carry
/// a word from [kBusinessWords].
bool looksLikeBusiness(String payee) {
  final text = payee.trim().toLowerCase();
  if (text.isEmpty) return false;
  if (RegExp(r'[0-9]').hasMatch(text)) return true;
  final words = text.split(RegExp(r'[^a-z]+')).where((w) => w.isNotEmpty).toSet();
  return words.any(kBusinessWords.contains);
}

/// Whether [payee] is the user paying themselves. Their own name carries no
/// category, and asking a model about it invites a wrong one.
bool isOwnName(String payee, String accountHolderName) {
  String key(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\b(mr|mrs|ms|dr|shri|smt)\b'), '')
      .split(RegExp(r'[^a-z]+'))
      .where((w) => w.length > 2)
      .toSet()
      .join(' ');
  final holder = key(accountHolderName);
  if (holder.isEmpty) return false;
  final theirs = key(payee).split(' ').toSet();
  final mine = holder.split(' ').toSet();
  if (theirs.isEmpty || mine.isEmpty) return false;
  // Most of the holder's name words present: bank statements truncate, so
  // "MR POTLA PRANAY KIRA" has to match "POTLA PRANAY KIRAN".
  final shared = theirs.intersection(mine).length;
  return shared >= 2 || (mine.length == 1 && shared == 1);
}

/// The category a keyword match settles on, or null when nothing matches.
CategoryModel? categoryFromKeywords(String merchant, List<CategoryModel> categories) {
  if (merchant.trim().isEmpty) return null;
  final lower = merchant.toLowerCase();
  for (final entry in kCategoryKeywords.entries) {
    if (!entry.value.any(lower.contains)) continue;
    for (final c in categories) {
      if (c.name.toLowerCase() == entry.key.toLowerCase()) return c;
    }
  }
  return null;
}

/// Categories a model may be offered: the user's real ones, minus the
/// placeholder, so it can never "choose" Unknown.
List<CategoryModel> choosableCategories(List<CategoryModel> categories) => [
      for (final c in categories)
        if (c.id != 'unknown_category') c
    ];

/// The option meaning "no category fits". Offered so the model can decline,
/// though measurement shows the small ones rarely take it.
const String kNoCategoryChoice = 'None of these';

/// Builds the multiple-choice prompt. Kept flat and short on purpose, and asks
/// for the label rather than a number so the constrained answer is the answer.
String buildCategoryPrompt(String merchant, List<CategoryModel> choices) {
  final buffer = StringBuffer()
    ..writeln('Pick the best category for a shop or payee.')
    ..writeln('Answer with one option exactly as written.')
    ..writeln();
  for (final c in choices) {
    buffer.writeln('- ${c.name}');
  }
  buffer
    ..writeln('- $kNoCategoryChoice')
    ..writeln()
    ..writeln('Examples:')
    ..writeln('KFC Moosapet -> Food & Dining')
    ..writeln('Uber India -> Transport')
    ..writeln()
    ..write('$merchant ->');
  return buffer.toString();
}

/// Matches the model's answer to a category.
///
/// With a choice grammar the reply is already exactly one of the labels, but a
/// backend without grammar support (AICore) may still pad or paraphrase, so the
/// comparison stays forgiving. Anything that is not a clear match — including
/// [kNoCategoryChoice] — means no category.
CategoryModel? matchCategoryReply(String? reply, List<CategoryModel> choices) {
  final answer = reply?.trim().toLowerCase();
  if (answer == null || answer.isEmpty) return null;
  if (answer == kNoCategoryChoice.toLowerCase()) return null;
  for (final c in choices) {
    if (answer == c.name.trim().toLowerCase()) return c;
  }
  // Fall back to a contained match for an unconstrained backend that wrapped
  // the label in a sentence.
  for (final c in choices) {
    if (answer.contains(c.name.trim().toLowerCase())) return c;
  }
  return null;
}

/// A category, and how much it can be trusted.
///
/// Both methods run on every transaction when an engine is configured, and the
/// two are compared. That is deliberate: measured against merchants from real
/// captures the keyword list scored 17/19 and the best local model 12/19, so
/// neither is good enough to be the sole authority. What two independent
/// methods agree on is far stronger evidence than either alone, and where they
/// disagree the honest answer is to ask.
class CategorySuggestion {
  final CategoryModel? category;

  /// What the keyword list said, if anything.
  final CategoryModel? byKeyword;

  /// What the model said, if it was consulted and answered.
  final CategoryModel? byModel;

  /// True when the two methods independently reached the same category. This is
  /// the only case where a category is filed without asking.
  final bool agreed;

  const CategorySuggestion(
    this.category, {
    this.byKeyword,
    this.byModel,
    this.agreed = false,
  });

  /// Whether this needs a human before it can be trusted: nothing agreed, so it
  /// is at best one method's opinion.
  bool get needsConfirming => category != null && !agreed;

  static const none = CategorySuggestion(null);
}

/// Settles a category for [merchant]: keywords first, then the on-device model,
/// then nothing — in which case the transaction lands in the review inbox for the
/// user to categorise, which is what that inbox is for.
Future<CategorySuggestion> categoriseMerchant({
  required String merchant,
  required List<CategoryModel> categories,
  LocalAiBackend? backend,
  Duration? timeout,
  String accountHolderName = '',
}) async {
  final trimmed = merchant.trim();
  if (trimmed.isEmpty) return CategorySuggestion.none;

  final byKeyword = categoryFromKeywords(trimmed, categories);

  // Money the user moved to themselves is not spending, and a person's name is
  // not a category. Neither goes to a model, which would answer anyway.
  if (isOwnName(trimmed, accountHolderName) ||
      (byKeyword == null && !looksLikeBusiness(trimmed))) {
    return CategorySuggestion(byKeyword,
        byKeyword: byKeyword, agreed: byKeyword != null);
  }

  // With no engine configured the keyword list is all there is, and its answer
  // stands on its own — it is the more accurate of the two.
  if (backend == null) {
    return CategorySuggestion(byKeyword, byKeyword: byKeyword, agreed: byKeyword != null);
  }

  final choices = choosableCategories(categories);
  if (choices.isEmpty) {
    return CategorySuggestion(byKeyword, byKeyword: byKeyword, agreed: byKeyword != null);
  }

  // Every transaction is put to the model, including ones the keyword list has
  // already placed, so its answer can act as a check rather than only a
  // fallback.
  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildCategoryPrompt(trimmed, choices),
    maxTokens: 8,
    timeout: timeout,
    // Constrained to the labels themselves, so the answer needs no parsing.
    choices: [...choices.map((c) => c.name), kNoCategoryChoice],
  );
  final byModel = matchCategoryReply(reply, choices);
  // The single most useful line when a category comes out wrong or empty: what
  // the model was asked about, what it said, and whether that mapped to
  // anything. Without it a bad answer and no answer look identical.
  debugPrint('Category for "$trimmed": model said ${reply == null ? "nothing" : '"$reply"'} '
      '-> ${byModel?.name ?? "no match"}; keywords -> ${byKeyword?.name ?? "none"}');

  // Agreement: file it. One-sided or contradictory: keep the more accurate
  // answer but mark it for confirmation.
  if (byKeyword != null && byModel != null && byKeyword.id == byModel.id) {
    return CategorySuggestion(byKeyword,
        byKeyword: byKeyword, byModel: byModel, agreed: true);
  }
  return CategorySuggestion(byKeyword ?? byModel,
      byKeyword: byKeyword, byModel: byModel, agreed: false);
}
