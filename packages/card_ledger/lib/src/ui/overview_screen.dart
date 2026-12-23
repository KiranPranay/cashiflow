import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/card_ident.dart';
import '../core/format.dart';
import '../core/ledger_view.dart';
import 'common.dart';
import 'dues.dart';
import 'install_expiry.dart';
import 'large_title.dart';
import 'people.dart';
import 'pdf_upload.dart';
import 'scope.dart';
import 'statements_screen.dart';
import 'theme.dart';
import 'transactions_screen.dart';

/// What is owed, what is next, and where the money went this month.
class LedgerOverviewScreen extends StatefulWidget {
  const LedgerOverviewScreen({super.key, this.onOpenSettings, this.onAddCard});

  /// Called by the first-run panel's buttons (the home shell switches tabs).
  final VoidCallback? onOpenSettings;
  final VoidCallback? onAddCard;

  @override
  State<LedgerOverviewScreen> createState() => _LedgerOverviewScreenState();
}

class _LedgerOverviewScreenState extends State<LedgerOverviewScreen> {
  String? month;

  void _drill(TxnFilter f, String title) => pushLedgerPage(context, LedgerTransactionsScreen(initialFilter: f, title: title));

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final mk = month ?? v.currentMonth;

    if (v.isFreshInstall) {
      return LargeTitlePage(
        title: 'Overview',
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverToBoxAdapter(
              child: _FirstRun(onOpenSettings: widget.onOpenSettings, onAddCard: widget.onAddCard),
            ),
          ),
        ],
      );
    }

    final cov = v.coverage();
    final withStmt = cov.recorded.length;
    return LargeTitlePage(
      title: 'Overview',
      subtitle: '${plural(v.activeCards.length, 'card')} · ${plural(withStmt, 'statement')} for ${monthLabel(v.currentMonth)}',
      onRefresh: syncOnPull(context),
      actions: [
        IconButton(
          tooltip: 'Upload statement PDF',
          onPressed: ctl.syncing ? null : () => uploadStatementPdf(context),
          icon: const Icon(Icons.upload_file),
        ),
        if (ctl.hasSyncConnection) const SyncStatementsButton(compact: true),
      ],
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          sliver: SliverList.list(
            children: [
              const InstallExpiryAlert(),
              const PaymentSummaryPanel(),
              const SizedBox(height: 12),
              for (final a in statementAlerts(ctl)) _StatementAlert(text: a.text, action: a.action),
              const DuesBoard(),
              if (v.anySharing) ...[const SizedBox(height: 12), const OwedPanel()],
              const SizedBox(height: 4),
              SectionHeader(
                'Spending',
                trailing: _MonthSwitch(month: mk, onChanged: (m) => setState(() => month = m)),
              ),
              _SpendPanel(month: mk),
              const SizedBox(height: 12),
              Panel(
                title: '12-month trend',
                subtitle: 'Net spend per month · tap a bar to see that month',
                child: TrendChart(points: v.trend(mk), selected: mk, onSelect: (m) => setState(() => month = m)),
              ),
              const SizedBox(height: 12),
              Panel(
                title: 'By category',
                subtitle: 'Tap a category to open its transactions',
                child: _Breakdown(
                  rows: v.byCategory(mk),
                  empty: 'No transactions in ${monthLabel(mk)}.',
                  onTap: (r) => _drill(TxnFilter(month: mk, cat: r.id), r.label),
                ),
              ),
              const SizedBox(height: 12),
              Panel(
                title: 'By card',
                subtitle: 'Tap a card to open its transactions',
                child: _Breakdown(
                  rows: v.byCard(mk),
                  empty: 'No transactions in ${monthLabel(mk)}.',
                  onTap: (r) => _drill(TxnFilter(month: mk, card: r.id), cardIdent(v.cardById(r.id)).name),
                ),
              ),
              const SizedBox(height: 12),
              _CoveragePanel(cov: cov),
            ],
          ),
        ),
      ],
    );
  }
}

