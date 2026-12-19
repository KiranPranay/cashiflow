import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/card_ident.dart';
import '../core/format.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import '../data/ledger_controller.dart';
import 'common.dart';
import 'pdf_upload.dart';
import 'scope.dart';
import 'statements_screen.dart';
import 'theme.dart';
import 'transactions_screen.dart';

/// The status pill for a statement.
StatusChip dueStateChip(LedgerView v, Due d) {
  if (d.paid) return const StatusChip('Paid', tone: Tone.good, icon: Icons.check);
  final t = d.totalDue;
  if (t != null && t < 0) return const StatusChip('Credit balance', tone: Tone.good);
  if (t != null && t == 0) return const StatusChip('No payment required', tone: Tone.good);
  if (d.dueDate == null) return const StatusChip('Due date unavailable', tone: Tone.warn);
  final n = v.daysUntil(d.dueDate!);
  final tone = t == null ? Tone.warn : n < 0 ? Tone.bad : n <= kDueSoonDays ? Tone.warn : Tone.neutral;
  return StatusChip(relWhen(n), tone: tone);
}

/// Opens a statement's rows.
void openStatement(BuildContext context, Due d) {
  final v = CardLedgerScope.read(context).view;
  final c = v.cardById(d.cardId);
  pushLedgerPage(
    context,
    LedgerTransactionsScreen(
      initialFilter: TxnFilter(stmt: d.gid, card: d.cardId),
      title: cardIdent(c).name.isEmpty ? 'Statement' : cardIdent(c).name,
      subtitle: (d.from != null && d.to != null)
          ? '${fmtDate(d.from)} – ${fmtDate(d.to)}'
          : d.stmtDate.isNotEmpty
              ? 'Statement of ${fmtDate(d.stmtDate)}'
              : 'Statement',
    ),
  );
}

void toggleDuePaid(BuildContext context, Due d) {
  final c = CardLedgerScope.read(context);
  final nowPaid = !d.paid;
  c.setDuePaid(d.id, nowPaid);
  nowPaid ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
  if (!nowPaid) {
    toast(context, 'Payment record undone');
  } else {
    toast(context, 'Recorded as paid — your own record, it does not pay the bank', undo: () => c.setDuePaid(d.id, false));
  }
}

/// What is owed, what is overdue and what is next — the Overview's lead.
class PaymentSummaryPanel extends StatelessWidget {
  const PaymentSummaryPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final c = CardLedgerScope.of(context);
    final v = c.view;
    final p = v.paymentPicture();
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;

