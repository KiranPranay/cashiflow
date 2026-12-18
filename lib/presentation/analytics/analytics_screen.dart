/// My Spending: what a month cost, where it went, and whether that is normal.
///
/// The screen answers five questions in that order, because that is the order
/// they are asked in: how much went out this month, is that more or less than
/// usual, how well did the month go, what did it go on, and who to. Anything
/// that did not help answer one of those is not here.
///
/// Every figure comes from `domain/spending.dart` and `domain/month_report.dart`,
/// which also decide what counts as spending in the first place — self
/// transfers and credit card rotations do not. Nothing on this screen is
/// estimated or illustrative, and nothing on it was written by a model: the
/// on-device model reads the month and chooses which advice leads, which is
/// cached so it runs once per change rather than once per visit.
library;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/month_analysis_cache.dart';
import 'package:cashi_flow/data/services/month_analyst.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/month_report.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/spending.dart';
import 'package:cashi_flow/domain/spending_advice.dart';

/// How many months the trend chart shows. Six fits across a phone without the
/// labels colliding, and is long enough for a month to look unusual.
const int _kTrendMonths = 6;

/// Where a month's analysis is kept between visits. Overridden in tests with
/// an in-memory one, so no test touches the real preferences.
final monthAnalysisCacheProvider =
    Provider<MonthAnalysisCache>((ref) => PrefsMonthAnalysisCache());

class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  /// Months back from the current one. 0 is this month; it never goes forward
  /// past that, because there is nothing there to show.
  int _monthsBack = 0;

  /// The instant the figures are computed as at.
  ///
  /// For the current month that is now, so the pace and projection describe
  /// the month in progress. For a month already over it is the last minute of
  /// it, which makes the month fully elapsed and the projection equal to what
  /// was actually spent — no forecasting of the past.
  DateTime get _asAt {
    final now = DateTime.now();
    if (_monthsBack == 0) return now;
    final month = monthBefore(now, _monthsBack);
    return DateTime(month.year, month.month + 1, 0, 23, 59);
  }

  @override
  Widget build(BuildContext context) {
    final transactions = ref.watch(transactionsStreamProvider);
    final categories = ref.watch(categoriesStreamProvider);
    final accounts = ref.watch(accountsStreamProvider);
    final settings = ref.watch(userSettingsStreamProvider);
    final backend = LocalAiBackend.fromId(settings.value?.localAiBackend);

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Spending',
            style: TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: transactions.when(
        data: (txs) => _body(context, txs, categories.value ?? const [],
            accounts.value ?? const [], backend,
            agreedRate: validServiceChargeRate(settings.value?.serviceChargeRate)),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => _Message(
          icon: Icons.error_outline,
          title: 'Could not read your transactions',
          detail: '$e',
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    List<TransactionModel> txs,
    List<CategoryModel> categories,
    List<AccountModel> accounts,
    LocalAiBackend? backend, {
    double? agreedRate,
  }) {
    final asAt = _asAt;
    final profile = profileFor(
      transactions: txs,
      categories: categories,
      accounts: accounts,
      now: asAt,
      trendMonths: _kTrendMonths,
      fallbackChargeRate: agreedRate,
    );
    final overview = profile.overview;

    // A month that only moved money for somebody else is not an empty one:
    // there is a real arrangement to report, and saying "nothing to show"
    // over a lakh of movement would be plainly wrong.
    final nothingEver =
        profile.trend.every((m) => m.spent == 0 && m.earned == 0);
    if (nothingEver && overview.awaitingReview == 0 && profile.handling.isEmpty) {
      return const _Message(
        icon: Icons.insights_outlined,
        title: 'Nothing to show yet',
        detail: 'Once a few payments are recorded, this is where the month '
            'gets added up — what went out, on what, and to whom.',
      );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 120),
      children: [
        _MonthPicker(
          month: overview.month,
          canGoBack: _monthsBack < 60,
          canGoForward: _monthsBack > 0,
          onBack: () => setState(() => _monthsBack++),
          onForward: () => setState(() => _monthsBack--),
        ),
        _HeadlineCard(overview: overview),
        _ReviewSection(
          // Keyed on the month, so stepping back starts a fresh analysis
          // rather than leaving the previous month's verdict on screen.
          key: ValueKey(monthKeyOf(overview.month)),
          profile: profile,
          backend: backend,
          cache: ref.read(monthAnalysisCacheProvider),
        ),
        if (overview.isPartial && overview.spent > 0)
          _PaceCard(overview: overview),
        _TrendCard(months: profile.trend, highlight: profile.trend.length - 1),
        _FlowCard(overview: overview),
        if (profile.handling.isNotEmpty)
          _HandlingCard(groups: profile.handling),
        if (profile.categories.isNotEmpty)
          _CategoryCard(rows: profile.categories),
        if (profile.payees.isNotEmpty) _PayeeCard(rows: profile.payees),
      ],
    );
  }
}