class _FirstRun extends StatelessWidget {
  const _FirstRun({this.onOpenSettings, this.onAddCard});
  final VoidCallback? onOpenSettings;
  final VoidCallback? onAddCard;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.read(context);
    final cs = Theme.of(context).colorScheme;
    Widget step(int n, String text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 11,
            backgroundColor: cs.primaryContainer,
            child: Text(
              '$n',
              style: TextStyle(fontSize: 12, color: cs.onPrimaryContainer, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Nothing here yet', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text('Card Ledger tracks every card’s statement dues, spends, cashback and limits — all stored on this phone.'),
          const SizedBox(height: 8),
          const Eyebrow('Bring your ledger across'),
          step(1, 'In the Card Ledger web app: Data & settings → Download backup (JSON).'),
          if (ctl.files.pick != null) ...[
            step(2, 'Get the file onto this phone: email it to yourself, or use a cloud drive.'),
            step(3, 'Here: Settings → Restore from a backup → Choose a backup file.'),
          ] else ...[
            step(2, 'Put the file on this iPhone — AirDrop it, or save it to Files → On My iPhone → this app.'),
            step(3, 'Here: Settings → Restore from a backup.'),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: onOpenSettings, icon: const Icon(Icons.restore), label: const Text('Restore a backup')),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => pushLedgerPage(context, const StatementsPage()),
            icon: const Icon(Icons.mark_email_unread_outlined),
            label: const Text('Read statements from Gmail'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => uploadStatementPdf(context),
            icon: const Icon(Icons.upload_file),
            label: const Text('Upload a statement PDF'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: onAddCard, icon: const Icon(Icons.add_card), label: const Text('Add a card by hand')),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () {
              ctl.loadSample();
              toast(context, 'Sample data loaded — remove it any time in Settings');
            },
            child: const Text('Try it with sample data'),
          ),
        ],
      ),
    );
  }
}

class _MonthSwitch extends StatelessWidget {
  const _MonthSwitch({required this.month, required this.onChanged});
  final String month;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) {
    final cur = CardLedgerScope.of(context).view.currentMonth;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Previous month',
          onPressed: () => onChanged(shiftMonth(month, -1)),
          icon: const Icon(Icons.chevron_left),
        ),
        Text(monthLabel(month), style: const TextStyle(fontWeight: FontWeight.w600)),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Next month',
          onPressed: month.compareTo(cur) >= 0 ? null : () => onChanged(shiftMonth(month, 1)),
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }
}

class _SpendPanel extends StatelessWidget {
  const _SpendPanel({required this.month});
  final String month;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final m = v.spendSummary(month);
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;