    if (!p.anyStatements) {
      return Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Eyebrow('Payment status'),
          const SizedBox(height: 6),
          Text('Unknown — no statements imported', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
          const SizedBox(height: 4),
          Hint(c.hasSyncConnection
              ? 'Sync your statements to see what is owed, and by when. Spending below is unaffected.'
              : 'Connect Gmail to read your statements, or restore a backup from the web app. Spending below is unaffected.'),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (c.hasSyncConnection) const SyncStatementsButton(),
            OutlinedButton.icon(onPressed: () => uploadStatementPdf(context), icon: const Icon(Icons.upload_file), label: const Text('Upload PDF')),
            TextButton(onPressed: () => pushLedgerPage(context, const StatementsPage()), child: const Text('Statement settings')),
          ]),
        ]),
      );
    }

    final qual = <String>[
      if (p.unreadable > 0) plural(p.unreadable, 'unreadable amount'),
      if (p.noStatement > 0) '${plural(p.noStatement, 'card')} without a statement',
    ];

    Widget cell(Widget child) => Expanded(child: Padding(padding: const EdgeInsets.only(top: 14), child: child));

    Widget overdue;
    if (p.overdue.isNotEmpty) {
      final worst = v.daysUntil(p.overdue.first.dueDate!);
      final card = v.cardById(p.overdue.first.cardId);
      overdue = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Eyebrow('Overdue', color: pal.badInk),
        const SizedBox(height: 4),
        Money(p.overdueTotal, size: 18, weight: FontWeight.w700, color: pal.badInk),
        const SizedBox(height: 4),
        StatusChip(relWhen(worst), tone: Tone.bad),
        const SizedBox(height: 4),
        Hint(p.overdue.length == 1 ? cardIdent(card).full : '${p.overdue.length} cards past their due date'),
      ]);
    } else {
      overdue = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Eyebrow('Overdue'),
        const SizedBox(height: 4),
        Text('None', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: pal.goodInk)),
        const SizedBox(height: 4),
        const Hint('No deadline has passed unpaid.'),
      ]);
    }

    Widget next;
    if (p.nextDate != null) {
      final n = v.daysUntil(p.nextDate!);
      final card = v.cardById(p.nextGroup.first.cardId);
      next = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Eyebrow('Next due'),
        const SizedBox(height: 4),
        Money(p.nextTotal, size: 18, weight: FontWeight.w700),
        const SizedBox(height: 4),
        StatusChip(relWhen(n), tone: n <= kDueSoonDays ? Tone.warn : Tone.neutral),
        const SizedBox(height: 4),
        Hint(p.nextGroup.length > 1
            ? '${p.nextGroup.length} cards due ${fmtDate(p.nextDate)}'
            : '${cardIdent(card).full} · ${fmtDate(p.nextDate)}'),
      ]);
    } else {
      next = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Eyebrow('Next due'),
        const SizedBox(height: 4),
        Text('Nothing scheduled', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: pal.muted)),
        const SizedBox(height: 4),
        Hint(p.undated > 0 ? '${plural(p.undated, 'unpaid statement')} reported no due date.' : 'No upcoming deadline recorded.'),
      ]);
    }

    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Eyebrow(qual.isNotEmpty ? 'Known unpaid dues' : 'Unpaid statement dues'),
        const SizedBox(height: 6),
        if (p.payable.isNotEmpty) ...[
          Money(p.known, size: 30, weight: FontWeight.w800),
          const SizedBox(height: 2),
          Hint('Across ${plural(p.payable.length, 'card')}'),
        ] else ...[
          Row(children: [
            Icon(Icons.check_circle, color: pal.good, size: 22),
            const SizedBox(width: 8),
            Text('All statements settled', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: pal.goodInk)),
          ]),
          const SizedBox(height: 2),
          const Hint('Every imported statement is marked paid.'),
        ],
        if (qual.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.warning_amber_rounded, size: 16, color: pal.warnInk),
            const SizedBox(width: 6),
            Expanded(child: Text(qual.join(' · '), style: TextStyle(fontSize: 12.5, color: pal.warnInk, fontWeight: FontWeight.w600))),
          ]),
        ],
        Divider(height: 24, color: cs.outlineVariant),
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            cell(overdue),
            VerticalDivider(width: 24, color: cs.outlineVariant),
            cell(next),
          ]),
        ),
      ]),
    );
  }
}

