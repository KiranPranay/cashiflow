import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/background_screening.dart';
import 'package:cashi_flow/data/services/local_ai.dart';

/// The background isolate hands its verdict to the app through the queue item
/// itself. If that hand-off drops or garbles a field, the app silently pays for
/// the same AI answer twice — or files the payment against the wrong account.
void main() {
  test('reads back what the background pass worked out', () {
    final screened = screenedItemFrom({
      'messageId': 'x',
      ScreenedKeys.marker: '1',
      ScreenedKeys.merchant: 'Zomato Limited',
      ScreenedKeys.categoryId: 'cat_1',
      ScreenedKeys.categoryFromModel: '0',
    })!;
    expect(screened.merchant, 'Zomato Limited');
    expect(screened.categoryId, 'cat_1');
    expect(screened.categoryFromModel, isFalse);
  });

  test('carries whether a model guessed the category', () {
    // The app files a keyword match straight away but sends a model's guess to
    // the review inbox, so this flag has to survive the queue.
    final guessed = screenedItemFrom({
      ScreenedKeys.marker: '1',
      ScreenedKeys.merchant: 'Apollo Pharmacy',
      ScreenedKeys.categoryId: 'cat_1',
      ScreenedKeys.categoryFromModel: '1',
    })!;
    expect(guessed.categoryFromModel, isTrue);
  });

  test('an unmarked item is not treated as screened', () {
    expect(screenedItemFrom({'messageId': 'x', 'rawTitle': 'hi'}), isNull);
    expect(screenedItemFrom({ScreenedKeys.merchant: 'Zomato'}), isNull);
  });

  test('a marked item with nothing settled reads as no opinion', () {
    // The rules accepted it but no category could be worked out; the app should
    // see nulls and send it to the review inbox rather than invent one.
    final screened = screenedItemFrom({
      ScreenedKeys.marker: '1',
      ScreenedKeys.merchant: '',
      ScreenedKeys.categoryId: '',
    })!;
    expect(screened.merchant, isNull);
    expect(screened.categoryId, isNull);
  });

  group('screening context', () {
    test('parses what the app mirrors out of Hive', () {
      final ctx = ScreeningContext.parse('{"accounts":[{"id":"a1","name":"Kotak","type":"Bank"}],"categories":[{"id":"cat_1","name":"Food & Dining","type":"Expense"}],"holder":"RAVI KUMAR SHARMA","backend":"taracore"}');
      expect(ctx.accounts.single.id, 'a1');
      expect(ctx.categories.single.name, 'Food & Dining');
      expect(ctx.accountHolderName, 'RAVI KUMAR SHARMA');
      expect(ctx.backend, LocalAiBackend.taracore);
    });

    test('survives missing, empty or malformed context', () {
      for (final raw in ['', '{}', 'not json', '[]', '{"accounts":null}']) {
        final ctx = ScreeningContext.parse(raw);
        expect(ctx.accounts, isEmpty, reason: raw);
        expect(ctx.categories, isEmpty, reason: raw);
        expect(ctx.backend, isNull, reason: raw);
      }
    });

    test('an unknown backend id reads as rules-only', () {
      expect(ScreeningContext.parse('{"backend":"gemini"}').backend, isNull);
    });
  });
}
