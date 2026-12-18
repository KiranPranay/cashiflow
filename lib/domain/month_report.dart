/// A full picture of one month: not just what it cost, but the shape of it.
///
/// The headline figures on My Spending answer "how much". This answers the
/// questions that actually change behaviour — what it went on, who to, at what
/// time of day, on whose money, how much of it was the same few payments over
/// and over, and how much of it the app is not even sure about.
///
/// Everything here is computed from the ledger. None of it is estimated, and
/// none of it is produced by a model: the on-device model is given this profile
/// to read and asked which part of it matters most, which is a judgement call
/// rather than an arithmetic one. See `spending_advice.dart`.
library;

import 'package:cashi_flow/core/digest.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/spending.dart';

/// Payments at or under this are the ones that do not feel like spending at the
/// time. They are worth counting together because that is the only way they are
/// ever noticed.
const double kSmallSpendCeiling = 200;

/// A payee seen in at least this many distinct months is treated as recurring
/// rather than a one-off. Two could be coincidence; three is a habit.
const int kRecurringMonths = 3;

/// When the money went out.
///
/// Late-night spending is singled out because it behaves differently from the
/// rest — it is where impulse purchases cluster — and because it is something
/// the user can recognise in themselves, which a category total is not.
enum SpendTime {
  morning('Morning', '5am–12pm'),
  afternoon('Afternoon', '12pm–5pm'),
  evening('Evening', '5pm–10pm'),
  lateNight('Late night', '10pm–5am');

  const SpendTime(this.label, this.hours);

  final String label;
  final String hours;
}

SpendTime spendTimeOf(DateTime at) {
  final h = at.hour;
  if (h >= 5 && h < 12) return SpendTime.morning;
  if (h >= 12 && h < 17) return SpendTime.afternoon;
  if (h >= 17 && h < 22) return SpendTime.evening;
  return SpendTime.lateNight;
}

/// Whether a category is something the month had to pay or chose to.
///
/// Deliberately conservative. Category names are the user's own words, so this
/// recognises a handful of clear cases and calls everything else [mixed] rather
/// than guessing — including "Food & Dining", which lumps a grocery run in with
/// a restaurant bill and so cannot honestly be called either. [mixed] is
/// excluded from the ratio rather than split down the middle, because a made-up
/// split would read as a fact.
enum SpendNeed { essential, discretionary, mixed }

const Map<SpendNeed, List<String>> _needWords = {
  SpendNeed.essential: [
    'bill', 'utilit', 'rent', 'grocer', 'medical', 'health', 'pharmac',
    'fuel', 'petrol', 'transport', 'commut', 'education', 'school', 'tuition',
    'insurance', 'emi', 'loan', 'tax', 'childcare', 'maintenance',
  ],
  SpendNeed.discretionary: [
    'shopping', 'entertainment', 'subscription', 'hobby', 'gift', 'game',
    'movie', 'dining out', 'eating out', 'alcohol', 'tobacco', 'gadget',
    'apparel', 'cloth', 'beauty', 'salon', 'travel', 'holiday', 'vacation',
  ],
};

/// Which bucket a category name falls in.
SpendNeed needOf(String categoryName) {
  final lower = categoryName.toLowerCase();
  for (final entry in _needWords.entries) {
    if (entry.value.any(lower.contains)) return entry.key;
  }
  return SpendNeed.mixed;
}

/// A slice of the month, used for time bands and need buckets alike.
class SpendSlice {
  const SpendSlice({
    required this.label,
    required this.amount,
    required this.count,
    required this.share,
  });

  final String label;
  final double amount;
  final int count;

  /// Fraction of the month's spending, 0..1.
  final double share;
}

/// A payee the user pays most months.
class RecurringPayee {
  const RecurringPayee({
    required this.name,
    required this.monthsSeen,
    required this.thisMonth,
  });

  final String name;

  /// How many distinct months it appeared in, across the window examined.
  final int monthsSeen;

  /// What it cost this month.
  final double thisMonth;
}

/// A category that moved sharply against last month.
class CategoryJump {
  const CategoryJump({
    required this.name,
    required this.now,
    required this.before,
  });

  final String name;
  final double now;
  final double before;

  double get change => now - before;

  /// Change as a fraction of last month. Only meaningful when [before] > 0.
  double get ratio => before <= 0 ? 0 : change / before;
}

