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

    test('matches a label exactly, as a choice grammar produces it', () {
      expect(matchCategoryReply('Transport', choices)?.id, 'cat_3');
      expect(matchCategoryReply(' transport ', choices)?.id, 'cat_3');
      expect(matchCategoryReply('Food & Dining', choices)?.id, 'cat_1');
    });

    test('still copes with a backend that cannot be constrained', () {
      // AICore has no grammar, so it may wrap the label in a sentence.
      expect(matchCategoryReply('I would say Transport.', choices)?.id, 'cat_3');
    });

    test('a declined or unrecognisable answer means no category', () {
      expect(matchCategoryReply(kNoCategoryChoice, choices), isNull);
      expect(matchCategoryReply('none of these', choices), isNull);
      expect(matchCategoryReply('Groceries', choices), isNull);
      expect(matchCategoryReply('', choices), isNull);
      expect(matchCategoryReply(null, choices), isNull);
    });
  });

  group('who gets asked at all', () {
    // Every wrong category on the device came from a person's name being put to
    // a model. It answers whatever it is asked, so the fix is not to ask.
    test('a person is never put to a model', () {
      for (final name in [
        'POTLA PRANAY KIRAN',
        'MR POTLA PRANAY KIRA',
        'Mohammad Muskan Sult',
        'Jannu Sannidhi',
        'From mom',
      ]) {
        expect(looksLikeBusiness(name), isFalse, reason: name);
      }
    });

    test('a shop is', () {
      for (final name in [
        'ZOMATO LIMITED',
        'APOLLO PHARMACY',
        'LAKME SALON',
        'INOX MOVIES',
        'Dreamplug Service Pr',
        'Kotak Card x8640', // a digit is enough; people have none
        'K459 KFC MOOSAPET',
      ]) {
        expect(looksLikeBusiness(name), isTrue, reason: name);
      }
    });

    test('the account holder is recognised through truncation and titles', () {
      const holder = 'POTLA PRANAY KIRAN';
      // Banks truncate and prefix; all of these are the same person.
      expect(isOwnName('POTLA PRANAY KIRAN', holder), isTrue);
      expect(isOwnName('MR POTLA PRANAY KIRA', holder), isTrue);
      expect(isOwnName('potla pranay', holder), isTrue);
      // Someone else who shares one name is not.
      expect(isOwnName('POTLA RAJ KIRAN', holder), isTrue,
          reason: 'shares two words — a family member, still not spending');
      expect(isOwnName('Mohammad Muskan Sult', holder), isFalse);
      expect(isOwnName('ZOMATO LIMITED', holder), isFalse);
      expect(isOwnName('anyone', ''), isFalse);
    });

    test('a person gets no category rather than a guessed one', () async {
      final result = await categoriseMerchant(
        merchant: 'Mohammad Muskan Sult',
        categories: categories,
        backend: LocalAiBackend.taracore,
        accountHolderName: 'POTLA PRANAY KIRAN',
      );
      // No model call, no category, nothing to confirm.
      expect(result.category, isNull);
      expect(result.byModel, isNull);
      expect(result.needsConfirming, isFalse);
    });

    test('a keyword match on a person still stands', () async {
      // "Salary from mom" would hit the Salary keyword; the guard must not
      // throw away a match the keyword list is confident about.
      final result = await categoriseMerchant(
        merchant: 'monthly salary',
        categories: categories,
        backend: null,
        accountHolderName: 'POTLA PRANAY KIRAN',
      );
      expect(result.category?.name, 'Salary');
    });
  });

  group('trusting a category', () {
    test('with no engine, a keyword match stands on its own', () async {
      // It is the more accurate of the two methods, so with nothing to check it
      // against it is still filed rather than queued.
      final known = await categoriseMerchant(
        merchant: 'Zomato Limited', categories: categories, backend: null);
      expect(known.category?.id, 'cat_1');
      expect(known.agreed, isTrue);
      expect(known.needsConfirming, isFalse);
    });

    test('nothing found is nothing claimed', () async {
      final none = await categoriseMerchant(
        merchant: 'Qwerty Zxcvb Ltd', categories: categories, backend: null);
      expect(none.category, isNull);
      expect(none.needsConfirming, isFalse,
          reason: 'there is nothing to confirm');
    });

    test('agreement is what makes a category filable', () {
      final food = categories.first;
      final agreed = CategorySuggestion(food,
          byKeyword: food, byModel: food, agreed: true);
      expect(agreed.needsConfirming, isFalse);

      // One method only, or two that disagree: keep the answer, ask about it.
      final oneSided = CategorySuggestion(food, byKeyword: food);
      expect(oneSided.needsConfirming, isTrue);

      final split = CategorySuggestion(food,
          byKeyword: food, byModel: categories[1]);
      expect(split.needsConfirming, isTrue);
      expect(split.category?.id, food.id,
          reason: 'keywords measured more accurate, so they win the tie-break');
    });
  });

  group('timeouts', () {
    test('a cold start is given time to load the model', () {
      // The budget that mattered: Tara Core unloads an idle model, so nearly
      // every batch starts cold and a 2B takes fifteen to twenty seconds to
      // become ready. A six-second budget timed out before the engine finished
      // loading, so the model was never consulted while appearing to be on.
      expect(kColdStartBudget.inSeconds, greaterThanOrEqualTo(45),
          reason: 'must outlast loading a 2B model');
    });

    test('a warm engine is held to a much tighter budget', () {
      // Only the first item in a batch pays for the load; if every item did,
      // a wedged engine would stall the whole queue.
      expect(kWarmBudget, lessThan(kColdStartBudget));
      // But not so tight that a real answer misses it. Measured on a Pixel 9a
      // with Qwen 3.5 resident, a screening question comes back in about nine
      // seconds, so the budget has to leave room above that — a timeout here
      // is not a late answer, it is no answer.
      expect(kWarmBudget.inSeconds, greaterThanOrEqualTo(20));
      expect(kWarmBudget.inSeconds, lessThanOrEqualTo(45));
    });

    test('the background waits longest, since nobody is watching', () {
      expect(kBackgroundTimeout, greaterThanOrEqualTo(kColdStartBudget));
    });

    test('no backend means no call and no category', () async {
      // With the engine set to "rules only", an unrecognised merchant must not
      // reach any model — it simply goes uncategorised to the review inbox.
      final result = await categoriseMerchant(
        merchant: 'Qwerty Zxcvb Ltd',
        categories: categories,
        backend: null,
      );
      expect(result.category, isNull);
    });

    test('a known merchant never reaches a model at all', () async {
      // Keywords are checked first, so this resolves with no channel call —
      // which is also why it works in a unit test with no platform behind it.
      final result = await categoriseMerchant(
        merchant: 'Zomato Limited',
        categories: categories,
        backend: LocalAiBackend.taracore,
      );
      expect(result.category?.id, 'cat_1');
    });
  });

  group('the prompt', () {
    test('is flat, labelled, and ends ready for one label', () {
      // Multi-turn few-shot made the small models collapse to a single answer;
      // a flat numbered list was the only shape that worked.
      final prompt = buildCategoryPrompt('Zomato', choosableCategories(categories));
      expect(prompt, contains('- Food & Dining'));
      expect(prompt, contains('- $kNoCategoryChoice'));
      expect(prompt, contains('exactly as written'));
      expect(prompt.trimRight(), endsWith('Zomato ->'));
    });
  });
}
