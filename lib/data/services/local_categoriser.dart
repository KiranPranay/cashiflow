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

/// Builds the multiple-choice prompt. Kept flat and short on purpose.
String buildCategoryPrompt(String merchant, List<CategoryModel> choices) {
  final buffer = StringBuffer()
    ..writeln('Pick the best category for a shop or payee.')
    ..writeln('Reply with one number and nothing else.')
    ..writeln();
  for (var i = 0; i < choices.length; i++) {
    buffer.writeln('${i + 1}. ${choices[i].name}');
  }
  buffer
    ..writeln('${choices.length + 1}. None of these')
    ..writeln()
    ..writeln('Examples:')
    ..writeln('KFC Moosapet -> 1')
    ..writeln('Uber India -> 3')
    ..writeln()
    ..write('$merchant ->');
  return buffer.toString();
}

/// Reads the model's answer. Small models pad ("Category: 3", "3."), so the
/// first number in the reply is taken and anything else is treated as no answer.
CategoryModel? parseCategoryReply(String? reply, List<CategoryModel> choices) {
  if (reply == null) return null;
  final match = RegExp(r'\d+').firstMatch(reply);
  if (match == null) return null;
  final index = int.parse(match.group(0)!) - 1;
  if (index < 0 || index >= choices.length) return null; // includes "None of these"
  return choices[index];
}

/// Settles a category for [merchant]: keywords first, then the on-device model,
/// then nothing — in which case the transaction lands in the review inbox for the
/// user to categorise, which is what that inbox is for.
Future<CategoryModel?> categoriseMerchant({
  required String merchant,
  required List<CategoryModel> categories,
  LocalAiBackend? backend,
  Duration timeout = kForegroundTimeout,
}) async {
  final byKeyword = categoryFromKeywords(merchant, categories);
  if (byKeyword != null) return byKeyword;
  if (backend == null || merchant.trim().isEmpty) return null;

  final choices = choosableCategories(categories);
  if (choices.isEmpty) return null;

  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildCategoryPrompt(merchant, choices),
    maxTokens: 8,
    timeout: timeout,
  );
  return parseCategoryReply(reply, choices);
}
