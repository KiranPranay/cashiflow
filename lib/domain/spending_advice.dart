/// What to suggest about a month, and how the on-device model is asked to
/// prioritise it.
///
/// Each piece of advice is built from [MonthProfile] — real figures, worked out
/// before any model is involved — and carries both an observation and something
/// to do about it. The model's job is to read the whole profile and say which
/// one matters most for this particular month. That is the judgement a person
/// would make and arithmetic cannot, and it is also the only part a model can
/// get wrong without the user being told a false number.
///
/// Advice that would not survive being read aloud is not generated at all. A
/// month where nothing stands out gets a short list or an empty one, because a
/// screen that always has five suggestions is a screen people stop reading.
library;

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/month_report.dart';

/// One suggestion, with the figures already in it.
class Advice {
  const Advice({
    required this.id,
    required this.observation,
    required this.action,
    required this.weight,
  });

  /// Short, stable key. This is what the model chooses between, so it reads as
  /// a few plain words rather than a sentence.
  final String id;

  /// What is true, in the user's own numbers.
  final String observation;

  /// What they could do about it. Always something concrete and within reach —
  /// never "spend less".
  final String action;

  /// How much this matters by the app's own reckoning, used to rank the list
  /// and to decide what to show when no model answers.
  final double weight;
}

/// Everything worth saying about [profile], most significant first.
List<Advice> adviceFor(MonthProfile profile) {
  final out = <Advice>[];
  final o = profile.overview;
  if (o.spent <= 0) return out;

  // ── Spending more than came in ──
  if (o.net < 0 && o.earned > 0) {
    out.add(Advice(
      id: 'living beyond the month',
      observation: 'This month spent ${formatMoney(o.net.abs(), withPaise: false)} '
          'more than it took in.',
      action: 'The gap has to come from savings or a card. Worth finding '
          '${formatMoney(o.net.abs() / o.daysInThisMonth, withPaise: false)} a '
          'day of it before the month closes.',
      weight: 3.0,
    ));
  }

  // ── Nothing kept, though the month was in the black ──
  final saved = profile.savingsRate;
  if (saved != null && saved >= 0 && saved < 0.1 && o.earned > 0) {
    out.add(Advice(
      id: 'nothing set aside',
      observation: 'Only ${(saved * 100).round()}% of what came in was kept — '
          '${formatMoney(o.net, withPaise: false)} of '
          '${formatMoney(o.earned, withPaise: false)}.',
      action: 'Moving a set amount out on the day you are paid is the one '
          'change that works without tracking anything. Even '
          '${formatMoney(o.earned * 0.1, withPaise: false)} a month is '
          '${formatMoney(o.earned * 1.2, withPaise: false)} a year.',
      weight: 2.6,
    ));
  }

  // ── Running well above a usual month ──
  final versus = profile.againstUsual;
  if (versus != null && versus >= 0.2) {
    out.add(Advice(
      id: 'above a usual month',
      observation: 'Spending is ${(versus * 100).round()}% above a usual '
          'month — ${formatMoney(o.spent, withPaise: false)} against a usual '
          '${formatMoney(profile.usualSpend!, withPaise: false)}.',
      action: 'One or two categories usually explain the whole gap. The '
          'breakdown below is sorted so the culprit is at the top.',
      // Clamped, because this ratio has no ceiling. A month running 400% over
      // a quiet one would otherwise outrank spending more than came in, and
      // being over budget is never the bigger fact than being in the red.
      weight: 1.0 + versus.clamp(0.0, 1.0),
    ));
  }

  // ── A category that jumped ──
  if (profile.jumps.isNotEmpty) {
    final jump = profile.jumps.first;
    if (jump.before > 0 && jump.ratio >= 0.5 && jump.change > 500) {
      out.add(Advice(
        id: 'category jumped',
        observation: '${jump.name} went from '
            '${formatMoney(jump.before, withPaise: false)} last month to '
            '${formatMoney(jump.now, withPaise: false)} this month.',
        action: 'Worth a look at whether that is a one-off or the new normal — '
            'if it holds, it is '
            '${formatMoney(jump.change * 12, withPaise: false)} a year.',
        weight: 1.2 + jump.ratio.clamp(0.0, 1.0),
      ));
    }
  }

  // ── One category dominating ──
  //
  // Only worth raising when there was a choice about it. "90% of your month
  // went on Bills & Utilities, try spending a tenth less" is not advice, it is
  // an insult to someone who just paid their rent.
  final top = profile.categories
      .where((c) => c.categoryId != null && needOf(c.name) != SpendNeed.essential)
      .toList();
  if (top.isNotEmpty) {
    final first = top.first;
    if (first.share >= 0.35) {
      out.add(Advice(
        id: 'one category dominates',
        observation: '${(first.share * 100).round()}% of the month went on '
            '${first.name} — ${formatMoney(first.amount, withPaise: false)} '
            'across ${first.count} payments.',
        action: 'A tenth off this one category is '
            '${formatMoney(first.amount * 0.1, withPaise: false)} a month, '
            'which is more than trimming everything else at once.',
        weight: 0.8 + first.share,
      ));
    }
  }

  // ── Borrowed money doing the spending ──
  if (profile.cardShare >= 0.4) {
    out.add(Advice(
      id: 'mostly on cards',
      observation: '${(profile.cardShare * 100).round()}% of the month went '
          'out on a credit card — '
          '${formatMoney(o.spent * profile.cardShare, withPaise: false)}.',
      action: 'That is borrowed with a date attached. Paying it in full this '
          'cycle costs nothing; carrying it is the most expensive money most '
          'people borrow.',
      weight: 1.0 + profile.cardShare,
    ));
  }

  // ── The small ones, which only add up in aggregate ──
  if (profile.smallSpendCount >= 10 &&
      profile.smallSpendTotal >= o.spent * 0.15) {
    out.add(Advice(
      id: 'small payments add up',
      observation: '${profile.smallSpendCount} payments of '
          '${formatMoney(kSmallSpendCeiling, withPaise: false)} or less came '
          'to ${formatMoney(profile.smallSpendTotal, withPaise: false)}.',
      action: 'None of these felt like spending at the time, which is exactly '
          'why they are worth seeing together — they are '
          '${(profile.smallSpendTotal / o.spent * 100).round()}% of the month.',
      weight: 1.0 + profile.smallSpendTotal / o.spent,
    ));
  }

  // ── Late-night spending ──
  final lateNight = profile.byTime
      .where((s) => s.label == SpendTime.lateNight.label)
      .firstOrNull;
  if (lateNight != null && lateNight.share >= 0.2 && lateNight.count >= 3) {
    out.add(Advice(
      id: 'late night spending',
      observation: '${(lateNight.share * 100).round()}% of the month was spent '
          'between 10pm and 5am — '
          '${formatMoney(lateNight.amount, withPaise: false)} across '
          '${lateNight.count} payments.',
      action: 'Late purchases are the ones most often regretted. Taking the '
          'card off the apps you use at night costs nothing and removes the '
          'decision entirely.',
      weight: 0.9 + lateNight.share,
    ));
  }

  // ── Weekends carrying the month ──
  if (profile.weekendShare >= 0.45) {
    out.add(Advice(
      id: 'weekends carry the month',
      observation: '${(profile.weekendShare * 100).round()}% of the month was '
          'spent at weekends — two days in seven.',
      action: 'Deciding what the weekend costs before it starts works far '
          'better than adding it up afterwards.',
      weight: 0.7 + profile.weekendShare,
    ));
  }

  // ── Subscriptions and other standing payments ──
  final standing =
      profile.recurring.where((r) => r.thisMonth > 0).toList();
  if (standing.length >= 3) {
    final cost = standing.fold<double>(0, (s, r) => s + r.thisMonth);
    out.add(Advice(
      id: 'standing payments',
      observation: '${standing.length} payees are paid most months, costing '
          '${formatMoney(cost, withPaise: false)} this month.',
      action: 'These renew whether or not they are used, so they are the '
          'easiest money to get back — '
          '${formatMoney(cost * 12, withPaise: false)} a year between them.',
      weight: 0.6 + (cost / o.spent).clamp(0.0, 1.0),
    ));
  }

  // ── One payee taking a large share ──
  if (profile.payees.isNotEmpty) {
    final payee = profile.payees.first;
    final share = payee.amount / o.spent;
    if (share >= 0.25 && payee.count > 1) {
      out.add(Advice(
        id: 'one payee dominates',
        observation: '${payee.name} took '
            '${formatMoney(payee.amount, withPaise: false)} over '
            '${payee.count} payments — ${(share * 100).round()}% of the month.',
        action: 'At '
            '${formatMoney(payee.amount / payee.count, withPaise: false)} a '
            'time, this is a habit rather than a decision. Those are the ones '
            'worth choosing deliberately.',
        weight: 0.6 + share,
      ));
    }
  }

  // ── Heading for a record ──
  // The month in progress cannot be its own record to beat, so it is dropped
  // before looking for the highest.
  final earlier = profile.trend.take(profile.trend.length - 1);
  if (o.isPartial && earlier.isNotEmpty) {
    final busiest =
        earlier.map((m) => m.spent).fold<double>(0, (a, b) => a > b ? a : b);
    // A tenth clear of the old high, so a month merely level with it does not
    // get called a record.
    if (busiest > 0 && o.projected > busiest * 1.1) {
      out.add(Advice(
        id: 'heading for a record',
        observation: 'At '
            '${formatMoney(o.dailyAverage, withPaise: false)} a day this month '
            'ends near ${formatMoney(o.projected, withPaise: false)}, past the '
            '${formatMoney(busiest, withPaise: false)} that was the highest so '
            'far.',
        action: 'There are ${o.daysInThisMonth - o.daysElapsed} days left. '
            'Holding to '
            '${formatMoney(busiest / o.daysInThisMonth, withPaise: false)} a '
            'day from here keeps it off the record.',
        weight: 1.4,
      ));
    }
  }

  // ── The records themselves ──
  if (profile.uncategorisedShare >= 0.2) {
    out.add(Advice(
      id: 'unlabelled spending',
      observation: '${(profile.uncategorisedShare * 100).round()}% of the '
          'month — '
          '${formatMoney(o.spent * profile.uncategorisedShare, withPaise: false)} '
          '— has no category on it.',
      action: 'Everything above is only as good as the labels under it. '
          'Sorting these is the one thing that makes the rest of this screen '
          'worth trusting.',
      weight: 0.5 + profile.uncategorisedShare,
    ));
  }

  if (o.awaitingReview > 0 && o.awaitingReview >= o.spent * 0.1) {
    out.add(Advice(
      id: 'waiting to be checked',
      observation: '${formatMoney(o.awaitingReview, withPaise: false)} of '
          'captured spending has not been confirmed, so it is not in any '
          'figure here.',
      action: 'Clearing the inbox is what makes this month final. Until then '
          'the total is a floor, not the answer.',
      weight: 0.5 + (o.awaitingReview / o.spent).clamp(0.0, 1.0),
    ));
  }

  if (profile.guessedShare >= 0.3) {
    out.add(Advice(
      id: 'guessed categories',
      observation: '${(profile.guessedShare * 100).round()}% of the month sits '
          'under a category the app guessed and nobody confirmed.',
      action: 'Correcting a guess teaches the keyword list, so the same payee '
          'is right next time without being asked.',
      weight: 0.4 + profile.guessedShare,
    ));
  }

  out.sort((a, b) => b.weight.compareTo(a.weight));
  return out;
}