/// The latest statement per card, grouped by urgency.
class DuesBoard extends StatelessWidget {
  const DuesBoard({super.key});

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final groups = v.duesBoard();
    if (groups.values.every((l) => l.isEmpty)) return const SizedBox.shrink();
    final pal = LedgerPalette.of(context);
    final children = <Widget>[];
    for (final b in DueBucket.values) {
      final rows = groups[b]!;
      if (rows.isEmpty) continue;
      if (b == DueBucket.done) {
        final paid = rows.where((d) => d.paid).fold<double>(0, (a, d) => a + ((d.totalDue ?? 0) > 0 ? d.totalDue! : 0));
        children.add(Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 4),
            childrenPadding: EdgeInsets.zero,
            title: Text('${b.label} (${rows.length})', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
            subtitle: Hint('${plural(rows.length, 'card')} need no payment${paid > 0 ? ' · ${fmtInr(paid)} recorded as paid' : ''}'),
            children: [for (final d in rows) DueTile(due: d, bucket: b)],
          ),
        ));
        continue;
      }
      final color = switch (b) {
        DueBucket.overdue => pal.badInk,
        DueBucket.soon => pal.warnInk,
        _ => pal.muted,
      };
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
        child: Text('${b.label.toUpperCase()}  ${rows.length}',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 0.5, color: color)),
      ));
      for (final d in rows) {
        children.add(DueTile(due: d, bucket: b));
      }
    }
    return Panel(
      title: 'Statement dues',
      subtitle: 'Latest statement per card · “Record payment” marks it paid here; it does not pay the bank',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

/// One statement: the card, what it asks for, by when — tap for details.
class DueTile extends StatelessWidget {
  const DueTile({super.key, required this.due, required this.bucket});
  final Due due;
  final DueBucket bucket;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final d = due;
    final c = v.cardById(d.cardId);
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final stripe = switch (bucket) {
      DueBucket.overdue => pal.bad,
      DueBucket.soon => pal.warn,
      DueBucket.done => pal.good,
      _ => cs.outline,
    };

    Widget amount;
    final t = d.totalDue;
    if (t == null) {
      amount = Text('Amount unavailable', style: TextStyle(color: pal.muted, fontWeight: FontWeight.w600));
    } else if (t < 0) {
      amount = Text('${fmtInr(t.abs())} in credit', style: TextStyle(color: pal.goodInk, fontWeight: FontWeight.w700, fontFeatures: tabular));
    } else {
      amount = Money(t, size: 17, weight: FontWeight.w700);
    }
    final bankText = dueBankText(c);
    final check = v.stmtSpendCheck(d);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Expandable(
        key: PageStorageKey('due-${d.id}'),
        stripe: stripe,
        header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // the card's colour leads its name, as on the Transactions list
          Row(children: [
            Swatch(c?.color),
            const SizedBox(width: 8),
            Expanded(child: CardName(c)),
            if (check != null) ...[
              const SizedBox(width: 6),
              StatusChip(check.none ? 'no rows read' : 'rows don’t add up', tone: Tone.warn),
            ],
          ]),
          // bank and network, when known (no line left holding a lone dot)
          if (bankText.isNotEmpty || cardNetwork(c).key.isNotEmpty) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 18),
              child: Row(children: [
                if (bankText.isNotEmpty)
                  Flexible(child: Text(bankText, style: TextStyle(fontSize: 12, color: pal.muted), overflow: TextOverflow.ellipsis)),
                if (bankText.isNotEmpty) const SizedBox(width: 6),
                NetworkMark(c),
              ]),
            ),
          ],
          const SizedBox(height: 8),
          Row(children: [
            amount,
            const SizedBox(width: 10),
            Flexible(child: Align(alignment: Alignment.centerLeft, child: dueStateChip(v, d))),
          ]),
          const SizedBox(height: 4),
          Text(
            [
              d.minDue != null ? 'Min ${fmtInr(d.minDue)}' : 'Min not reported',
              d.dueDate != null ? 'Due ${fmtDate(d.dueDate)}' : 'Due date —',
            ].join(' · '),
            style: TextStyle(fontSize: 12.5, color: pal.muted, fontFeatures: tabular),
          ),
        ]),
        body: _DueDetail(due: d, card: c, check: check),
      ),
    );
  }
}

/// A tappable row that opens to show more. Its open state survives scrolling
/// and rebuilds (via PageStorage, keyed by the widget's key).
class Expandable extends StatefulWidget {
  const Expandable({super.key, required this.header, required this.body, this.stripe, this.initiallyOpen = false});
  final Widget header;
  final Widget body;
  final Color? stripe;
  final bool initiallyOpen;
  @override
  State<Expandable> createState() => _ExpandableState();
}

class _ExpandableState extends State<Expandable> {
  late bool open = (PageStorage.maybeOf(context)?.readState(context) as bool?) ?? widget.initiallyOpen;