/// The shape of one month's spending.
class MonthProfile {
  const MonthProfile({
    required this.overview,
    required this.categories,
    required this.payees,
    required this.trend,
    required this.byTime,
    required this.byNeed,
    required this.weekendShare,
    required this.smallSpendTotal,
    required this.smallSpendCount,
    required this.largestSingle,
    required this.largestSinglePayee,
    required this.recurring,
    required this.cardShare,
    required this.uncategorisedShare,
    required this.guessedShare,
    required this.jumps,
    required this.usualSpend,
    this.handling = const [],
  });

  final MonthOverview overview;

  /// Each arrangement for handling money that moved this month, busiest
  /// first. Empty unless the user has marked a category as pass-through.
  final List<HandlingGroup> handling;

  /// What every arrangement together cost over the month, billed fees and
  /// deducted ones alike.
  double get handlingCost =>
      handling.fold<double>(0, (sum, g) => sum + g.cost);

  /// What moved through them all.
  double get handlingGross =>
      handling.fold<double>(0, (sum, g) => sum + g.gross);

  final List<CategorySpend> categories;
  final List<MerchantSpend> payees;
  final List<MonthSpend> trend;

  /// Spending split by time of day, busiest first.
  final List<SpendSlice> byTime;

  /// Spending split into what the month had to pay and what it chose to.
  /// Excludes anything whose category is [SpendNeed.mixed].
  final List<SpendSlice> byNeed;

  /// Share of the month's spending that happened on a Saturday or Sunday —
  /// two days in seven, so anything far above 2/7 is worth seeing.
  final double weekendShare;

  final double smallSpendTotal;
  final int smallSpendCount;

  final double largestSingle;
  final String largestSinglePayee;

  /// Payees paid in at least [kRecurringMonths] distinct months, costliest
  /// this month first.
  final List<RecurringPayee> recurring;

  /// Share of the month's spending that went out on a credit card — borrowed
  /// money with a date attached, which is not the same as money held.
  final double cardShare;

  /// Share with no category on it at all.
  final double uncategorisedShare;

  /// Share whose category was guessed and never confirmed, so the breakdown
  /// above is only as good as those guesses.
  final double guessedShare;

  /// Categories that moved most against last month, biggest rise first.
  final List<CategoryJump> jumps;

  /// What a month usually costs: the median of the earlier months on the
  /// chart, ignoring empty ones. Null when there is no history to speak of.
  ///
  /// A median rather than a mean, so one unusual month does not redefine
  /// "usual" — which is exactly what an average does and why it reads wrong.
  final double? usualSpend;

  /// Share of what came in that was kept. Null when nothing came in, because
  /// a rate against zero income is not a rate.
  double? get savingsRate =>
      overview.earned <= 0 ? null : overview.net / overview.earned;

  /// How this month compares with [usualSpend], as a fraction. Null without
  /// history.
  double? get againstUsual {
    final usual = usualSpend;
    if (usual == null || usual <= 0) return null;
    return (overview.spent - usual) / usual;
  }

  /// Share of classified spending that was discretionary. Null when too little
  /// is classified for the figure to mean anything.
  double? get discretionaryShare {
    final classified = byNeed.fold<double>(0, (s, e) => s + e.amount);
    if (classified <= 0 || overview.spent <= 0) return null;
    // Under half the month classified and the ratio says more about the
    // category names than about the spending.
    if (classified / overview.spent < 0.5) return null;
    final discretionary = byNeed
        .where((e) => e.label == SpendNeed.discretionary.name)
        .fold<double>(0, (s, e) => s + e.amount);
    return discretionary / classified;
  }
}

