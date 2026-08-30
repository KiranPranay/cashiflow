import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/local_categoriser.dart';
import 'package:cashi_flow/domain/models/category_model.dart';

/// The keyword map settles most merchants with no model at all. Measured on the
/// captured corpus it was as accurate as the on-device models and instant, so it
/// runs first and the model only sees what it cannot place.
void main() {
  final categories = [
    CategoryModel(id: 'cat_1', name: 'Food & Dining', type: 'Expense', iconName: 'x', colorHex: 0),
    CategoryModel(id: 'cat_2', name: 'Shopping', type: 'Expense', iconName: 'x', colorHex: 0),
    CategoryModel(id: 'cat_3', name: 'Transport', type: 'Expense', iconName: 'x', colorHex: 0),
    CategoryModel(id: 'cat_4', name: 'Bills & Utilities', type: 'Expense', iconName: 'x', colorHex: 0),
    CategoryModel(id: 'cat_5', name: 'Salary', type: 'Income', iconName: 'x', colorHex: 0),
    CategoryModel(id: 'unknown_category', name: 'Unknown Category', type: 'Expense', iconName: 'x', colorHex: 0),
  ];

  group('keywords', () {
    test('places merchants seen in the captured data', () {
      for (final (merchant, wanted) in [
        ('Zomato Limited', 'cat_1'),
        ('Kfc Moosapet', 'cat_1'),
        ('Swiggy Instamart', 'cat_1'),
        ('Aditya Food Court Hyderabad', 'cat_1'),
        ('Airtel', 'cat_4'),
        ('Google Play', 'cat_4'),
        ('Uber India', 'cat_3'),
        ('Myntra Fashion', 'cat_2'),
        ('Indian Oil petrol pump', 'cat_3'),
      ]) {
        expect(categoryFromKeywords(merchant, categories)?.id, wanted,
            reason: merchant);
      }
    });

    test('says nothing for a person, so a transfer gets no category', () {
      // Guessing "Shopping" for money sent to a friend is worse than leaving it
      // for the user to decide.
      for (final name in ['Anita Desai Patel', 'Meera Iyer', 'Suresh Babu Reddy']) {
        expect(categoryFromKeywords(name, categories), isNull, reason: name);
      }
      expect(categoryFromKeywords('', categories), isNull);
    });
  });

  group('the model is never offered Unknown', () {
    test('choosable list excludes the placeholder', () {
      final choices = choosableCategories(categories);
      expect(choices.map((c) => c.id), isNot(contains('unknown_category')));
      expect(choices, hasLength(5));
    });
  });

  group('reading the model reply', () {
    final choices = choosableCategories(categories);

    test('takes the first number, however the model pads it', () {
      // Small models answer "3", "3.", " Category: 3" — all seen in testing.
      for (final reply in ['3', '3.', ' 3 ', 'Category: 3', '3\nTransport']) {
        expect(parseCategoryReply(reply, choices)?.id, 'cat_3', reason: reply);
      }
    });

    test('"none of these" and nonsense both mean no category', () {
      expect(parseCategoryReply('6', choices), isNull); // the None option
      expect(parseCategoryReply('99', choices), isNull);
      expect(parseCategoryReply('0', choices), isNull);
      expect(parseCategoryReply('I think it is food', choices), isNull);
      expect(parseCategoryReply('', choices), isNull);
      expect(parseCategoryReply(null, choices), isNull);
    });
  });

  group('timeouts', () {
    test('foreground waits far less than background', () {
      // A warm engine answers in well under a second; a cold one can take two
      // minutes. The user must never wait for the cold case, but the background
      // pass — where nobody is watching — should sit through it.
      expect(kForegroundTimeout, lessThan(kBackgroundTimeout));
      expect(kForegroundTimeout.inSeconds, lessThanOrEqualTo(10));
    });

    test('no backend means no call and no category', () async {
      // With the engine set to "rules only", an unrecognised merchant must not
      // reach any model — it simply goes uncategorised to the review inbox.
      final result = await categoriseMerchant(
        merchant: 'Qwerty Zxcvb Ltd',
        categories: categories,
        backend: null,
      );
      expect(result, isNull);
    });

    test('a known merchant never reaches a model at all', () async {
      // Keywords are checked first, so this resolves with no channel call —
      // which is also why it works in a unit test with no platform behind it.
      final result = await categoriseMerchant(
        merchant: 'Zomato Limited',
        categories: categories,
        backend: LocalAiBackend.taracore,
      );
      expect(result?.id, 'cat_1');
    });
  });

  group('the prompt', () {
    test('is flat, numbered, and ends ready for one number', () {
      // Multi-turn few-shot made the small models collapse to a single answer;
      // a flat numbered list was the only shape that worked.
      final prompt = buildCategoryPrompt('Zomato', choosableCategories(categories));
      expect(prompt, contains('1. Food & Dining'));
      expect(prompt, contains('6. None of these'));
      expect(prompt, contains('Reply with one number'));
      expect(prompt.trimRight(), endsWith('Zomato ->'));
    });
  });
}
