import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/month_analysis_cache.dart';
import 'package:cashi_flow/data/services/month_analyst.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/month_report.dart';
import 'package:cashi_flow/domain/spending_advice.dart';

const MethodChannel _localAi = MethodChannel('com.weberq.cashiflow/localai');

final _now = DateTime(2026, 12, 8, 18, 0);

TransactionModel tx({
  required double amount,
  required DateTime at,
  String type = 'Expense',
  String status = 'success',
  String title = 'Shop',
  String? categoryId,
  String accountId = 'bank',
}) =>
    TransactionModel(
      id: '${at.microsecondsSinceEpoch}-$amount-$title',
      amount: amount,
      timestamp: at,
      title: title,
      type: type,
      accountId: accountId,
      categoryId: categoryId,
      status: status,
    );

final accounts = [
  AccountModel(id: 'bank', name: 'Kotak Bank', type: 'Bank', balance: 0),
  AccountModel(
      id: 'card',
      name: 'Kotak Credit Card',
      type: 'Credit',
      balance: 1000,
      creditLimit: 50000),
];

final categories = [
  CategoryModel(id: 'bills', name: 'Bills & Utilities', type: 'Expense'),
  CategoryModel(id: 'shop', name: 'Shopping', type: 'Expense'),
];

DateTime dec(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);
DateTime nov(int day, [int hour = 12]) => DateTime(2026, 11, day, hour);

MonthProfile profile(List<TransactionModel> txs) => profileFor(
      transactions: txs,
      categories: categories,
      accounts: accounts,
      now: _now,
    );