/// Builds the profile for the month containing [now].
MonthProfile profileFor({
  required List<TransactionModel> transactions,
  required List<CategoryModel> categories,
  required List<AccountModel> accounts,
  required DateTime now,
  int trendMonths = 6,
  double? fallbackChargeRate,
}) {
  // Derived here rather than taken as an argument: the categories are already
  // on hand, so the rules cannot drift out of step with the names they go with.
  final rules = PassThroughRules.from(categories);
  final overview = overviewFor(transactions, now: now, rules: rules);
  final trend = monthlySpend(transactions,
      upTo: now, months: trendMonths, rules: rules);
  final monthStart = startOfMonth(now);
  final monthEnd = monthBefore(now, -1);
  final lastStart = monthBefore(now, 1);

  final categoryRows = spendByCategory(transactions, categories,
      from: monthStart, to: monthEnd);
  final payeeRows =
      topMerchants(transactions,
          from: monthStart, to: monthEnd, limit: 5, rules: rules);

  final creditAccounts = {
    for (final a in accounts.where(isCreditAccount)) a.id,
  };
  final categoryNames = {for (final c in categories) c.id: c.name};

  final timeTotals = <SpendTime, double>{};
  final timeCounts = <SpendTime, int>{};
  final needTotals = <SpendNeed, double>{};
  final needCounts = <SpendNeed, int>{};

  var weekend = 0.0;
  var smallTotal = 0.0;
  var smallCount = 0;
  var largest = 0.0;
  var largestPayee = '';
  var card = 0.0;
  var uncategorised = 0.0;
  var guessed = 0.0;
  final total = overview.spent;

  // Payee name -> the months it was seen in, across the whole trend window.
  final payeeMonths = <String, Set<String>>{};
  final payeeThisMonth = <String, double>{};
  final windowStart = monthBefore(now, trendMonths - 1);

  final lastMonthByCategory = <String, double>{};

  for (final tx in transactions) {
    if (!countsAsSpending(tx, rules: rules)) continue;
    final at = tx.timestamp;

    // Last month's category totals, for the jump comparison.
    if (!at.isBefore(lastStart) && at.isBefore(monthStart)) {
      final name = categoryNames[tx.categoryId];
      if (name != null) {
        lastMonthByCategory[name] = (lastMonthByCategory[name] ?? 0) + tx.amount;
      }
    }

    // Recurrence is judged across the whole window, not just this month.
    if (!at.isBefore(windowStart) && at.isBefore(monthEnd)) {
      final name = tx.title.trim();
      if (name.isNotEmpty) {
        final key = name.toLowerCase();
        (payeeMonths[key] ??= <String>{}).add('${at.year}-${at.month}');
      }
    }

    if (at.isBefore(monthStart) || !at.isBefore(monthEnd)) continue;

    final band = spendTimeOf(at);
    timeTotals[band] = (timeTotals[band] ?? 0) + tx.amount;
    timeCounts[band] = (timeCounts[band] ?? 0) + 1;

    final name = categoryNames[tx.categoryId];
    if (name == null) {
      uncategorised += tx.amount;
    } else {
      final need = needOf(name);
      needTotals[need] = (needTotals[need] ?? 0) + tx.amount;
      needCounts[need] = (needCounts[need] ?? 0) + 1;
    }
    if (tx.categoryGuessed) guessed += tx.amount;

    if (at.weekday == DateTime.saturday || at.weekday == DateTime.sunday) {
      weekend += tx.amount;
    }
    if (tx.amount <= kSmallSpendCeiling) {
      smallTotal += tx.amount;
      smallCount++;
    }
    if (tx.amount > largest) {
      largest = tx.amount;
      largestPayee = tx.title.trim();
    }
    if (creditAccounts.contains(tx.accountId)) card += tx.amount;

    final payeeName = tx.title.trim();
    if (payeeName.isNotEmpty) {
      final key = payeeName.toLowerCase();
      payeeThisMonth[key] = (payeeThisMonth[key] ?? 0) + tx.amount;
    }
  }

  List<SpendSlice> slices<T>(
    Map<T, double> totals,
    Map<T, int> counts,
    String Function(T) label,
  ) {
    final rows = [
      for (final entry in totals.entries)
        SpendSlice(
          label: label(entry.key),
          amount: entry.value,
          count: counts[entry.key] ?? 0,
          share: total <= 0 ? 0 : entry.value / total,
        ),
    ]..sort((a, b) => b.amount.compareTo(a.amount));
    return rows;
  }

  final recurring = [
    for (final entry in payeeMonths.entries)
      if (entry.value.length >= kRecurringMonths)
        RecurringPayee(
          name: entry.key,
          monthsSeen: entry.value.length,
          thisMonth: payeeThisMonth[entry.key] ?? 0,
        ),
  ]..sort((a, b) => b.thisMonth.compareTo(a.thisMonth));

  final jumps = [
    for (final row in categoryRows)
      if (row.categoryId != null)
        CategoryJump(
          name: row.name,
          now: row.amount,
          before: lastMonthByCategory[row.name] ?? 0,
        ),
  ]..sort((a, b) => b.change.compareTo(a.change));

  // "Usual" is drawn from the months before this one; the month in progress
  // cannot help define what normal looks like.
  final earlier = trend
      .sublist(0, trend.length - 1)
      .map((m) => m.spent)
      .where((s) => s > 0)
      .toList()
    ..sort();

  return MonthProfile(
    overview: overview,
    handling: handlingBetween(transactions, categories,
        from: monthStart, to: monthEnd, fallbackRate: fallbackChargeRate),
    categories: categoryRows,
    payees: payeeRows,
    trend: trend,
    byTime: slices<SpendTime>(timeTotals, timeCounts, (t) => t.label),
    byNeed: slices<SpendNeed>(
      Map.of(needTotals)..remove(SpendNeed.mixed),
      needCounts,
      (n) => n.name,
    ),
    weekendShare: total <= 0 ? 0 : weekend / total,
    smallSpendTotal: smallTotal,
    smallSpendCount: smallCount,
    largestSingle: largest,
    largestSinglePayee: largestPayee,
    recurring: recurring,
    cardShare: total <= 0 ? 0 : card / total,
    uncategorisedShare: total <= 0 ? 0 : uncategorised / total,
    guessedShare: total <= 0 ? 0 : guessed / total,
    jumps: jumps,
    usualSpend: earlier.isEmpty ? null : _median(earlier),
  );
}