// ───────────────────────────── month picker ─────────────────────────────

class _MonthPicker extends StatelessWidget {
  const _MonthPicker({
    required this.month,
    required this.canGoBack,
    required this.canGoForward,
    required this.onBack,
    required this.onForward,
  });

  final DateTime month;
  final bool canGoBack;
  final bool canGoForward;
  final VoidCallback onBack;
  final VoidCallback onForward;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            tooltip: 'Previous month',
            onPressed: canGoBack ? onBack : null,
          ),
          Expanded(
            child: Text(
              formatMonth(month),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            // Disabled on the current month rather than hidden, so the control
            // does not jump sideways as the user moves between months.
            tooltip: canGoForward ? 'Next month' : 'This is the latest month',
            onPressed: canGoForward ? onForward : null,
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── headline ─────────────────────────────

class _HeadlineCard extends StatelessWidget {
  const _HeadlineCard({required this.overview});

  final MonthOverview overview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final change = overview.changeOnLastMonth;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Spent this month',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text(
              formatMoney(overview.spent, withPaise: false),
              style: const TextStyle(
                  fontSize: 38, fontWeight: FontWeight.w800, height: 1.1),
            ),
            const SizedBox(height: 4),
            Text(
              overview.transactionCount == 1
                  ? 'across 1 payment'
                  : 'across ${overview.transactionCount} payments',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
            if (change != null) ...[
              const SizedBox(height: 16),
              _ChangeChip(change: change),
            ],
            if (overview.awaitingReview > 0) ...[
              const SizedBox(height: 16),
              // Said out loud rather than folded in: these are captures nobody
              // has confirmed, so they must not move a figure the user trusts,
              // but hiding them would make the total look wrong to anyone who
              // remembers the payment.
              _Note(
                icon: Icons.inbox_outlined,
                text: '${formatMoney(overview.awaitingReview)} is waiting to '
                    'be checked and is not counted above.',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// "18% less than last month" — the comparison, coloured by whether spending
/// went up or down rather than by whether the number is positive.
class _ChangeChip extends StatelessWidget {
  const _ChangeChip({required this.change});

  final double change;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final up = change > 0;
    final percent = (change.abs() * 100).round();

    // A change too small to round to a percent is noise, not news.
    if (percent == 0) {
      return _Note(
        icon: Icons.drag_handle,
        text: 'About the same as last month.',
      );
    }

    final colour = up ? scheme.error : scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colour.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(up ? Icons.north_east : Icons.south_east, size: 16, color: colour),
          const SizedBox(width: 6),
          Text(
            '$percent% ${up ? 'more' : 'less'} than last month',
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: colour),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── the month, reviewed ──────────────────────────

/// How the month scored, and what to do about it.
///
/// The rating and the advice are both computed from the ledger before anything
/// else happens, so this appears filled in straight away. The on-device model
/// is then asked which piece of advice fits the month best, and the answer is
/// cached against a fingerprint of the month's figures: it runs when the month
/// changes, not when the screen is opened. Returning to this screen costs
/// nothing.
class _ReviewSection extends StatefulWidget {
  const _ReviewSection({
    super.key,
    required this.profile,
    required this.cache,
    this.backend,
  });

  final MonthProfile profile;
  final MonthAnalysisCache cache;
  final LocalAiBackend? backend;

  @override
  State<_ReviewSection> createState() => _ReviewSectionState();
}

class _ReviewSectionState extends State<_ReviewSection> {
  AnalysedMonth? _result;

  /// The figures currently being analysed, and the ones already on screen.
  ///
  /// Both are tracked so a rebuild cannot restart an analysis that is already
  /// running for the same month, and so a month that changes mid-flight is not
  /// left showing the old verdict for ever. Keying on the figures rather than
  /// on a flag is what makes both safe at once.
  String? _inFlight;
  String? _analysed;

  /// Counts requests, so a slow answer that has been superseded is dropped
  /// rather than overwriting a newer one.
  int _generation = 0;

  String get _fingerprint =>
      monthFingerprint(widget.profile, backendId: widget.backend?.id);

  bool get _working => _inFlight != null;

  @override
  void initState() {
    super.initState();
    _analyse();
  }

  @override
  void didUpdateWidget(_ReviewSection old) {
    super.didUpdateWidget(old);
    final fingerprint = _fingerprint;
    // Already shown, or already on its way: nothing to do. Without this a
    // stream update during an analysis would cancel and restart the model
    // call, which is the one thing this screen must not do repeatedly.
    if (fingerprint == _analysed || fingerprint == _inFlight) return;
    _analyse();
  }

  Future<void> _analyse({bool force = false}) async {
    final generation = ++_generation;
    final fingerprint = _fingerprint;

    // The rules-only answer is immediate, so show it before waiting on
    // anything. Nothing below replaces it with less than it already has.
    setState(() {
      _inFlight = fingerprint;
      _result = AnalysedMonth(
        rating: rateMonth(widget.profile),
        advice: adviceFor(widget.profile),
        chosenByModel: false,
        analysedAt: null,
        fromCache: false,
      );
    });

    final analysed = await analyseMonth(
      profile: widget.profile,
      cache: widget.cache,
      backend: widget.backend,
      force: force,
    );
    if (!mounted || generation != _generation) return;

    setState(() {
      _result = analysed;
      _analysed = fingerprint;
      _inFlight = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    if (result == null) return const SizedBox.shrink();

    return Column(
      children: [
        if (result.rating.components.isNotEmpty)
          _RatingCard(rating: result.rating),
        if (result.advice.isNotEmpty)
          _AdviceCard(
            result: result,
            backend: widget.backend,
            working: _working,
            onAnalyseAgain: () => _analyse(force: true),
          ),
      ],
    );
  }
}

/// The month's score, and the parts that made it.
///
/// The components are shown weakest first, because the lowest one is the only
/// part of a score anybody can act on. A bare number out of 100 is a judgement
/// without a reason, which is worth less than no number at all.
class _RatingCard extends StatelessWidget {
  const _RatingCard({required this.rating});

  final MonthRating rating;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final score = rating.score;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _ScoreRing(score: score),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('How the month went',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 4),
                      Text(rating.band,
                          style: const TextStyle(
                              fontSize: 22, fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ],
            ),
            if (score == null) ...[
              const SizedBox(height: 14),
              Text(
                'There are too few payments this month to score it fairly. '
                'The parts below are still measured.',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 20),
            for (final part in rating.components) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(part.name,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                  Text('${(part.score * 100).round()}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _tone(scheme, part.score))),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: part.score,
                  minHeight: 6,
                  backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
                  valueColor: AlwaysStoppedAnimation<Color>(
                      _tone(scheme, part.score)),
                ),
              ),
              const SizedBox(height: 6),
              Text(part.note,
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 18),
            ],
          ],
        ),
      ),
    );
  }

  /// Colour by how well the part scored, not by what it measures.
  static Color _tone(ColorScheme scheme, double score) {
    if (score >= 0.66) return scheme.primary;
    if (score >= 0.33) return scheme.tertiary;
    return scheme.error;
  }
}

class _ScoreRing extends StatelessWidget {
  const _ScoreRing({required this.score});

  final int? score;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = score == null ? 0.0 : score! / 100;

    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox.expand(
            child: CircularProgressIndicator(
              value: value,
              strokeWidth: 6,
              backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
              valueColor: AlwaysStoppedAnimation<Color>(
                  _RatingCard._tone(scheme, value)),
            ),
          ),
          Text(
            score == null ? '—' : '$score',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

/// What to do about the month: the lead suggestion in full, the rest to hand.
class _AdviceCard extends StatelessWidget {
  const _AdviceCard({
    required this.result,
    required this.working,
    required this.onAnalyseAgain,
    this.backend,
  });

  final AnalysedMonth result;
  final bool working;
  final VoidCallback onAnalyseAgain;
  final LocalAiBackend? backend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lead = result.lead!;
    final rest = result.advice.skip(1).take(2).toList();

    return Card(
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.lightbulb_outline,
                    size: 18, color: scheme.onPrimaryContainer),
                const SizedBox(width: 8),
                Text('What to do about it',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimaryContainer)),
                const Spacer(),
                if (working)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(
                          scheme.onPrimaryContainer.withValues(alpha: 0.5)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              lead.observation,
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  height: 1.3,
                  color: scheme.onPrimaryContainer),
            ),
            const SizedBox(height: 10),
            Text(
              lead.action,
              style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: scheme.onPrimaryContainer.withValues(alpha: 0.85)),
            ),
            if (rest.isNotEmpty) ...[
              const SizedBox(height: 18),
              Divider(
                  height: 1,
                  color: scheme.onPrimaryContainer.withValues(alpha: 0.15)),
              for (final advice in rest)
                Theme(
                  // The default divider on an expansion tile fights the card's
                  // own one, and there is nothing to separate here.
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 12),
                    iconColor: scheme.onPrimaryContainer,
                    collapsedIconColor:
                        scheme.onPrimaryContainer.withValues(alpha: 0.7),
                    title: Text(
                      advice.observation,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: scheme.onPrimaryContainer),
                    ),
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          advice.action,
                          style: TextStyle(
                              fontSize: 12,
                              height: 1.45,
                              color: scheme.onPrimaryContainer
                                  .withValues(alpha: 0.85)),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: _provenance(context)),
                TextButton(
                  onPressed: working ? null : onAnalyseAgain,
                  style: TextButton.styleFrom(
                      foregroundColor: scheme.onPrimaryContainer,
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: const Text('Analyse again'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Says plainly where this came from, and when. The cache is the reason the
  /// screen is cheap to open, so it is worth being open about.
  Widget _provenance(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(
        fontSize: 11, color: scheme.onPrimaryContainer.withValues(alpha: 0.7));

    final at = result.analysedAt;
    if (!result.chosenByModel || at == null) {
      return Text(
        backend == null
            ? 'Worked out on this phone from your own figures.'
            : 'Ranked from your own figures; ${backend!.label} did not weigh '
                'in this time.',
        style: style,
      );
    }
    return Text(
      '${backend!.label} picked this out of ${result.advice.length} findings '
      '${result.fromCache ? 'on' : 'just now,'} '
      '${result.fromCache ? formatDay(at) : formatTime(at)}.',
      style: style,
    );
  }
}

// ───────────────────────────── pace ─────────────────────────────

/// Where the month has got to, and where it lands if it carries on like this.
///
/// This replaces a progress bar that was wired to a fixed 0.7 and labelled
/// "Budget", against a figure that was the month's spending rather than any
/// budget. The bar now measures the one thing it can honestly measure: how
/// much of the month has passed.
class _PaceCard extends StatelessWidget {
  const _PaceCard({required this.overview});

  final MonthOverview overview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final throughMonth = overview.daysElapsed / overview.daysInThisMonth;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Pace',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant)),
                Text(
                  'Day ${overview.daysElapsed} of ${overview.daysInThisMonth}',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: throughMonth,
                minHeight: 8,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation<Color>(scheme.primary),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: _Figure(
                    label: 'A day, so far',
                    value: formatMoney(overview.dailyAverage, withPaise: false),
                  ),
                ),
                Expanded(
                  child: _Figure(
                    label: 'On track for',
                    value: formatMoney(overview.projected, withPaise: false),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'On track for is simply what a day costs so far, over the whole '
              'month. It moves as the month does.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── trend ─────────────────────────────

class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.months, required this.highlight});

  final List<MonthSpend> months;

  /// Index of the month being looked at, which is the one to pick out.
  final int highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final peak = months.fold<double>(0, (m, e) => e.spent > m ? e.spent : m);
    // A flat ledger would give a zero axis and divide by nothing, so the chart
    // keeps a floor; the bars are then honestly tiny rather than absent.
    final maxY = peak <= 0 ? 1000.0 : peak * 1.25;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Last ${months.length} months',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            SizedBox(
              height: 180,
              child: BarChart(
                BarChartData(
                  maxY: maxY,
                  minY: 0,
                  borderData: FlBorderData(show: false),
                  gridData: FlGridData(
                    show: true,
                    drawVerticalLine: false,
                    horizontalInterval: maxY / 2,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: scheme.outlineVariant.withValues(alpha: 0.35),
                      strokeWidth: 1,
                      dashArray: [4, 4],
                    ),
                  ),
                  titlesData: FlTitlesData(
                    rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false)),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 40,
                        interval: maxY / 2,
                        getTitlesWidget: (value, _) => Text(
                          _compact(value),
                          style: TextStyle(
                              fontSize: 11, color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 28,
                        getTitlesWidget: (value, _) {
                          final i = value.toInt();
                          if (i < 0 || i >= months.length) {
                            return const SizedBox.shrink();
                          }
                          // The month being looked at is marked out — the old
                          // chart hardcoded this to the third bar, which was
                          // never the right one.
                          final isCurrent = i == highlight;
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              shortMonthLabel(months[i].month),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: isCurrent
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                                color: isCurrent
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  barTouchData: BarTouchData(
                    touchTooltipData: BarTouchTooltipData(
                      getTooltipColor: (_) => scheme.inverseSurface,
                      getTooltipItem: (group, _, rod, __) => BarTooltipItem(
                        '${formatMonth(months[group.x].month)}\n'
                        '${formatMoney(rod.toY, withPaise: false)}',
                        TextStyle(
                            color: scheme.onInverseSurface,
                            fontWeight: FontWeight.w700,
                            fontSize: 12),
                      ),
                    ),
                  ),
                  barGroups: [
                    for (var i = 0; i < months.length; i++)
                      BarChartGroupData(
                        x: i,
                        barRods: [
                          BarChartRodData(
                            toY: months[i].spent,
                            width: 18,
                            borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(6)),
                            color: i == highlight
                                ? scheme.primary
                                : scheme.primary.withValues(alpha: 0.28),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text('Tap a bar for the exact figure.',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  /// "₹12k" on an axis, where the exact rupee would not fit and would not help.
  static String _compact(double value) {
    if (value >= 100000) return '₹${(value / 100000).toStringAsFixed(1)}L';
    if (value >= 1000) return '₹${(value / 1000).round()}k';
    return '₹${value.round()}';
  }
}

// ───────────────────────────── in, out, kept ─────────────────────────────

class _FlowCard extends StatelessWidget {
  const _FlowCard({required this.overview});

  final MonthOverview overview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kept = overview.net;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _Figure(
                    label: 'Came in',
                    value: formatMoney(overview.earned, withPaise: false),
                    colour: scheme.primary,
                  ),
                ),
                Expanded(
                  child: _Figure(
                    label: 'Went out',
                    value: formatMoney(overview.spent, withPaise: false),
                    colour: scheme.error,
                  ),
                ),
              ],
            ),
            const Divider(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(kept < 0 ? 'Short by' : 'Kept',
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  formatMoney(kept.abs(), withPaise: false),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: kept < 0 ? scheme.error : scheme.onSurface,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Money moved between your own accounts, and card bills paid off, '
              'are left out of both figures — they are not money earned or '
              'spent.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────── money that only passed through ──────────────────────

/// What was handled this month, arrangement by arrangement, and what each one
/// cost.
///
/// Shown only when the user has marked a category as pass-through, which is
/// the only way the app can know any of this. Sitting directly under the in /
/// out / kept card on purpose: that card's figures are smaller than the raw
/// ledger because of what this one holds, and somebody comparing the two
/// deserves the explanation in the next breath rather than nowhere at all.
class _HandlingCard extends StatelessWidget {
  const _HandlingCard({required this.groups});

  final List<HandlingGroup> groups;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cost = groups.fold<double>(0, (sum, g) => sum + g.cost);
    final movedIn = groups.fold<double>(0, (sum, g) => sum + g.handledIn);
    final movedOut = groups.fold<double>(0, (sum, g) => sum + g.handledOut);
    // One arrangement needs no breakdown: the totals above it already are it.
    final breakdown = groups.length > 1;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.swap_horiz_rounded,
                    size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                const Text('Money you only handled',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _Figure(
                    label: 'Came in',
                    value: formatMoney(movedIn, withPaise: false),
                    colour: scheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: _Figure(
                    label: 'Went back out',
                    value: formatMoney(movedOut, withPaise: false),
                    colour: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const Divider(height: 32),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('What it cost you',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                Text(
                  formatMoney(cost, withPaise: false),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: cost > 0 ? scheme.error : scheme.onSurface,
                  ),
                ),
              ],
            ),
            if (!breakdown) ...[
              const SizedBox(height: 8),
              Text(
                _oneLine(groups.single),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              // Money out on a cycle that has not closed is owed back, not
              // spent. Saying so is the difference between a figure the user
              // can act on and one that looks like a loss.
              if (groups.single.stillToComeBack > 0) ...[
                const SizedBox(height: 6),
                Text(
                  '${formatMoney(groups.single.stillToComeBack, withPaise: false)}'
                  ' has not come back yet.',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ],
            if (breakdown)
              for (final g in groups) ...[
                const SizedBox(height: 16),
                _ArrangementRow(group: g),
              ],
            const SizedBox(height: 14),
            Text(
              _footnote(groups),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  /// The sentence under a single arrangement's cost.
  String _oneLine(HandlingGroup g) {
    if (g.cost <= 0) {
      return 'Nothing charged this month. A fee you are billed shows here '
          'once it is filed under a charges category; one taken out before '
          'the money came back shows once you set the rate.';
    }
    final rate = g.rate;
    if (rate == null) return 'No sum came through to work a rate out against.';
    final shown = '${rate.toStringAsFixed(2)}% of what moved';
    final expected = g.expectedRate;
    if (expected == null) return 'That works out at $shown.';
    final gap = rate - expected;
    final agreed = _pct(expected);
    if (gap.abs() < 0.05) {
      return 'That works out at $shown, which is the $agreed you expect.';
    }
    return gap > 0
        ? 'That works out at $shown — above the $agreed you expect.'
        : 'That works out at $shown — under the $agreed you expect.';
  }

  /// The closing note, which depends on how the fees were taken.
  String _footnote(List<HandlingGroup> groups) {
    final any = groups.any((g) => g.feeWasDeducted);
    final all = groups.every((g) => g.feeWasDeducted);
    final base = 'The sums above are left out of what you spent and earned — '
        'the money passed through your accounts without being yours. ';
    if (all) {
      return '${base}The cost is not in those figures either: it was taken '
          'out before the money came back, so there is no payment to count. '
          'Your balances feel it all the same.';
    }
    if (any) {
      return '${base}A fee you were billed for is counted in what went out. '
          'One taken out before the money came back is not, because there is '
          'no payment to count — your balances feel it all the same.';
    }
    return '${base}The charge is not: that is a real cost, and it is counted '
        'in what went out.';
  }

  static String _pct(double v) =>
      '${v.toStringAsFixed(v % 1 == 0 ? 0 : 2)}%';
}

/// One arrangement's line in the breakdown.
class _ArrangementRow extends StatelessWidget {
  const _ArrangementRow({required this.group});

  final HandlingGroup group;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rate = group.rate;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(group.name,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700)),
            ),
            Text(
              formatMoney(group.cost, withPaise: false),
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: scheme.error),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '${formatMoney(group.gross, withPaise: false)} moved'
          '${rate == null ? '' : ' · ${rate.toStringAsFixed(2)}%'}'
          '${group.feeWasDeducted ? ' · taken out before it came back' : ''}',
          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
        ),
        if (group.stillToComeBack > 0) ...[
          const SizedBox(height: 2),
          Text(
            '${formatMoney(group.stillToComeBack, withPaise: false)} has not '
            'come back yet',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

// ───────────────────────────── where it went ─────────────────────────────

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({required this.rows});

  final List<CategorySpend> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Shown against the largest row rather than the total, so the longest bar
    // fills the width and the rest are read in proportion to it.
    final largest = rows.first.amount;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Where it went',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 18),
            for (final row in rows) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(row.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                  Text('${(row.share * 100).round()}%',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  const SizedBox(width: 12),
                  Text(formatMoney(row.amount, withPaise: false),
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: largest == 0 ? 0 : row.amount / largest,
                  minHeight: 6,
                  backgroundColor: scheme.onSurface.withValues(alpha: 0.06),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    row.categoryId == null
                        ? scheme.outline
                        : scheme.primary.withValues(alpha: 0.75),
                  ),
                ),
              ),
              const SizedBox(height: 18),
            ],
            if (rows.any((r) => r.categoryId == null))
              Text(
                'Uncategorised payments are ones the app could not place. '
                'Setting a category on them sharpens this list.',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── who it went to ─────────────────────────────

class _PayeeCard extends StatelessWidget {
  const _PayeeCard({required this.rows});

  final List<MerchantSpend> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Biggest payees',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(row.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600)),
                          Text(
                            row.count == 1 ? '1 payment' : '${row.count} payments',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    Text(formatMoney(row.amount, withPaise: false),
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── small parts ─────────────────────────────

class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value, this.colour});

  final String label;
  final String value;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 4),
        Text(value,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: colour ?? scheme.onSurface)),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: scheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
        ),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, required this.detail});

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 44, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(title,
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(detail,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}