  void _toggle() {
    setState(() => open = !open);
    PageStorage.maybeOf(context)?.writeState(context, open);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pal = LedgerPalette.of(context);
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        Padding(
          padding: EdgeInsets.only(left: widget.stripe != null ? 4 : 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            InkWell(
              onTap: _toggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: widget.header),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(Icons.expand_more, color: pal.faint),
                  ),
                ]),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: open
                  ? Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 14), child: widget.body)
                  : const SizedBox(width: double.infinity),
            ),
          ]),
        ),
        if (widget.stripe != null)
          Positioned(left: 0, top: 0, bottom: 0, width: 4, child: ColoredBox(color: widget.stripe!)),
      ]),
    );
  }
}

class _DueDetail extends StatelessWidget {
  const _DueDetail({required this.due, required this.card, required this.check});
  final Due due;
  final LedgerCard? card;
  final SpendCheck? check;

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final d = due;
    final c = card;
    final pal = LedgerPalette.of(context);
    final payable = LedgerView.owedOf(d) > 0;
    final cb = v.stmtCashback(d);
    final pts = cb == 0 && (d.pointsTotal ?? 0) > 0
        ? d.pointsTotal!
        : (cb == 0 && (c?.rewardPoints ?? 0) > 0 ? c!.rewardPoints! : 0.0);
    final limit = c?.limit ?? 0;
    final ratio = (limit > 0 && (d.totalDue ?? 0) > 0) ? (d.totalDue! / limit * 100).clamp(0, 100) : null;
    final sm = d.summary;

    Widget recon(String title, List<(String, double)> rows, String note) => Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: pal.warnWash, borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: pal.warnInk)),
            for (final r in rows) KV(r.$1, fmtInr(r.$2)),
            Hint(note),
          ]),
        );

    final chk = check;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      KV('Period', d.from != null && d.to != null ? '${fmtDate(d.from)} – ${fmtDate(d.to)}' : d.stmtDate.isNotEmpty ? fmtDate(d.stmtDate) : 'Not reported'),
      KV('Balance vs limit', ratio != null ? '${ratio.toStringAsFixed(0)}% of ${fmtInr(limit)}' : (limit > 0 ? 'nothing outstanding' : 'limit unknown')),
      KV(cb != 0 ? 'Cashback earned' : 'Reward points',
          cb != 0 ? fmtInr(cb) : pts > 0 ? '${nfmt(pts)} pts${(d.points ?? 0) > 0 ? ' · +${nfmt(d.points)} this cycle' : ''}' : 'Not reported'),
      if (chk != null && chk.none)
        recon('No transactions could be read from this statement', [('Statement says spent this cycle', chk.stated)],
            'The dues above are the bank’s own figures and are unaffected — only the transaction list is empty.'),
      if (chk != null && !chk.none && !chk.spendOk)
        recon('These transactions do not add up to the statement', [
          ('Statement says spent this cycle${chk.withFees ? ', with fees' : ''}', chk.stated),
          ('${plural(chk.rows, 'purchase')} read', chk.read),
          (chk.off < 0 ? '= missing' : '= extra', chk.off.abs()),
        ], 'A row was misread or did not come through. The dues above are the bank’s own figures.'),
      if (chk?.credit != null)
        recon('Payments and credits do not add up to the statement', [
          ('Statement says paid in or credited', chk!.credit!.stated),
          ('${plural(chk.credit!.rows, 'payment or credit', 'payments and credits')} read', chk.credit!.read),
          (chk.credit!.off < 0 ? '= missing' : '= extra', chk.credit!.off.abs()),
        ], 'A refund, payment or cashback credit did not come through, or was misread.'),
      if (sm != null)
        Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('How the total was reached', style: TextStyle(fontWeight: FontWeight.w700)),
            KV('Previous balance', fmtInr(sm.prevBalance)),
            KV('− Payments', fmtInr(sm.payments)),
            if (sm.credits != 0) KV('− Credits', fmtInr(sm.credits)),
            KV('+ Purchases this cycle', fmtInr(sm.purchases)),
            KV('= Total due', fmtInr(d.totalDue)),
          ]),
        ),
      if (c?.isClosed ?? false) ...[
        const SizedBox(height: 8),
        Hint('This card was marked closed on ${fmtDate(c!.closed)}.'),
      ],
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (payable)
          FilledButton.tonalIcon(
            onPressed: () => toggleDuePaid(context, d),
            icon: const Icon(Icons.check, size: 18),
            label: const Text('Record payment'),
          )
        else if (d.paid)
          OutlinedButton.icon(
            onPressed: () => toggleDuePaid(context, d),
            icon: const Icon(Icons.undo, size: 18),
            label: const Text('Undo payment'),
          ),
        OutlinedButton(onPressed: () => openStatement(context, d), child: const Text('Statement transactions')),
        if (!(c?.isClosed ?? false) && !d.gid.startsWith('upload:') && !d.gid.startsWith('sample:') && _ctl(context).hasSyncConnection)
          TextButton.icon(
            onPressed: _ctl(context).syncing
                ? null
                : () => rereadAndReport(context, () => _ctl(context).rereadStatement(d.gid)),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Re-read this statement'),
          ),
      ]),
      if (d.gid.startsWith('upload:')) ...[
        const SizedBox(height: 6),
        const Hint('Read from a PDF in Files — read the PDF again to refresh it.'),
      ],
    ]);
  }
}

