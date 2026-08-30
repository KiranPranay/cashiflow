/// Choosing a spending category with an on-device model.
///
/// The prompt shape here is not arbitrary. Measured against the three models
/// Tara Core offers on a Pixel 9a, a multi-turn few-shot conversation made the
/// small models collapse to one answer for everything, and asking for JSON made
/// them echo the input. A flat, single-turn, numbered multiple-choice question
/// was the only form that produced usable answers, so that is what is sent.
library;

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

/// Where a category came from, because that decides how much to trust it.
class CategorySuggestion {
  final CategoryModel? category;

  /// True when a model chose it rather than the keyword list.
  ///
  /// This matters. Measured against merchants from real captures, the keyword
  /// list scored 17/19 while the best local model, even with its output
  /// constrained to the valid options, managed 12/19 — it confidently filed a
  /// pharmacy under Food and two different people under Bills and Food. So a
  /// model's answer is offered as a suggestion the user confirms, never as a
  /// decision made on their behalf.
  final bool fromModel;

  const CategorySuggestion(this.category, {this.fromModel = false});

  static const none = CategorySuggestion(null);
}

/// Settles a category for [merchant]: keywords first, then the on-device model,
/// then nothing — in which case the transaction lands in the review inbox for the
/// user to categorise, which is what that inbox is for.
Future<CategorySuggestion> categoriseMerchant({
  required String merchant,
  required List<CategoryModel> categories,
  LocalAiBackend? backend,
  Duration timeout = kForegroundTimeout,
}) async {
  final byKeyword = categoryFromKeywords(merchant, categories);
  if (byKeyword != null) return CategorySuggestion(byKeyword);
  if (backend == null || merchant.trim().isEmpty) return CategorySuggestion.none;

  final choices = choosableCategories(categories);
  if (choices.isEmpty) return CategorySuggestion.none;

  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildCategoryPrompt(merchant, choices),
    maxTokens: 8,
    timeout: timeout,
    // Constrained to the labels themselves, so the answer needs no parsing.
    choices: [...choices.map((c) => c.name), kNoCategoryChoice],
  );
  final chosen = matchCategoryReply(reply, choices);
  return chosen == null
      ? CategorySuggestion.none
      : CategorySuggestion(chosen, fromModel: true);
}
