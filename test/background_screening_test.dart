import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/background_screening.dart';

/// The background isolate hands its verdict to the app through the queue item
/// itself. If that hand-off drops or garbles a field, the app silently pays for
/// the same AI answer twice — or files the payment against the wrong account.
void main() {
  test('reads back a verdict the background pass wrote', () {
    final item = <String, String>{
      'messageId': 'x',
      ScreenedKeys.marker: '1',
      ScreenedKeys.amount: '317.0',
      ScreenedKeys.direction: 'Expense',
      ScreenedKeys.merchant: 'Zomato Limited',
      ScreenedKeys.accountId: '1787744311004',
      ScreenedKeys.categoryId: 'cat_1',
      ScreenedKeys.reference: '900000777111',
      ScreenedKeys.selfTransfer: '0',
      ScreenedKeys.reason: 'Money sent for food',
    };
    final screened = screenedItemFrom(item)!;
    expect(screened.isTransaction, isTrue);
    expect(screened.amount, 317.0);
    expect(screened.direction, 'Expense');
    expect(screened.merchant, 'Zomato Limited');
    expect(screened.accountId, '1787744311004');
    expect(screened.categoryId, 'cat_1');
    expect(screened.reference, '900000777111');
    expect(screened.selfTransfer, isFalse);
  });

  test('an unmarked item is not treated as screened', () {
    expect(screenedItemFrom({'messageId': 'x', 'rawTitle': 'hi'}), isNull);
    // A half-written item must not count either.
    expect(screenedItemFrom({'messageId': 'x', ScreenedKeys.amount: '10'}), isNull);
  });

  test('empty fields come back as null rather than empty strings', () {
    final screened = screenedItemFrom({
      ScreenedKeys.marker: '1',
      ScreenedKeys.amount: '50',
      ScreenedKeys.direction: 'Income',
      ScreenedKeys.merchant: '',
      ScreenedKeys.accountId: '',
      ScreenedKeys.categoryId: '',
      ScreenedKeys.reference: '',
      ScreenedKeys.selfTransfer: '1',
    })!;
    expect(screened.merchant, isNull);
    expect(screened.accountId, isNull);
    expect(screened.categoryId, isNull);
    expect(screened.reference, isNull);
    expect(screened.selfTransfer, isTrue);
  });

  group('screening context', () {
    test('parses what the app mirrors out of Hive', () {
      final ctx = ScreeningContext.parse('''
        {"accounts":[{"id":"a1","name":"Kotak Mahindra Bank","type":"Bank"}],
         "categories":[{"id":"cat_1","name":"Food & Dining","type":"Expense"}],
         "holder":"RAVI KUMAR SHARMA","apiKey":"key-123"}
      ''');
      expect(ctx.accounts.single.id, 'a1');
      expect(ctx.accounts.single.name, 'Kotak Mahindra Bank');
      expect(ctx.categories.single.name, 'Food & Dining');
      expect(ctx.accountHolderName, 'RAVI KUMAR SHARMA');
      expect(ctx.apiKey, 'key-123');
    });

    test('survives missing, empty or malformed context', () {
      for (final raw in ['', '{}', 'not json', '[]', '{"accounts":null}']) {
        final ctx = ScreeningContext.parse(raw);
        expect(ctx.accounts, isEmpty, reason: raw);
        expect(ctx.categories, isEmpty, reason: raw);
        expect(ctx.accountHolderName, '');
      }
    });

    test('an empty API key reads as absent', () {
      expect(ScreeningContext.parse('{"apiKey":""}').apiKey, isNull);
    });
  });
}