    Widget cmp;
    if (m.net < 0) {
      cmp = Text(
        'Refunds exceeded purchases by ${fmtInr(-m.net)}',
        style: TextStyle(color: pal.goodInk, fontWeight: FontWeight.w600),
      );
    } else if (!m.prevHasRows) {
      cmp = Hint('Nothing recorded in ${monthLabel(m.prevMonth)} to compare with.');
    } else if (m.prev <= 0) {
      cmp = Hint('${monthLabel(m.prevMonth)} had no net spend to compare with.');
    } else {
      final pct = m.changePct!;
      final color = pct > 0
          ? pal.badInk
          : pct < 0
          ? pal.goodInk
          : pal.muted;
      cmp = Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text:
                  '${pct > 0
                      ? '↑'
                      : pct < 0
                      ? '↓'
                      : '→'} ${pct.abs()}%',
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
            TextSpan(
              text: ' vs ${monthLabel(m.prevMonth)} (${fmtInr(m.prev)})',
              style: TextStyle(color: pal.muted),
            ),
          ],
        ),
        style: const TextStyle(fontSize: 13, fontFeatures: tabular),
      );
    }

    Widget metric(String label, double value, String note, {Color? color}) => Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.surfaceContainerLow, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(label),
          const SizedBox(height: 4),
          Money(value, size: 16, weight: FontWeight.w700, color: color),
          const SizedBox(height: 2),
          Text(note, style: TextStyle(fontSize: 11.5, color: pal.muted), maxLines: 2),
        ],
      ),
    );

    final isCur = month == v.currentMonth;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Eyebrow('Net spend · ${monthLabel(month)}'),
          const SizedBox(height: 4),
          Money(m.net, size: 28, weight: FontWeight.w800),
          const SizedBox(height: 4),
          cmp,
          if (isCur) ...[const SizedBox(height: 4), const Hint('Month still in progress; statements may not all be imported.')],
          if (m.leftForOthers != 0) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Hint(
                    ctl.includeOthers
                        ? 'Including ${fmtInr(m.leftForOthers)} spent for other people.'
                        : 'Leaves out ${fmtInr(m.leftForOthers)} spent for other people.',
                  ),
                ),
                TextButton(
                  onPressed: () => ctl.includeOthers = !ctl.includeOthers,
                  child: Text(ctl.includeOthers ? 'Mine only' : 'Include others’'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (ctx, box) {
              final w = (box.maxWidth - 10) / 2;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  SizedBox(width: w, child: metric('Purchases', m.purchases, plural(m.nBuy, 'transaction'))),
                  SizedBox(
                    width: w,
                    child: metric('Refunds', m.refunds, '${m.nRef} credited back', color: m.refunds != 0 ? pal.goodInk : null),
                  ),
                  SizedBox(width: w, child: metric('Bill payments', m.payments, 'Excluded from net spend.')),
                  SizedBox(
                    width: w,
                    child: metric(
                      'Cashback earned',
                      m.earned,
                      'On this month’s rows${m.earned != m.grossEarned ? ', net of reversals' : ''}.',
                      color: m.earned != 0 ? pal.goodInk : null,
                    ),
                  ),
                  SizedBox(
                    width: box.maxWidth,
                    child: metric(
                      'Cashback credited',
                      m.credited,
                      'Payouts this month — earned in an earlier cycle, so never added to “earned”.',
                      color: m.credited != 0 ? pal.goodInk : null,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Twelve bars of net spend, refund-heavy months below the zero line.
class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.points, required this.selected, required this.onSelect});
  final List<TrendPoint> points;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pal = LedgerPalette.of(context);
    final scale = trendScale(points.map((p) => p.spend).toList());
    final sel = points.where((p) => p.month == selected).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sel != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${monthLabelLong(sel.month)}: ${fmtInr(sel.spend)} over ${plural(sel.count, 'row')}${sel.cashback != 0 ? ' · ${fmtInr(sel.cashback)} cashback' : ''}',
              style: TextStyle(fontSize: 12.5, color: pal.muted, fontFeatures: tabular),
            ),
          ),
        SizedBox(
          height: 170,
          child: LayoutBuilder(
            builder: (ctx, box) {
              const axisW = 44.0;
              final barSlot = (box.maxWidth - axisW) / points.length;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  final i = ((d.localPosition.dx - axisW) / barSlot).floor();
                  if (i >= 0 && i < points.length) onSelect(points[i].month);
                },
                child: CustomPaint(
                  size: Size(box.maxWidth, 170),
                  painter: _TrendPainter(
                    points: points,
                    selected: selected,
                    yMin: scale.yMin,
                    yMax: scale.yMax,
                    ticks: scale.ticks,
                    axisW: axisW,
                    bar: cs.primary,
                    barSel: cs.primary,
                    barDim: cs.primary.withValues(alpha: 0.45),
                    neg: pal.good,
                    grid: cs.outlineVariant,
                    label: pal.muted,
                    labelSel: cs.onSurface,
                    fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({
    required this.points,
    required this.selected,
    required this.yMin,
    required this.yMax,
    required this.ticks,
    required this.axisW,
    required this.bar,
    required this.barSel,
    required this.barDim,
    required this.neg,
    required this.grid,
    required this.label,
    required this.labelSel,
    this.fontFamily,
  });
  final List<TrendPoint> points;
  final String selected;
  final double yMin, yMax, axisW;
  final List<double> ticks;
  final Color bar, barSel, barDim, neg, grid, label, labelSel;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    const top = 8.0, bottomPad = 22.0;
    final h = size.height - top - bottomPad;
    final span = (yMax - yMin) == 0 ? 1 : (yMax - yMin);
    double y(double v) => top + (yMax - v) / span * h;

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final t in ticks) {
      final yy = y(t);
      canvas.drawLine(Offset(axisW, yy), Offset(size.width, yy), gridPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: fmtShort(t),
          style: TextStyle(fontSize: 10, color: label, fontFamily: fontFamily, fontFeatures: tabular),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: axisW - 6);
      tp.paint(canvas, Offset(axisW - 6 - tp.width, yy - tp.height / 2));
    }

    final slot = (size.width - axisW) / points.length;
    final bw = math.min(22.0, slot * 0.62);
    final zero = y(0);
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      final cx = axisW + slot * i + slot / 2;
      final isSel = p.month == selected;
      if (p.spend != 0) {
        final yy = y(p.spend);
        final rect = Rect.fromLTRB(cx - bw / 2, math.min(yy, zero), cx + bw / 2, math.max(yy, zero));
        final paint = Paint()..color = p.spend < 0 ? neg : (isSel ? barSel : barDim);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), paint);
      }
      final m = int.parse(p.month.substring(5, 7));
      final tp = TextPainter(
        text: TextSpan(
          text: kMonths[m - 1],
          style: TextStyle(
            fontSize: 10,
            fontFamily: fontFamily,
            color: isSel ? labelSel : label,
            fontWeight: isSel ? FontWeight.w800 : FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(cx - tp.width / 2, size.height - bottomPad + 6));
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) =>
      old.points != points || old.selected != selected || old.bar != bar || old.yMax != yMax || old.yMin != yMin;
}

class _Breakdown extends StatelessWidget {
  const _Breakdown({required this.rows, required this.empty, required this.onTap});
  final List<BreakdownRow> rows;
  final String empty;
  final ValueChanged<BreakdownRow> onTap;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return Hint(empty);
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final reach = rows.fold<double>(1, (a, r) => math.max(a, r.value.abs()));
    return Column(
      children: [
        for (final r in rows)
          InkWell(
            onTap: () => onTap(r),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (r.color != null) ...[Swatch(r.color), const SizedBox(width: 8)] else ...[Text(r.icon), const SizedBox(width: 8)],
                      Expanded(
                        child: Text(
                          r.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        ),
                      ),
                      if (r.value == 0) Text('refunds cancelled the spend  ', style: TextStyle(fontSize: 11.5, color: pal.muted)),
                      Money(r.value, size: 14, color: r.value < 0 ? pal.goodInk : null),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Meter(
                    pct: r.value.abs() / reach * 100,
                    color: r.value < 0 ? pal.good : (r.color != null ? hexColor(r.color) : cs.primary),
                    height: 5,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _CoveragePanel extends StatelessWidget {
  const _CoveragePanel({required this.cov});
  final Coverage cov;

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final pal = LedgerPalette.of(context);
    final behind = cov.missing.length + cov.never.length;
    Widget pill(_CardRef c, String? note) => Chip(
      avatar: Swatch(c.color),
      label: Text(note == null ? c.name : '${c.name} · $note', style: const TextStyle(fontSize: 12)),
      visualDensity: VisualDensity.compact,
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Statement coverage · ${monthLabelLong(v.currentMonth)}', style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '${cov.recorded.length} of ${plural(cov.held, 'card')} have a statement dated this month'),
                if (behind > 0)
                  TextSpan(
                    text: ' · $behind without one',
                    style: TextStyle(color: pal.warnInk, fontWeight: FontWeight.w600),
                  ),
                if (cov.closed > 0) TextSpan(text: ' · ${cov.closed} closed, not counted'),
              ],
            ),
            style: TextStyle(fontSize: 12.5, color: pal.muted),
          ),
          if (cov.held > 0)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Show cards', style: TextStyle(fontSize: 14)),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (cov.recorded.isNotEmpty) ...[
                    const Eyebrow('Statement recorded'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [for (final c in cov.recorded) pill(_CardRef(cardIdent(c).full, c.color), null)],
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (cov.missing.isNotEmpty) ...[
                    Eyebrow('No statement recorded for ${monthLabel(v.currentMonth)}'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (c, d) in cov.missing)
                          pill(_CardRef(cardIdent(c).full, c.color), d.stmtDate.isNotEmpty ? 'last ${fmtDate(d.stmtDate)}' : null),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Hint(
                      'Their latest statement is from an earlier cycle. Card Ledger doesn’t know each bank’s billing date, so this is not a claim that one is late.',
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (cov.never.isNotEmpty) ...[
                    const Eyebrow('No statement ever recorded'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [for (final c in cov.never) pill(_CardRef(cardIdent(c).full, c.color), null)],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Name and colour, for a chip.
class _CardRef {
  const _CardRef(this.name, this.color);
  final String name;
  final String color;
}

class _StatementAlert extends StatelessWidget {
  const _StatementAlert({required this.text, required this.action});
  final String text;
  final String action;
  @override
  Widget build(BuildContext context) {
    final pal = LedgerPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(color: pal.warnWash, borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: pal.warnInk, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 13, color: pal.warnInk)),
            ),
            TextButton(onPressed: () => pushLedgerPage(context, const StatementsPage()), child: Text(action)),
          ],
        ),
      ),
    );
  }
}
