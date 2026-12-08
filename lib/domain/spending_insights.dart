/// The observations My Spending can lead with, and how they are ranked.
///
/// Every figure in an observation is computed here, from the ledger. The
/// on-device model's only job is to say which of them is worth reading first —
/// a short multiple choice, which is the shape small models handle well, and
/// the same division of labour the category screener uses: the rules do the
/// arithmetic, the model does the judgement call.
///
/// That is deliberate and not a limitation to work around. A model that writes
/// the sentence can get the number wrong, and a wrong number in a money app is
/// worse than a dull one. A model that picks between sentences the app already
/// wrote cannot.
library;

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/spending.dart';

/// One thing worth saying about a month.
class SpendingInsight {
  const SpendingInsight({
    required this.id,
    required this.headline,
    required this.detail,
    required this.weight,
  });

  /// Short, stable key. This is what the model is asked to choose between, so
  /// it is kept to a few plain words rather than a sentence.
  final String id;

  /// The line the user reads. Built from real figures.
  final String headline;

  /// A sentence of context under the headline.
  final String detail;

  /// How much this matters, by the app's own reckoning. Used to rank the
  /// candidates and to decide what to lead with when no model answers.
  final double weight;
}

/// How far from last month counts as worth remarking on at all.
const double _kNotableChange = 0.15;

/// What a single category has to take before it is called out.
const double _kDominantShare = 0.4;

/// The observations that hold true for this month, most significant first.
///
/// Returns an empty list when there is genuinely nothing to say — a month with
/// two payments in it does not need a headline, and inventing one would teach
/// the user to ignore the card.
List<SpendingInsight> candidateInsights({
  required MonthOverview overview,
  required List<CategorySpend> byCategory,
  required List<MerchantSpend> payees,
  required List<MonthSpend> trend,
}) {
  final insights = <SpendingInsight>[];

  if (overview.spent <= 0) return insights;

  // ── Spending up or down against last month ──
  final change = overview.changeOnLastMonth;
  if (change != null && change.abs() >= _kNotableChange) {
    final percent = (change.abs() * 100).round();
    final up = change > 0;
    insights.add(SpendingInsight(
      id: up ? 'spending up' : 'spending down',
      headline: up
          ? 'Spending is up $percent% on last month'
          : 'Spending is down $percent% on last month',
      detail: '${formatMoney(overview.spent, withPaise: false)} so far, '
          'against ${formatMoney(overview.previousSpent, withPaise: false)} '
          'last month.',
      // A bigger swing is more worth leading with, and an increase is worth
      // slightly more than a fall: it is the one that needs acting on.
      weight: change.abs() * (up ? 1.2 : 1.0),
    ));
  }

  // ── One category taking most of the month ──
  if (byCategory.isNotEmpty) {
    final top = byCategory.first;
    if (top.share >= _kDominantShare && top.categoryId != null) {
      insights.add(SpendingInsight(
        id: 'one category',
        headline: '${(top.share * 100).round()}% of this month went on '
            '${top.name}',
        detail: '${formatMoney(top.amount, withPaise: false)} across '
            '${top.count} ${top.count == 1 ? 'payment' : 'payments'}.',
        weight: top.share,
      ));
    }
  }

  // ── Spending more than came in ──
  if (overview.net < 0 && overview.earned > 0) {
    insights.add(SpendingInsight(
      id: 'spent more than earned',
      headline: 'This month has spent more than it took in',
      detail: '${formatMoney(overview.spent, withPaise: false)} out against '
          '${formatMoney(overview.earned, withPaise: false)} in — '
          '${formatMoney(overview.net.abs(), withPaise: false)} short.',
      // Being in the red outranks a percentage swing: it is the one fact here
      // that is true regardless of what last month looked like.
      weight: 1.5,
    ));
  }

  // ── On course to beat the record ──
  final earlier = trend.length > 1
      ? trend.sublist(0, trend.length - 1).where((m) => m.spent > 0)
      : const <MonthSpend>[];
  if (overview.isPartial && earlier.isNotEmpty) {
    final busiest =
        earlier.map((m) => m.spent).reduce((a, b) => a > b ? a : b);
    if (overview.projected > busiest && busiest > 0) {
      insights.add(SpendingInsight(
        id: 'heading for a record',
        headline: 'On course for the highest month in '
            '${trend.length} months',
        detail: 'At today\'s pace this month ends near '
            '${formatMoney(overview.projected, withPaise: false)}; the '
            'busiest so far was '
            '${formatMoney(busiest, withPaise: false)}.',
        weight: 1.3,
      ));
    }
  }

  // ── A single payee taking a large share ──
  if (payees.isNotEmpty && overview.spent > 0) {
    final top = payees.first;
    final share = top.amount / overview.spent;
    if (share >= 0.3 && top.count > 1) {
      insights.add(SpendingInsight(
        id: 'one payee',
        headline: '${top.name} took '
            '${formatMoney(top.amount, withPaise: false)} this month',
        detail: 'Across ${top.count} payments — '
            '${(share * 100).round()}% of everything spent.',
        weight: share,
      ));
    }
  }

  // ── Spending nobody has checked ──
  if (overview.awaitingReview > 0 &&
      overview.awaitingReview >= overview.spent * 0.1) {
    insights.add(SpendingInsight(
      id: 'waiting to be checked',
      headline: '${formatMoney(overview.awaitingReview, withPaise: false)} is '
          'waiting to be checked',
      detail: 'It is not in this month\'s total yet. Confirming it in the '
          'inbox will change these figures.',
      weight: overview.awaitingReview / overview.spent,
    ));
  }

  insights.sort((a, b) => b.weight.compareTo(a.weight));
  return insights;
}

/// The prompt put to the on-device model.
///
/// It is asked to choose, never to write: the options are the headlines the app
/// has already built out of real figures, so whatever comes back is a sentence
/// that was true before the model saw it.
String buildInsightPrompt(List<SpendingInsight> candidates) {
  final buffer = StringBuffer()
    ..writeln('These are all true facts about one person\'s spending this '
        'month.')
    ..writeln('Pick the single one that is most useful to show them first.')
    ..writeln('Answer with one option exactly as written.')
    ..writeln();
  for (final c in candidates) {
    buffer.writeln('- ${c.id}: ${c.headline}');
  }
  buffer
    ..writeln()
    ..write('Most useful option ->');
  return buffer.toString();
}

/// Matches the model's answer back to a candidate.
///
/// With a choice grammar the reply is already one of the ids, but a backend
/// without grammar support may pad or paraphrase it, so the comparison stays
/// forgiving. Anything that does not clearly match means no answer, and the
/// caller keeps its own ranking.
SpendingInsight? matchInsightReply(
    String? reply, List<SpendingInsight> candidates) {
  if (reply == null) return null;
  final said = reply.trim().toLowerCase();
  if (said.isEmpty) return null;

  for (final c in candidates) {
    if (said == c.id) return c;
  }
  for (final c in candidates) {
    if (said.contains(c.id)) return c;
  }
  return null;
}