/// A compact dues card for a host app's dashboard: what is owed and what is
/// next. Needs a [CardLedgerScope] above it, or pass [controller].
///
/// ```dart
/// CardLedgerDuesSummary(onTap: () => context.push('/cards'))
/// ```
class CardLedgerDuesSummary extends StatelessWidget {
  const CardLedgerDuesSummary({super.key, this.onTap, this.controller});
  final VoidCallback? onTap;
  final CardLedgerController? controller;

  @override
  Widget build(BuildContext context) {
    final ctl = controller;
    if (ctl != null && CardLedgerScope.maybeOf(context) != ctl) {
      return CardLedgerScope(controller: ctl, child: CardLedgerDuesSummary(onTap: onTap));
    }
    final c = CardLedgerScope.of(context);
    final cs = Theme.of(context).colorScheme;
    final pal = LedgerPalette.of(context);
    if (!c.loaded) {
      return const Card(child: SizedBox(height: 96, child: Center(child: CircularProgressIndicator.adaptive())));
    }
    final v = c.view;
    final p = v.paymentPicture();
    final next = p.nextGroup.isEmpty ? null : p.nextGroup.first;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            CircleAvatar(
              backgroundColor: cs.primaryContainer,
              foregroundColor: cs.onPrimaryContainer,
              child: const Icon(Icons.credit_card),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Credit card dues', style: TextStyle(fontSize: 12.5, color: pal.muted, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                if (!p.anyStatements)
                  const Text('No statements yet', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16))
                else if (p.payable.isEmpty)
                  Text('All settled', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18, color: pal.goodInk))
                else
                  Money(p.known, size: 20, weight: FontWeight.w800),
                const SizedBox(height: 2),
                if (p.overdue.isNotEmpty)
                  Text('${fmtInr(p.overdueTotal)} overdue', style: TextStyle(color: pal.badInk, fontWeight: FontWeight.w600, fontSize: 12.5))
                else if (next != null)
                  Text('Next: ${fmtInr(p.nextTotal)} · ${relWhen(v.daysUntil(next.dueDate!)).toLowerCase()}',
                      style: TextStyle(color: pal.muted, fontSize: 12.5, fontFeatures: tabular)),
              ]),
            ),
            if (onTap != null) Icon(Icons.chevron_right, color: pal.faint),
          ]),
        ),
      ),
    );
  }
}

CardLedgerController _ctl(BuildContext context) => CardLedgerScope.of(context);
