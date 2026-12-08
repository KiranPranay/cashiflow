/// My Spending: what a month cost, where it went, and whether that is normal.
///
/// The screen answers four questions in that order, because that is the order
/// they are asked in: how much went out this month, is that more or less than
/// usual, what on, and to whom. Anything that did not help answer one of those
/// is not here.
///
/// Every figure comes from `domain/spending.dart`, which also decides what
/// counts as spending in the first place — self transfers and credit card
/// rotations do not. Nothing on this screen is estimated or illustrative.
library;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/data/services/insight_picker.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/spending.dart';
import 'package:cashi_flow/domain/spending_insights.dart';

/// How many months the trend chart shows. Six fits across a phone without the
/// labels colliding, and is long enough for a month to look unusual.
const int _kTrendMonths = 6;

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
    final settings = ref.watch(userSettingsStreamProvider);
    final backend = LocalAiBackend.fromId(settings.value?.localAiBackend);

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Spending',
            style: TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: transactions.when(
        data: (txs) =>
            _body(context, txs, categories.value ?? const [], backend),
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
    LocalAiBackend? backend,
  ) {
    final asAt = _asAt;
    final overview = overviewFor(txs, now: asAt);
    final trend = monthlySpend(txs, upTo: asAt, months: _kTrendMonths);
    final monthStart = startOfMonth(asAt);
    final monthEnd = monthBefore(asAt, -1);
    final byCategory = spendByCategory(txs, categories,
        from: monthStart, to: monthEnd);
    final payees = topMerchants(txs, from: monthStart, to: monthEnd);
    final insights = candidateInsights(
      overview: overview,
      byCategory: byCategory,
      payees: payees,
      trend: trend,
    );

    final nothingEver = trend.every((m) => m.spent == 0 && m.earned == 0);
    if (nothingEver && overview.awaitingReview == 0) {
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
        if (insights.isNotEmpty)
          _InsightCard(
            // Keyed on the month so stepping back rebuilds the card rather
            // than leaving the previous month's headline on screen.
            key: ValueKey(monthStart),
            candidates: insights,
            backend: backend,
          ),
        if (overview.isPartial && overview.spent > 0)
          _PaceCard(overview: overview),
        _TrendCard(months: trend, highlight: trend.length - 1),
        _FlowCard(overview: overview),
        if (byCategory.isNotEmpty) _CategoryCard(rows: byCategory),
        if (payees.isNotEmpty) _PayeeCard(rows: payees),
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

// ───────────────────────────── what stands out ─────────────────────────────

/// The one observation worth reading first.
///
/// The app ranks the candidates itself and shows its own pick immediately, so
/// the card is never blank and never waits. If an on-device model is configured
/// it is then asked which of the same candidates is most useful, and its answer
/// replaces the pick when it arrives. Every headline was computed from the
/// ledger before the model saw it, so a slow, absent or odd answer costs the
/// user nothing but a different true sentence.
class _InsightCard extends StatefulWidget {
  const _InsightCard({super.key, required this.candidates, this.backend});

  /// Ranked best first by the app's own reckoning.
  final List<SpendingInsight> candidates;
  final LocalAiBackend? backend;

  @override
  State<_InsightCard> createState() => _InsightCardState();
}

class _InsightCardState extends State<_InsightCard> {
  late LeadInsight _lead;

  @override
  void initState() {
    super.initState();
    _lead = LeadInsight(widget.candidates.first, chosenByModel: false);
    _askTheModel();
  }

  Future<void> _askTheModel() async {
    final picked = await pickLeadInsight(
      candidates: widget.candidates,
      backend: widget.backend,
    );
    // The screen may have moved to another month while the model was thinking.
    if (!mounted || picked == null) return;
    setState(() => _lead = picked);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insight = _lead.insight;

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
                Text('What stands out',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimaryContainer)),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              insight.headline,
              style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  height: 1.25,
                  color: scheme.onPrimaryContainer),
            ),
            const SizedBox(height: 8),
            Text(
              insight.detail,
              style: TextStyle(
                  fontSize: 13,
                  color: scheme.onPrimaryContainer.withValues(alpha: 0.8)),
            ),
            if (_lead.chosenByModel) ...[
              const SizedBox(height: 14),
              Text(
                'Picked out on this phone by ${widget.backend!.label}.',
                style: TextStyle(
                    fontSize: 11,
                    color: scheme.onPrimaryContainer.withValues(alpha: 0.7)),
              ),
            ],
          ],
        ),
      ),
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