double _median(List<double> sorted) {
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

// ───────────────────────────── the rating ─────────────────────────────

/// One thing the month is marked on.
class RatingComponent {
  const RatingComponent({
    required this.name,
    required this.score,
    required this.note,
  });

  final String name;

  /// 0..1, where 1 is as good as this component gets.
  final double score;

  /// Why it scored that, in the user's terms. This is the part that makes a
  /// rating worth showing — a bare number out of 100 is not actionable.
  final String note;
}

/// How the month scored, and on what.
class MonthRating {
  const MonthRating({required this.score, required this.components});

  /// 0..100, or null when the month has too little in it to judge. Null is a
  /// real answer: rating a month with two payments in it would be noise
  /// dressed as a verdict.
  final int? score;

  /// The components that could be measured. Never padded with ones that
  /// could not — a month with no income recorded is not marked on what it
  /// kept.
  final List<RatingComponent> components;

  /// A word for the score, for people who do not read numbers out of 100.
  String get band {
    final s = score;
    if (s == null) return 'Not enough to judge';
    if (s >= 80) return 'Strong';
    if (s >= 60) return 'Solid';
    if (s >= 40) return 'Mixed';
    return 'Needs attention';
  }
}

/// At least this many payments before a month is worth rating at all.
const int _kMinPaymentsToRate = 5;

/// Marks the month on what can actually be measured from its ledger.
///
/// Each component is scored 0..1 and weighted; the score is the weighted
/// average of the components that *could* be worked out, so a month with no
/// income recorded is marked on the rest rather than being punished for a gap
/// in the data. The weights say what this app thinks matters, and they are
/// here in one place rather than scattered through a widget so they can be
/// argued with.
MonthRating rateMonth(MonthProfile profile) {
  final components = <RatingComponent, double>{};

  // ── What was kept. The single most telling figure in a month. ──
  final saved = profile.savingsRate;
  if (saved != null) {
    // 30% of income kept scores full marks; spending the lot scores nothing.
    final score = (saved / 0.3).clamp(0.0, 1.0);
    components[RatingComponent(
      name: 'Kept',
      score: score,
      note: saved < 0
          ? 'Spent more than came in this month.'
          : '${(saved * 100).round()}% of what came in was kept.',
    )] = 3;
  }

  // ── Against a usual month. ──
  final versus = profile.againstUsual;
  if (versus != null) {
    // 20% under a usual month is full marks, 20% over is nothing.
    final score = ((0.2 - versus) / 0.4).clamp(0.0, 1.0);
    components[RatingComponent(
      name: 'Pace',
      score: score,
      note: versus.abs() < 0.05
          ? 'Spending is about usual.'
          : '${(versus.abs() * 100).round()}% '
              '${versus > 0 ? 'above' : 'below'} a usual month.',
    )] = 2;
  }

  // ── How much of it was chosen rather than owed. ──
  final discretionary = profile.discretionaryShare;
  if (discretionary != null) {
    // A third of classified spending on things freely chosen is full marks;
    // two thirds is nothing. Nobody should score badly for paying their bills.
    final score = ((0.66 - discretionary) / 0.33).clamp(0.0, 1.0);
    components[RatingComponent(
      name: 'Needs over wants',
      score: score,
      note: '${(discretionary * 100).round()}% of sorted spending was on '
          'things you chose rather than owed.',
    )] = 1.5;
  }

  // ── Whether the records are good enough to trust the rest. ──
  final unclear = profile.uncategorisedShare +
      (profile.overview.spent <= 0
          ? 0
          : profile.overview.awaitingReview / profile.overview.spent);
  final recordScore = (1 - unclear / 0.5).clamp(0.0, 1.0);
  components[RatingComponent(
    name: 'Records',
    score: recordScore,
    note: unclear < 0.05
        ? 'Everything this month is labelled and checked.'
        : '${(unclear * 100).round()}% of the month is unlabelled or still '
            'waiting to be checked.',
  )] = 1;

  // ── How much of it was on borrowed money. ──
  if (profile.cardShare > 0) {
    // Under a fifth on cards is full marks; over three fifths is nothing.
    final score = ((0.6 - profile.cardShare) / 0.4).clamp(0.0, 1.0);
    components[RatingComponent(
      name: 'Own money',
      score: score,
      note: '${(profile.cardShare * 100).round()}% went out on a credit card.',
    )] = 1.5;
  }

  if (profile.overview.transactionCount < _kMinPaymentsToRate ||
      components.isEmpty) {
    return MonthRating(score: null, components: components.keys.toList());
  }

  final weighted = components.entries
      .fold<double>(0, (sum, e) => sum + e.key.score * e.value);
  final weights = components.values.fold<double>(0, (sum, w) => sum + w);

  return MonthRating(
    score: (weighted / weights * 100).round(),
    components: components.keys.toList()
      ..sort((a, b) => a.score.compareTo(b.score)),
  );
}

// ───────────────────────────── cache key ─────────────────────────────

/// "2026-12" — the key a month's stored analysis is filed under.
String monthKeyOf(DateTime month) =>
    '${month.year}-${month.month.toString().padLeft(2, '0')}';

/// A fingerprint of everything the analysis depends on.
///
/// The point of this is battery: asking the on-device model costs seconds of
/// CPU, and opening My Spending twice in a row should not pay that twice. But a
/// cache that never notices new data is worse than no cache, so the key is
/// derived from the figures themselves — every number the advice and the rating
/// are built from. Record a payment, label one, confirm one in the inbox, or
/// switch engines, and the fingerprint changes and the month is looked at
/// again. Nothing else does.
String monthFingerprint(MonthProfile profile, {String? backendId}) {
  final o = profile.overview;
  String n(double v) => v.toStringAsFixed(2);

  final buffer = StringBuffer()
    ..write('v1|${monthKeyOf(o.month)}|${backendId ?? 'rules'}|')
    ..write('${n(o.spent)}|${n(o.earned)}|${n(o.previousSpent)}|')
    ..write('${n(o.awaitingReview)}|${o.transactionCount}|')
    ..write('${o.daysElapsed}/${o.daysInThisMonth}|')
    ..write('${n(profile.weekendShare)}|${n(profile.cardShare)}|')
    ..write('${n(profile.uncategorisedShare)}|${n(profile.guessedShare)}|')
    ..write('${n(profile.smallSpendTotal)}|${profile.smallSpendCount}|')
    ..write('${n(profile.largestSingle)}|${profile.largestSinglePayee}|')
    ..write('${n(profile.usualSpend ?? -1)}|');

  for (final c in profile.categories) {
    buffer.write('c:${c.name}=${n(c.amount)}x${c.count};');
  }
  for (final p in profile.payees) {
    buffer.write('p:${p.name}=${n(p.amount)}x${p.count};');
  }
  for (final t in profile.byTime) {
    buffer.write('t:${t.label}=${n(t.amount)};');
  }
  for (final s in profile.byNeed) {
    buffer.write('n:${s.label}=${n(s.amount)};');
  }
  for (final r in profile.recurring) {
    buffer.write('r:${r.name}=${n(r.thisMonth)}x${r.monthsSeen};');
  }
  for (final j in profile.jumps) {
    buffer.write('j:${j.name}=${n(j.before)}>${n(j.now)};');
  }

  return stableDigest(buffer.toString());
}
