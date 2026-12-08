import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/insight_picker.dart';
import 'package:cashi_flow/domain/spending.dart';
import 'package:cashi_flow/domain/spending_insights.dart';

MonthOverview _overview({
  double spent = 10000,
  double earned = 40000,
  double previousSpent = 10000,
  int daysElapsed = 10,
  int daysInThisMonth = 31,
  double awaitingReview = 0,
  int transactionCount = 12,
}) =>
    MonthOverview(
      month: DateTime(2026, 12),
      spent: spent,
      earned: earned,
      previousSpent: previousSpent,
      daysElapsed: daysElapsed,
      daysInThisMonth: daysInThisMonth,
      awaitingReview: awaitingReview,
      transactionCount: transactionCount,
    );

CategorySpend _cat(String name, double amount, double share, {String? id}) =>
    CategorySpend(
      categoryId: id ?? name.toLowerCase(),
      name: name,
      amount: amount,
      count: 3,
      share: share,
    );

MonthSpend _month(int month, double spent) =>
    MonthSpend(month: DateTime(2026, month), spent: spent, earned: 0);

List<SpendingInsight> _insights({
  MonthOverview? overview,
  List<CategorySpend> byCategory = const [],
  List<MerchantSpend> payees = const [],
  List<MonthSpend> trend = const [],
}) =>
    candidateInsights(
      overview: overview ?? _overview(),
      byCategory: byCategory,
      payees: payees,
      trend: trend,
    );