/// The profile put to the on-device model, as plain lines of text.
///
/// This is the part that earns the model its place: it is handed the whole
/// shape of the month — categories, payees, time of day, needs against wants,
/// whose money it was, how good the records are — and asked which single piece
/// of advice fits it best. Every number in the prompt was computed from the
/// ledger, and the answer is constrained to the ids, so the worst a bad answer
/// can do is offer true advice about the wrong thing.
String buildAnalysisPrompt(MonthProfile profile, List<Advice> candidates) {
  final o = profile.overview;
  final buffer = StringBuffer()
    ..writeln('One person\'s spending for a single month, already totalled up.')
    ..writeln()
    ..writeln('Spent: ${formatMoney(o.spent, withPaise: false)} '
        'over ${o.transactionCount} payments')
    ..writeln('Came in: ${formatMoney(o.earned, withPaise: false)}');

  final saved = profile.savingsRate;
  if (saved != null) {
    buffer.writeln('Kept: ${(saved * 100).round()}% of what came in');
  }
  final versus = profile.againstUsual;
  if (versus != null) {
    buffer.writeln('Against a usual month: '
        '${versus >= 0 ? '+' : ''}${(versus * 100).round()}%');
  }

  if (profile.categories.isNotEmpty) {
    buffer.writeln();
    buffer.writeln('Where it went:');
    for (final c in profile.categories.take(5)) {
      buffer.writeln('- ${c.name}: '
          '${formatMoney(c.amount, withPaise: false)} '
          '(${(c.share * 100).round()}%, ${c.count} payments)');
    }
  }

  if (profile.payees.isNotEmpty) {
    buffer.writeln();
    buffer.writeln('Who it went to:');
    for (final p in profile.payees.take(4)) {
      buffer.writeln('- ${p.name}: '
          '${formatMoney(p.amount, withPaise: false)} (${p.count} payments)');
    }
  }

  if (profile.byTime.isNotEmpty) {
    buffer.writeln();
    buffer.writeln('When it went:');
    for (final t in profile.byTime) {
      buffer.writeln('- ${t.label}: ${(t.share * 100).round()}%');
    }
  }

  buffer.writeln();
  final discretionary = profile.discretionaryShare;
  if (discretionary != null) {
    buffer.writeln('Freely chosen rather than owed: '
        '${(discretionary * 100).round()}% of sorted spending');
  }
  buffer
    ..writeln('On a credit card: ${(profile.cardShare * 100).round()}%')
    ..writeln('At weekends: ${(profile.weekendShare * 100).round()}%')
    ..writeln('Payments of '
        '${formatMoney(kSmallSpendCeiling, withPaise: false)} or less: '
        '${profile.smallSpendCount}, totalling '
        '${formatMoney(profile.smallSpendTotal, withPaise: false)}')
    ..writeln('Unlabelled: ${(profile.uncategorisedShare * 100).round()}%');

  buffer
    ..writeln()
    ..writeln('Each option below is true of this month.')
    ..writeln('Pick the single one that would help this person most.')
    ..writeln('Answer with one option key exactly as written.')
    ..writeln();
  for (final c in candidates) {
    buffer.writeln('- ${c.id}: ${c.observation}');
  }
  buffer
    ..writeln()
    ..write('Most useful option ->');
  return buffer.toString();
}

/// Matches the model's answer back to a candidate.
///
/// With a choice grammar the reply is already one of the ids, but a backend
/// without grammar support may pad or paraphrase, so the comparison stays
/// forgiving. Anything that does not clearly match counts as no answer, and
/// the caller keeps its own ranking.
Advice? matchAdviceReply(String? reply, List<Advice> candidates) {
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