/// A month with plenty wrong with it, so there is always more than one piece of
/// advice to choose between: Rs.30,000 spent against Rs.20,000 earned, four
/// fifths of it on a card, and Rs.6,000 of it in forty late-night nibbles.
final _busyMonth = [
  tx(amount: 20000, at: dec(1), type: 'Income'),
  for (var d = 1; d <= 8; d++)
    tx(amount: 3000, at: dec(d), categoryId: 'shop', accountId: 'card'),
  for (var i = 1; i <= 40; i++)
    tx(amount: 150, at: dec((i % 8) + 1, 23), title: 'Late snack $i'),
  tx(amount: 8000, at: nov(1), categoryId: 'shop'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('advice', () {
    test('a month with nothing spent has nothing to suggest', () {
      expect(adviceFor(profile([tx(amount: 100, at: dec(1), type: 'Income')])),
          isEmpty);
    });

    test('every piece carries both the figure and something to do', () {
      final advice = adviceFor(profile(_busyMonth));
      expect(advice, isNotEmpty);
      for (final a in advice) {
        expect(a.id, isNotEmpty);
        expect(a.observation, isNotEmpty);
        expect(a.action, isNotEmpty, reason: a.id);
        // Advice without a figure in it is a platitude.
        expect(a.observation, anyOf(contains('₹'), contains('%')),
            reason: a.id);
      }
    });

    test('comes back ranked, most significant first', () {
      final advice = adviceFor(profile(_busyMonth));
      for (var i = 1; i < advice.length; i++) {
        expect(advice[i - 1].weight, greaterThanOrEqualTo(advice[i].weight));
      }
    });

    test('spending more than came in outranks everything else', () {
      final advice = adviceFor(profile(_busyMonth));
      expect(advice.first.id, 'living beyond the month');
      expect(advice.first.action, contains('a day'));
    });

    test('notices what only shows up in aggregate', () {
      final ids = adviceFor(profile(_busyMonth)).map((a) => a.id);
      // Twelve Rs.100 payments, all after 10pm, mostly on a card.
      expect(ids, contains('small payments add up'));
      expect(ids, contains('late night spending'));
      expect(ids, contains('mostly on cards'));
    });

    test('does not nag about a quiet, thrifty month', () {
      final quiet = adviceFor(profile([
        tx(amount: 100000, at: dec(1), type: 'Income'),
        for (var d = 1; d <= 6; d++)
          tx(amount: 500, at: dec(d, 10), categoryId: 'bills'),
        tx(amount: 3000, at: nov(1), categoryId: 'bills'),
      ]));
      // Kept 97% of income, spending in line with last month, all of it on
      // bills. None of the serious findings should fire, and the list stays
      // short — a screen that always has five suggestions gets ignored.
      final ids = quiet.map((a) => a.id);
      expect(ids, isNot(contains('living beyond the month')));
      expect(ids, isNot(contains('nothing set aside')));
      expect(ids, isNot(contains('above a usual month')));
      expect(ids, isNot(contains('mostly on cards')));
      // And nothing suggests trimming the bills it had no choice about.
      expect(ids, isNot(contains('one category dominates')));
      expect(quiet.length, lessThanOrEqualTo(2));
      expect(quiet.every((a) => a.weight < 2.0), isTrue);
    });
  });

  group('the prompt', () {
    test('hands the model the whole shape of the month', () {
      final p = profile(_busyMonth);
      final prompt = buildAnalysisPrompt(p, adviceFor(p));

      // The dimensions the advice is drawn from, so the choice is informed.
      expect(prompt, contains('Where it went'));
      expect(prompt, contains('Who it went to'));
      expect(prompt, contains('When it went'));
      expect(prompt, contains('On a credit card'));
      expect(prompt, contains('At weekends'));
      expect(prompt, contains('Unlabelled'));
      expect(prompt, contains('Shopping'));
    });

    test('offers the options and asks for one of them verbatim', () {
      final p = profile(_busyMonth);
      final advice = adviceFor(p);
      final prompt = buildAnalysisPrompt(p, advice);
      for (final a in advice) {
        expect(prompt, contains(a.id));
      }
      expect(prompt, contains('exactly as written'));
    });

    test('never asks the model for a figure of its own', () {
      final p = profile(_busyMonth);
      final prompt = buildAnalysisPrompt(p, adviceFor(p)).toLowerCase();
      expect(prompt, contains('pick the single one'));
      expect(prompt, isNot(contains('calculate')));
      expect(prompt, isNot(contains('estimate')));
      expect(prompt, isNot(contains('write')));
    });
  });

  group('reading the answer', () {
    final advice = adviceFor(profile(_busyMonth));

    test('matches an exact key', () {
      expect(matchAdviceReply('mostly on cards', advice)?.id, 'mostly on cards');
    });

    test('forgives padding from a backend without a choice grammar', () {
      expect(matchAdviceReply('  Mostly On Cards ', advice)?.id,
          'mostly on cards');
      expect(
          matchAdviceReply('Most useful option -> mostly on cards', advice)?.id,
          'mostly on cards');
    });

    test('treats anything else as no answer', () {
      expect(matchAdviceReply(null, advice), isNull);
      expect(matchAdviceReply('', advice), isNull);
      expect(matchAdviceReply('buy gold', advice), isNull);
    });
  });

  group('analysing a month', () {
    /// Replies with [reply] and counts how many times it was asked.
    late int calls;
    late List<String> prompts;

    void mockModel(String? reply) {
      calls = 0;
      prompts = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_localAi, (call) async {
        if (call.method != 'generate') return null;
        calls++;
        prompts.add((call.arguments as Map)['prompt'] as String);
        return reply;
      });
    }

    setUp(() => mockModel(null));

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_localAi, null);
    });

    test('with no engine it keeps the app ranking and asks nothing', () async {
      mockModel('mostly on cards');
      final result = await analyseMonth(
        profile: profile(_busyMonth),
        cache: InMemoryMonthAnalysisCache(),
      );
      expect(calls, 0);
      expect(result.chosenByModel, isFalse);
      expect(result.advice.first.id, 'living beyond the month');
      expect(result.rating.score, isNotNull);
    });

    test('asks the engine and leads with what it picked', () async {
      mockModel('mostly on cards');
      final result = await analyseMonth(
        profile: profile(_busyMonth),
        cache: InMemoryMonthAnalysisCache(),
        backend: LocalAiBackend.taracore,
      );
      expect(calls, 1);
      expect(result.chosenByModel, isTrue);
      expect(result.advice.first.id, 'mostly on cards');
      expect(result.analysedAt, isNotNull);
      // Nothing is lost: the rest of the ranking follows.
      expect(result.advice.length, greaterThan(1));
    });

    test('a silent engine costs nothing but the wait', () async {
      mockModel(null);
      final result = await analyseMonth(
        profile: profile(_busyMonth),
        cache: InMemoryMonthAnalysisCache(),
        backend: LocalAiBackend.taracore,
      );
      expect(calls, 1);
      expect(result.chosenByModel, isFalse);
      expect(result.advice.first.id, 'living beyond the month');
    });

    test('an answer that means nothing is treated as no answer', () async {
      mockModel('invest in gold');
      final result = await analyseMonth(
        profile: profile(_busyMonth),
        cache: InMemoryMonthAnalysisCache(),
        backend: LocalAiBackend.taracore,
      );
      expect(result.chosenByModel, isFalse);
      expect(result.advice.first.id, 'living beyond the month');
    });

    test('the engine is asked once, not once per visit', () async {
      // The whole point of the cache: opening My Spending again, or stepping
      // away and back, must not spend the battery saying the same thing.
      mockModel('mostly on cards');
      final cache = InMemoryMonthAnalysisCache();
      final p = profile(_busyMonth);

      final first = await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore);
      expect(calls, 1);
      expect(first.fromCache, isFalse);

      for (var visit = 0; visit < 5; visit++) {
        final again = await analyseMonth(
            profile: p, cache: cache, backend: LocalAiBackend.taracore);
        expect(again.fromCache, isTrue);
        expect(again.advice.first.id, 'mostly on cards');
        expect(again.chosenByModel, isTrue);
      }
      expect(calls, 1, reason: 'the engine was asked again on a later visit');
    });

    test('a silent engine is not pestered on every visit either', () async {
      mockModel(null);
      final cache = InMemoryMonthAnalysisCache();
      final p = profile(_busyMonth);

      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore);
      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore);
      expect(calls, 1);
    });

    test('a month that changes is looked at again', () async {
      mockModel('mostly on cards');
      final cache = InMemoryMonthAnalysisCache();

      await analyseMonth(
          profile: profile(_busyMonth),
          cache: cache,
          backend: LocalAiBackend.taracore);
      expect(calls, 1);

      // One more payment recorded in the same month.
      await analyseMonth(
        profile: profile([..._busyMonth, tx(amount: 999, at: dec(8))]),
        cache: cache,
        backend: LocalAiBackend.taracore,
      );
      expect(calls, 2);
    });

    test('switching engine gets a fresh look', () async {
      mockModel('mostly on cards');
      final cache = InMemoryMonthAnalysisCache();
      final p = profile(_busyMonth);

      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore);
      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.aicore);
      expect(calls, 2);
    });

    test('analysing again on purpose ignores the cache', () async {
      mockModel('mostly on cards');
      final cache = InMemoryMonthAnalysisCache();
      final p = profile(_busyMonth);

      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore);
      await analyseMonth(
          profile: p, cache: cache, backend: LocalAiBackend.taracore,
          force: true);
      expect(calls, 2);
    });

    test('a month with nothing to say asks nothing at all', () async {
      mockModel('mostly on cards');
      final result = await analyseMonth(
        profile: profile([tx(amount: 100, at: dec(1), type: 'Income')]),
        cache: InMemoryMonthAnalysisCache(),
        backend: LocalAiBackend.taracore,
      );
      expect(calls, 0);
      expect(result.advice, isEmpty);
      expect(result.lead, isNull);
    });

    test('the prompt the engine sees carries the real figures', () async {
      mockModel('mostly on cards');
      await analyseMonth(
          profile: profile(_busyMonth),
          cache: InMemoryMonthAnalysisCache(),
          backend: LocalAiBackend.taracore);
      expect(prompts.single, contains('Spent: ₹30,000'));
      expect(prompts.single, contains('Came in: ₹20,000'));
    });
  });

  group('the cache itself', () {
    test('a miss reads as a miss', () async {
      final cache = InMemoryMonthAnalysisCache();
      expect(await cache.read('2026-12'), isNull);
    });

    test('stores and returns what was decided', () async {
      final cache = InMemoryMonthAnalysisCache();
      final at = DateTime(2026, 12, 8, 9, 30);
      await cache.write(
          '2026-12',
          CachedAnalysis(
              fingerprint: 'abc', pickedId: 'mostly on cards', analysedAt: at));

      final back = await cache.read('2026-12');
      expect(back!.fingerprint, 'abc');
      expect(back.pickedId, 'mostly on cards');
      expect(back.analysedAt, at);
    });

    test('clears on request', () async {
      final cache = InMemoryMonthAnalysisCache();
      await cache.write(
          '2026-12',
          CachedAnalysis(
              fingerprint: 'abc', pickedId: null, analysedAt: DateTime.now()));
      await cache.clear('2026-12');
      expect(await cache.read('2026-12'), isNull);
    });

    test('survives a round trip through JSON', () {
      final at = DateTime(2026, 12, 8, 9, 30);
      final original = CachedAnalysis(
          fingerprint: 'abc', pickedId: 'late night spending', analysedAt: at);
      final back = CachedAnalysis.fromJson(original.toJson());
      expect(back!.fingerprint, 'abc');
      expect(back.pickedId, 'late night spending');
      expect(back.analysedAt, at);
    });

    test('rejects stored rubbish rather than crashing the screen', () {
      expect(CachedAnalysis.fromJson({}), isNull);
      expect(CachedAnalysis.fromJson({'fingerprint': 'abc'}), isNull);
      expect(
          CachedAnalysis.fromJson(
              {'fingerprint': 'abc', 'analysedAt': 'not a date'}),
          isNull);
    });
  });
}