void main() {
  group('candidates', () {
    test('a month with nothing spent has nothing to say', () {
      expect(_insights(overview: _overview(spent: 0)), isEmpty);
    });

    test('says nothing when the month looks like the last one', () {
      // A 2% drift is noise. Leading with it would teach the user to ignore
      // the card entirely.
      final rows = _insights(
          overview: _overview(spent: 10200, previousSpent: 10000));
      expect(rows.where((i) => i.id.startsWith('spending')), isEmpty);
    });

    test('calls out a real change against last month', () {
      final up = _insights(
          overview: _overview(spent: 15000, previousSpent: 10000));
      final rise = up.firstWhere((i) => i.id == 'spending up');
      expect(rise.headline, 'Spending is up 50% on last month');
      expect(rise.detail, contains('₹15,000'));
      expect(rise.detail, contains('₹10,000'));

      final down = _insights(
          overview: _overview(spent: 5000, previousSpent: 10000));
      expect(down.any((i) => i.id == 'spending down'), isTrue);
    });

    test('calls out one category taking most of the month', () {
      final rows = _insights(byCategory: [
        _cat('Food & Dining', 6000, 0.6),
        _cat('Transport', 4000, 0.4),
      ]);
      final one = rows.firstWhere((i) => i.id == 'one category');
      expect(one.headline, '60% of this month went on Food & Dining');
    });

    test('does not call out uncategorised spending as a category', () {
      // "41% went on Uncategorised" tells the user nothing about their money.
      final rows = _insights(byCategory: [
        const CategorySpend(
            categoryId: null,
            name: kUncategorisedLabel,
            amount: 8000,
            count: 9,
            share: 0.8),
      ]);
      expect(rows.any((i) => i.id == 'one category'), isFalse);
    });

    test('a month in the red outranks a percentage swing', () {
      final rows = _insights(
          overview: _overview(spent: 50000, earned: 40000, previousSpent: 45000));
      expect(rows.first.id, 'spent more than earned');
      expect(rows.first.detail, contains('₹10,000 short'));
    });

    test('warns when the pace beats every month on the chart', () {
      final rows = _insights(
        overview: _overview(spent: 20000, daysElapsed: 10, previousSpent: 20000),
        trend: [_month(10, 30000), _month(11, 20000), _month(12, 20000)],
      );
      // 20,000 over 10 days projects to 62,000, past the 30,000 record.
      final record = rows.firstWhere((i) => i.id == 'heading for a record');
      expect(record.headline, contains('highest month'));
      expect(record.detail, contains('₹30,000'));
    });

    test('no record warning once the month is over', () {
      final rows = _insights(
        overview: _overview(
            spent: 60000, daysElapsed: 31, daysInThisMonth: 31, earned: 90000),
        trend: [_month(11, 20000), _month(12, 60000)],
      );
      expect(rows.any((i) => i.id == 'heading for a record'), isFalse);
    });

    test('calls out a payee taking a large share, but only if repeated', () {
      final repeated = _insights(
        overview: _overview(spent: 10000),
        payees: [const MerchantSpend(name: 'SWIGGY', amount: 4000, count: 7)],
      );
      final payee = repeated.firstWhere((i) => i.id == 'one payee');
      expect(payee.headline, 'SWIGGY took ₹4,000 this month');
      expect(payee.detail, contains('40%'));

      // A single large purchase is not a habit, so it is not news.
      final once = _insights(
        overview: _overview(spent: 10000),
        payees: [const MerchantSpend(name: 'CROMA', amount: 9000, count: 1)],
      );
      expect(once.any((i) => i.id == 'one payee'), isFalse);
    });

    test('mentions unchecked captures when they are big enough to matter', () {
      final big = _insights(
          overview: _overview(spent: 10000, awaitingReview: 3000));
      expect(big.any((i) => i.id == 'waiting to be checked'), isTrue);

      final trivial = _insights(
          overview: _overview(spent: 10000, awaitingReview: 50));
      expect(trivial.any((i) => i.id == 'waiting to be checked'), isFalse);
    });

    test('comes back ranked, most significant first', () {
      final rows = _insights(
        overview: _overview(spent: 50000, earned: 40000, previousSpent: 25000),
        byCategory: [_cat('Shopping', 30000, 0.6)],
      );
      expect(rows.length, greaterThan(1));
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i - 1].weight, greaterThanOrEqualTo(rows[i].weight));
      }
    });
  });

  group('the prompt put to the model', () {
    final candidates = _insights(
      overview: _overview(spent: 15000, previousSpent: 10000),
      byCategory: [_cat('Food & Dining', 9000, 0.6)],
    );

    test('offers every candidate and asks for one of them verbatim', () {
      final prompt = buildInsightPrompt(candidates);
      for (final c in candidates) {
        expect(prompt, contains(c.id));
        expect(prompt, contains(c.headline));
      }
      expect(prompt, contains('exactly as written'));
    });

    test('does not ask the model to produce any figure of its own', () {
      // The whole safeguard: the model chooses between sentences that were
      // already true, so it has no opportunity to invent a number.
      final prompt = buildInsightPrompt(candidates);
      expect(prompt.toLowerCase(), contains('pick'));
      expect(prompt.toLowerCase(), isNot(contains('calculate')));
      expect(prompt.toLowerCase(), isNot(contains('estimate')));
    });
  });

  group('reading the answer back', () {
    final candidates = _insights(
      overview: _overview(spent: 15000, previousSpent: 10000),
      byCategory: [_cat('Food & Dining', 9000, 0.6)],
    );

    test('matches an exact key', () {
      expect(matchInsightReply('one category', candidates)?.id, 'one category');
    });

    test('forgives padding from a backend without a choice grammar', () {
      expect(matchInsightReply('  One Category  ', candidates)?.id,
          'one category');
      expect(
          matchInsightReply(
                  'The most useful option -> one category', candidates)
              ?.id,
          'one category');
    });

    test('treats anything unrecognisable as no answer', () {
      expect(matchInsightReply(null, candidates), isNull);
      expect(matchInsightReply('', candidates), isNull);
      expect(matchInsightReply('buy more shares', candidates), isNull);
    });
  });

  group('picking the lead', () {
    test('nothing to say means no card', () async {
      expect(await pickLeadInsight(candidates: const []), isNull);
    });

    test('with no engine the app keeps its own ranking', () async {
      final candidates = _insights(
        overview: _overview(spent: 50000, earned: 40000, previousSpent: 25000),
        byCategory: [_cat('Shopping', 30000, 0.6)],
      );
      final lead = await pickLeadInsight(candidates: candidates);
      expect(lead!.insight.id, candidates.first.id);
      expect(lead.chosenByModel, isFalse);
    });

    test('a single candidate is not put to a model at all', () async {
      // There is nothing to choose between, so spending a model's time on it
      // would only delay the card.
      final one = _insights(
          overview: _overview(spent: 15000, previousSpent: 10000));
      expect(one.length, 1);
      final lead = await pickLeadInsight(candidates: one);
      expect(lead!.chosenByModel, isFalse);
    });
  });
}
