import 'package:flutter/material.dart';

import '../core/card_ident.dart';
import '../core/format.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import 'calculator.dart';
import 'card_editor.dart';
import 'common.dart';
import 'dues.dart';
import 'item_menu.dart';
import 'large_title.dart';
import 'pdf_upload.dart';
import 'scope.dart';
import 'statements_screen.dart';
import 'theme.dart';
import 'transactions_screen.dart';
import 'txn_editor.dart';

/// Every card: its latest statement, how much of the limit it uses, fee-waiver
/// and cashback-cap progress, and its statements.
class LedgerCardsScreen extends StatelessWidget {
  const LedgerCardsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final key = (ctl.pref('cardSort') as String?) ?? 'due';
    final cards = v.sortedCards(key);
    final open = cards.where((c) => !c.isClosed).toList();
    final shut = cards.where((c) => c.isClosed).toList();
    final owedCount = cards.where((c) => LedgerView.owedOf(v.latestStmtByCard[c.id]) > 0).length;
    final limit = v.totalCreditLimit;

    return LargeTitlePage(
      title: 'Cards',
      subtitle: '${plural(open.length, 'card')}${shut.isNotEmpty ? ' · ${shut.length} closed' : ''} · $owedCount awaiting payment',
      onRefresh: syncOnPull(context),
      actions: [
        IconButton(
          tooltip: 'Card → bank transfer calculator',
          icon: const Icon(Icons.calculate_outlined),
          onPressed: () => openCalculator(context),
        ),
        PopupMenuButton<String>(
          onSelected: (k) async {
            if (k.startsWith('sort:')) {
              ctl.setPref('cardSort', k.substring(5));
            } else if (k == 'unused') {
              final unused = ctl.unusedCards;
              if (unused.isEmpty) {
                toast(context, 'No unused cards — every card has transactions or statement dues');
                return;
              }
              final ok = await confirm(
                context,
                title: 'Delete ${plural(unused.length, 'unused card')}?',
                message:
                    'These have no transactions and no statement dues:\n${unused.map((c) => '• ${c.name}').join('\n')}\n\nThis cannot be undone.',
                confirmLabel: 'Delete',
                destructive: true,
              );
              if (ok) {
                final n = ctl.removeUnusedCards();
                if (context.mounted) toast(context, 'Removed ${plural(n, 'unused card')}');
              }
            }
          },
          itemBuilder: (_) => [
            for (final s in const [
              ('due', 'Sort by due date'),
              ('owed', 'Sort by amount owed'),
              ('name', 'Sort by name'),
              ('bank', 'Sort by bank'),
            ])
              CheckedPopupMenuItem(value: 'sort:${s.$1}', checked: key == s.$1, child: Text(s.$2)),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'unused', child: Text('Remove unused cards…')),
          ],
        ),
      ],
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () => openCardEditor(context),
        icon: const Icon(Icons.add_card),
        label: const Text('Add card'),
      ),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          sliver: SliverList.list(
            children: [
              if (limit > 0) ...[_CreditUsed(limit: limit), const SizedBox(height: 12)],
              if (open.isEmpty)
                EmptyNote(
                  shut.isNotEmpty
                      ? 'Every card here is marked closed.'
                      : 'No cards yet — add one by hand, or restore a backup from the web app.',
                  icon: Icons.credit_card_outlined,
                ),
              for (final c in open) ...[CardTile(card: c), const SizedBox(height: 12)],
              if (shut.isNotEmpty)
                Theme(
                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text('Closed cards (${shut.length})', style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Hint('History kept · their statements are not read'),
                    children: [
                      for (final c in shut)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: CardTile(card: c),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CreditUsed extends StatelessWidget {
  const _CreditUsed({required this.limit});
  final double limit;
  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    // unpaid statement balances on cards with a known limit
    var owed = 0.0;
    for (final c in v.activeCards) {
      if ((c.limit ?? 0) <= 0) continue;
      owed += LedgerView.owedOf(v.latestStmtByCard[c.id]);
    }
    final pct = (owed / limit * 100).clamp(0, 100).toDouble();
    final col = pct >= 70
        ? pal.bad
        : pct >= 40
        ? pal.warn
        : cs.primary;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Eyebrow('Credit used — all cards'),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.end,
                  spacing: 8,
                  children: [
                    Money(owed, size: 22, weight: FontWeight.w800),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text('of ${fmtInr(limit)}', style: TextStyle(color: pal.muted)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                pct > 0 && pct < 1 ? '<1%' : '${pct.toStringAsFixed(0)}%',
                style: TextStyle(fontWeight: FontWeight.w700, color: col),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Meter(pct: pct, color: col),
          const SizedBox(height: 6),
          const Hint('Unpaid statement balances against the sanctioned limits; a limit shared by two cards counts once.'),
        ],
      ),
    );
  }
}

/// One card's tile.
class CardTile extends StatelessWidget {
  const CardTile({super.key, required this.card});
  final LedgerCard card;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final c = card;
    final d = v.latestStmtByCard[c.id];
    final owed = LedgerView.owedOf(d);
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final totals = v.cardTotals(c.id);

    final (money, chip, moneyLabel) = _statementLine(context, v, d);

    final limit = c.limit ?? 0;
    final cb = d == null ? 0.0 : v.stmtCashback(d);
    final pts = cb == 0 && d != null && (d.pointsTotal ?? 0) > 0
        ? d.pointsTotal!
        : (cb == 0 && (c.rewardPoints ?? 0) > 0 ? c.rewardPoints! : 0.0);
    final cap = (c.cbCap ?? 0) > 0 ? v.capCashback(c) : null;
    final facts = <Widget>[
      if (c.isClosed)
        const StatusChip('Closed')
      else ...[
        if (c.annualFee <= 0) const StatusChip('Lifetime free', tone: Tone.good),
        if (c.annualFee > 0 && c.waiverSpend <= 0) StatusChip('Fee ${fmtApprox(LedgerView.feeWithGst(c))}/yr'),
        if (limit > 0 && v.limitIsShared(c)) const StatusChip('Shared limit'),
        if (cb != 0) StatusChip('${fmtInr(cb)} cashback', tone: Tone.good) else if (pts > 0) StatusChip('${nfmt(pts)} points'),
        if (cap != null && cap.reached) const StatusChip('Quarter cap reached', tone: Tone.bad),
      ],
    ];

    final ident = cardIdent(c);

    final stmts = v.statementList.where((x) => x.cardId == c.id).toList();
    final renew = v.feeRenewalText(c);

    // long-press: the card lifts out with its menu (the same actions as •••)
    return LongPressMenu(
      actions: () => cardActions(context, c),
      preview: (_) => _CardSummary(card: c),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Positioned(left: 0, top: 0, bottom: 0, width: 5, child: ColoredBox(color: hexColor(c.color))),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _CardHead(
                    card: c,
                    trailing: LedgerMenuButton(tooltip: 'More actions for ${c.name}', actions: () => cardActions(context, c)),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [Eyebrow(moneyLabel), const SizedBox(height: 2), money],
                          ),
                        ),
                        chip,
                      ],
                    ),
                  ),
                  if (!c.isClosed && limit > 0) ...[
                    const SizedBox(height: 12),
                    _Bar(
                      label: 'Statement balance',
                      value: d == null || d.totalDue == null
                          ? 'unknown of ${fmtApprox(limit)} limit'
                          : '${(owed / limit * 100).clamp(0, 100).toStringAsFixed(0)}% of ${fmtApprox(limit)} limit',
                      pct: d == null || d.totalDue == null ? 0 : owed / limit * 100,
                      color: () {
                        final p = owed / limit * 100;
                        return p >= 70
                            ? pal.bad
                            : p >= 40
                            ? pal.warn
                            : cs.primary;
                      }(),
                    ),
                  ],
                  if (!c.isClosed && c.annualFee > 0 && c.waiverSpend > 0) ...[
                    const SizedBox(height: 10),
                    () {
                      final sp = v.feeYearSpend(c);
                      final waived = sp >= c.waiverSpend;
                      return _Bar(
                        label: 'Fee waiver spend (est.)',
                        value: waived
                            ? 'reached · ${fmtApprox(sp)}'
                            : '${fmtApprox(c.waiverSpend - sp)} left of ${fmtApprox(c.waiverSpend)}',
                        pct: sp / c.waiverSpend * 100,
                        color: waived ? pal.good : pal.warn,
                      );
                    }(),
                  ],
                  if (!c.isClosed && cap != null) ...[
                    const SizedBox(height: 10),
                    _Bar(
                      label: 'Cashback cap · ${cap.window.label}',
                      value: cap.reached ? 'reached · ${fmtInr(cap.counted)}' : '${fmtInr(cap.counted)} of ${fmtInr(cap.cap)}',
                      pct: cap.pct,
                      color: cap.reached
                          ? pal.critical
                          : cap.pct >= 80
                          ? pal.warn
                          : pal.good,
                    ),
                  ],
                  if (facts.isNotEmpty) ...[const SizedBox(height: 10), Wrap(spacing: 6, runSpacing: 6, children: facts)],
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: PageStorageKey('card-${c.id}'),
                      tilePadding: const EdgeInsets.only(right: 8),
                      childrenPadding: const EdgeInsets.only(right: 8, bottom: 6),
                      title: const Text('Details', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        KV('Recorded spend (all time)', fmtInr(totals.lifetime)),
                        KV('Transactions', '${totals.rows}'),
                        KV('Credit limit', limit > 0 ? '${fmtInr(limit)}${v.limitIsShared(c) ? ' (shared)' : ''}' : 'Not recorded'),
                        if (cb != 0) KV('Cashback last statement', fmtInr(cb)),
                        if (pts > 0) KV('Reward points', nfmt(pts)),
                        KV('Annual fee', c.annualFee > 0 ? '${fmtInr(LedgerView.feeWithGst(c))}/yr' : 'Lifetime free'),
                        if (renew.isNotEmpty) KV('Renews', renew),
                        if (c.annualFee > 0 && c.waiverSpend > 0) ...[
                          KV('Waiver progress', '${fmtInr(v.feeYearSpend(c))} of ${fmtInr(c.waiverSpend)}'),
                          const Hint('Estimated from transactions recorded here over the fee year; not confirmed with the bank.'),
                        ],
                        if (cap != null) ...[
                          KV('Cashback this quarter', '${fmtInr(cap.counted)} of ${fmtInr(cap.cap)}'),
                          KV(cap.reached ? 'Over the cap by' : 'Still available', fmtInr(cap.reached ? cap.counted - cap.cap : cap.left)),
                          KV('Quarter', '${fmtDate(cap.window.from)} – ${fmtDate(cap.window.endsOn)}'),
                          KV(
                            'Ends in',
                            '${plural(cap.daysLeft, 'day')}${cap.window.day > 0 ? ' · follows the statement cycle' : ' · calendar months'}',
                          ),
                          if (cap.keys.isNotEmpty) KV('Counts only', cap.keys.join(', ')),
                          if (cap.outside != 0) KV('Other cashback this quarter', fmtInr(cap.outside)),
                        ],
                        if (stmts.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Eyebrow('Statements (${stmts.length})'),
                          for (final s in stmts)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(s.label),
                              trailing: s.total != null ? Money(s.total!, size: 13.5) : null,
                              onTap: () => pushLedgerPage(
                                context,
                                LedgerTransactionsScreen(
                                  initialFilter: TxnFilter(stmt: s.gid, card: c.id),
                                  title: ident.name,
                                  subtitle: s.label,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  // side by side, the action that settles the card on the right
                  Builder(
                    builder: (context) {
                      final txns = d != null
                          ? OutlinedButton(onPressed: () => openStatement(context, d), child: const Text('Transactions'))
                          : OutlinedButton(
                              onPressed: () => pushLedgerPage(
                                context,
                                LedgerTransactionsScreen(
                                  initialFilter: TxnFilter(card: c.id),
                                  title: ident.name,
                                ),
                              ),
                              child: const Text('View transactions'),
                            );
                      if (!(owed > 0 && d != null)) return Align(alignment: Alignment.centerLeft, child: txns);
                      return Row(
                        children: [
                          Expanded(child: txns),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonal(onPressed: () => toggleDuePaid(context, d), child: const Text('Record payment')),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The latest statement's amount, its status chip and the label above them.
(Widget, Widget, String) _statementLine(BuildContext context, LedgerView v, Due? d) {
  final pal = LedgerPalette.of(context);
  final owed = LedgerView.owedOf(d);
  // the four states a latest statement can be in stay visibly distinct
  Widget money;
  Widget chip;
  if (d == null) {
    money = Text(
      'No statement recorded',
      style: TextStyle(color: pal.muted, fontWeight: FontWeight.w600),
    );
    chip = const StatusChip('Never synced');
  } else if (d.totalDue == null) {
    money = Text(
      'Amount unavailable',
      style: TextStyle(color: pal.muted, fontWeight: FontWeight.w600),
    );
    chip = const StatusChip('Could not be read', tone: Tone.warn);
  } else if (d.totalDue! < 0) {
    money = Money(d.totalDue!.abs(), size: 20, weight: FontWeight.w800, color: pal.goodInk);
    chip = const StatusChip('In credit', tone: Tone.good);
  } else {
    money = Money(d.totalDue!, size: 20, weight: FontWeight.w800, color: owed > 0 ? null : pal.muted);
    chip = dueStateChip(v, d);
  }
  final label = d == null
      ? 'Statement'
      : owed > 0
      ? 'Unpaid statement balance'
      : 'Latest statement';
  return (money, chip, label);
}

/// The card's name, last four, network and issuer.
class _CardHead extends StatelessWidget {
  const _CardHead({required this.card, this.trailing});
  final LedgerCard card;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = card;
    final pal = LedgerPalette.of(context);
    final ident = cardIdent(c);
    final issuer = [
      (c.bank ?? '').isEmpty ? 'Issuer not recorded' : (bankInName(c) ? '' : c.bank!),
      if (c.isClosed) 'marked closed ${fmtDate(c.closed)}',
    ].where((s) => s.isNotEmpty).join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // the full name wraps rather than being cut short beside the
              // logo, the last four following its last word; the network
              // mark keeps the same corner on every card
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: ident.name,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                          if (ident.last4.isNotEmpty)
                            TextSpan(
                              text: '  ••${ident.last4}',
                              style: TextStyle(color: pal.muted, fontFeatures: tabular),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(padding: const EdgeInsets.only(top: 1), child: NetworkMark(c, height: 16)),
                ],
              ),
              if (issuer.isNotEmpty)
                Text(issuer[0].toUpperCase() + issuer.substring(1), style: TextStyle(fontSize: 12.5, color: pal.muted)),
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// A card at a glance: what the long-press menu lifts out.
class _CardSummary extends StatelessWidget {
  const _CardSummary({required this.card});
  final LedgerCard card;

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final (money, chip, label) = _statementLine(context, v, v.latestStmtByCard[card.id]);
    return Stack(
      children: [
        Positioned(left: 0, top: 0, bottom: 0, width: 5, child: ColoredBox(color: hexColor(card.color))),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CardHead(card: card),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [Eyebrow(label), const SizedBox(height: 2), money],
                    ),
                  ),
                  chip,
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What can be done to a card: its long-press menu and its ••• menu.
LedgerActionGroups cardActions(BuildContext context, LedgerCard c) {
  final ctl = CardLedgerScope.read(context);
  final v = ctl.view;
  final d = v.latestStmtByCard[c.id];
  final owed = LedgerView.owedOf(d);
  final name = cardIdent(c).name;
  return [
    [
      if (d != null && owed > 0) LedgerAction('Record payment', Icons.check_circle_outline, () => toggleDuePaid(context, d)),
      if (d != null && d.paid) LedgerAction('Mark as unpaid', Icons.undo, () => toggleDuePaid(context, d)),
      if (!c.isClosed) LedgerAction('Add expense', Icons.add, () => openTxnEditor(context, cardId: c.id)),
    ],
    [
      if (d != null) LedgerAction('Statement transactions', Icons.receipt_long_outlined, () => openStatement(context, d)),
      LedgerAction(
        'All transactions',
        Icons.list_alt,
        () => pushLedgerPage(
          context,
          LedgerTransactionsScreen(
            initialFilter: TxnFilter(card: c.id),
            title: name,
          ),
        ),
      ),
    ],
    [
      LedgerAction('Edit card', Icons.edit_outlined, () => openCardEditor(context, card: c)),
      LedgerAction('Upload statement PDF', Icons.upload_file, () => uploadStatementPdf(context), enabled: !ctl.syncing),
      if (!c.isClosed && ctl.hasSyncConnection && ctl.gidsForCard(c.id).isNotEmpty)
        LedgerAction(
          'Re-read statements',
          Icons.refresh,
          () => rereadAndReport(context, () => ctl.rereadCard(c.id)),
          enabled: !ctl.syncing,
        ),
    ],
    [
      if (c.isClosed)
        LedgerAction('Reopen card', Icons.unarchive_outlined, () => ctl.reopenCard(c.id))
      else
        LedgerAction('Mark as closed…', Icons.archive_outlined, () async {
          final ok = await confirm(
            context,
            title: 'Mark ${c.name} as closed?',
            message:
                'It keeps all its history — transactions, statements and dues — but stops counting as a card you hold: '
                'no credit limit, no fee-waiver or cap tracking, and it is no longer offered for new entries. You can reopen it later.',
            confirmLabel: 'Mark closed',
          );
          if (ok) ctl.closeCard(c.id);
        }),
      LedgerAction('Delete card…', Icons.delete_outline, destructive: true, () async {
        final v = ctl.view;
        final n = v.s.txns.where((t) => t.cardId == c.id).length;
        final dn = v.s.dues.where((d) => d.cardId == c.id).length;
        final bits = [if (n > 0) plural(n, 'transaction'), if (dn > 0) plural(dn, 'statement due')];
        final ok = await confirm(
          context,
          title: 'Delete “${c.name}”?',
          message: '${bits.isNotEmpty ? 'Its ${bits.join(' and ')} are deleted too.\n\n' : ''}This cannot be undone.',
          confirmLabel: 'Delete',
          destructive: true,
        );
        if (ok) {
          ctl.deleteCard(c.id);
          if (context.mounted) toast(context, 'Card deleted');
        }
      }),
    ],
  ];
}

class _Bar extends StatelessWidget {
  const _Bar({required this.label, required this.value, required this.pct, required this.color});
  final String label;
  final String value;
  final double pct;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final pal = LedgerPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: TextStyle(fontSize: 12.5, color: pal.muted)),
              ),
              Text(
                value,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, fontFeatures: tabular),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Meter(pct: pct <= 0 ? 0 : (pct < 2 ? 2 : pct), color: color),
        ],
      ),
    );
  }
}
