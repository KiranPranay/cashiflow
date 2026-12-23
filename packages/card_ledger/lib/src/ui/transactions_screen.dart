import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/card_ident.dart';
import '../core/format.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import 'common.dart';
import 'item_menu.dart';
import 'large_title.dart';
import 'scope.dart';
import 'theme.dart';
import 'txn_editor.dart';

/// The transactions ledger: search, filters, and every row grouped by day.
/// Pass [initialFilter] to open it scoped (one statement, one card, …).
class LedgerTransactionsScreen extends StatefulWidget {
  const LedgerTransactionsScreen({super.key, this.initialFilter = TxnFilter.all, this.title, this.subtitle});
  final TxnFilter initialFilter;
  final String? title;
  final String? subtitle;

  @override
  State<LedgerTransactionsScreen> createState() => _LedgerTransactionsScreenState();
}

class _LedgerTransactionsScreenState extends State<LedgerTransactionsScreen> {
  late TxnFilter f = widget.initialFilter;
  TxnSortKey sort = TxnSortKey.date;
  bool asc = false;
  late final TextEditingController search = TextEditingController(text: widget.initialFilter.q);

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> _pick(String title, List<(String, String)> options, String current, void Function(String) apply) async {
    final r = await showLedgerSheet<String>(
      context,
      (ctx) => _PickerSheet(title: title, options: options, selected: current),
      fullHeight: options.length > 8,
    );
    if (r != null) setState(() => apply(r));
  }

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final pal = LedgerPalette.of(context);
    final rows = v.filterTxns(f, sort: sort, ascending: asc);
    final net = rows.where((t) => t.countsAsSpend).fold<double>(0, (a, t) => a + t.amount);
    final cb = LedgerView.cashbackEarned(rows);

    // --- filter chips
    final cardName = f.card == 'all' ? null : (v.cardById(f.card)?.name ?? 'Card');
    final stmts = v.statementList.where((x) => f.card == 'all' || x.cardId == f.card).toList();
    final stmtLabel = f.stmt.isEmpty ? null : (v.statementList.where((x) => x.gid == f.stmt).firstOrNull?.label ?? 'Statement');
    final catLabel = f.cat == 'all'
        ? null
        : f.cat == 'none'
        ? 'Uncategorised'
        : (v.catById(f.cat)?.name ?? 'Category');
    final whoLabel = switch (f.who) {
      'all' => null,
      'me' => 'My own',
      'others' => 'For others',
      'open' => 'Owed to me',
      _ => v.personName(f.who.substring(2)),
    };
    final chips = <Widget>[
      _FilterChip(
        label: f.month == 'all' ? 'Month' : monthLabel(f.month),
        active: f.month != 'all',
        onTap: () => _pick(
          'Month',
          [('all', 'All months'), for (final m in v.monthsWithTxns) (m, monthLabelLong(m))],
          f.month,
          (r) => f = f.copyWith(month: r),
        ),
        onClear: () => setState(() => f = f.copyWith(month: 'all')),
      ),
      _FilterChip(
        label: cardName ?? 'Card',
        active: cardName != null,
        onTap: () =>
            _pick('Card', [('all', 'All cards'), for (final c in v.s.cards) (c.id, c.name + (c.isClosed ? ' (closed)' : ''))], f.card, (r) {
              final keepStmt = f.stmt.isEmpty || v.statementList.any((x) => x.gid == f.stmt && (r == 'all' || x.cardId == r));
              f = f.copyWith(card: r, stmt: keepStmt ? f.stmt : '');
            }),
        onClear: () => setState(() => f = f.copyWith(card: 'all', stmt: '')),
      ),
      if (stmts.isNotEmpty && (f.card != 'all' || f.stmt.isNotEmpty))
        _FilterChip(
          label: stmtLabel ?? 'Statement',
          active: stmtLabel != null,
          onTap: () => _pick(
            'Statement',
            [('', f.card == 'all' ? 'All statements' : 'All statements of this card'), for (final s in stmts) (s.gid, s.label)],
            f.stmt,
            (r) => f = f.copyWith(stmt: r),
          ),
          onClear: () => setState(() => f = f.copyWith(stmt: '')),
        ),
      _FilterChip(
        label: f.status == 'all' ? 'Type' : (TxnKind.labels[f.status] ?? f.status),
        active: f.status != 'all',
        onTap: () => _pick(
          'Type',
          [('all', 'All types'), for (final e in TxnKind.labels.entries) (e.key, e.value)],
          f.status,
          (r) => f = f.copyWith(status: r),
        ),
        onClear: () => setState(() => f = f.copyWith(status: 'all')),
      ),
      _FilterChip(
        label: catLabel ?? 'Category',
        active: catLabel != null,
        onTap: () => _pick(
          'Category',
          [('all', 'All categories'), ('none', 'Uncategorised'), for (final c in v.s.categories) (c.id, '${c.icon}  ${c.name}')],
          f.cat,
          (r) => f = f.copyWith(cat: r),
        ),
        onClear: () => setState(() => f = f.copyWith(cat: 'all')),
      ),
      if (v.anySharing || f.who != 'all')
        _FilterChip(
          label: whoLabel ?? 'Who',
          active: whoLabel != null,
          onTap: () => _pick(
            'Spent for',
            [
              ('all', 'Mine and others’'),
              ('me', 'My own spends'),
              ('others', 'Spent for others'),
              ('open', 'Owed to me (unsettled)'),
              for (final p in v.s.people) ('p:${p.id}', p.name),
            ],
            f.who,
            (r) => f = f.copyWith(who: r),
          ),
          onClear: () => setState(() => f = f.copyWith(who: 'all')),
        ),
    ];

    // --- rows, grouped by day when sorted by date
    final items = <Object>[];
    if (sort == TxnSortKey.date) {
      String? day;
      for (final t in rows) {
        if (t.date != day) {
          day = t.date;
          items.add(day);
        }
        items.add(t);
      }
    } else {
      items.addAll(rows);
    }

    final canAdd = v.activeCards.isNotEmpty;
    final actions = <Widget>[
      PopupMenuButton<String>(
        tooltip: 'Sort',
        icon: const Icon(Icons.sort),
        onSelected: (k) => setState(() {
          final key = TxnSortKey.values.byName(k);
          if (key == sort) {
            asc = !asc;
          } else {
            sort = key;
            asc = key == TxnSortKey.desc;
          }
        }),
        itemBuilder: (_) => [
          for (final k in TxnSortKey.values)
            CheckedPopupMenuItem(
              value: k.name,
              checked: sort == k,
              child: Text(switch (k) {
                TxnSortKey.date => 'Date${sort == k ? (asc ? ' (oldest first)' : ' (newest first)') : ''}',
                TxnSortKey.amount => 'Amount${sort == k ? (asc ? ' (smallest first)' : ' (largest first)') : ''}',
                TxnSortKey.desc => 'Description${sort == k ? (asc ? ' (A–Z)' : ' (Z–A)') : ''}',
              }),
            ),
        ],
      ),
    ];
    final fab = canAdd
        ? FloatingActionButton(
            heroTag: null,
            tooltip: 'Add expense',
            onPressed: () => openTxnEditor(context, cardId: f.card != 'all' && !v.isClosedCard(f.card) ? f.card : null),
            child: const Icon(Icons.add),
          )
        : null;
    // search, filters and the summary scroll with the rows, under the title
    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                controller: search,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search descriptions',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: f.q.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: 'Clear search',
                          onPressed: () => setState(() {
                            search.clear();
                            f = f.copyWith(q: '');
                          }),
                        ),
                ),
                onChanged: (s) => setState(() => f = f.copyWith(q: s)),
              ),
            ),
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final c in chips) Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: c),
                  if (!f.isDefault)
                    TextButton(
                      onPressed: () => setState(() {
                        search.clear();
                        f = TxnFilter.all;
                      }),
                      child: const Text('Clear all'),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${plural(rows.length, 'transaction')} · net spend ${fmtInr(net)}${cb != 0 ? ' · cashback ${fmtInr(cb)}' : ''}',
                      style: TextStyle(fontSize: 12.5, color: pal.muted, fontFeatures: tabular),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
        ),
      ),
      if (rows.isEmpty)
        SliverToBoxAdapter(
          child: EmptyNote(
            v.s.txns.isEmpty
                ? (v.s.cards.isEmpty
                      ? 'No transactions yet. Add a card first (Cards tab), or restore a backup from the web app.'
                      : 'No transactions yet. Tap + to add one, paste rows from Excel, or restore a backup.')
                : 'No transactions match these filters.',
            icon: Icons.receipt_long_outlined,
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 96),
          sliver: SliverList.builder(
            itemCount: items.length,
            itemBuilder: (ctx, i) {
              final it = items[i];
              if (it is String) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                  child: Text(
                    fmtDayHeading(it),
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: pal.muted, letterSpacing: 0.2),
                  ),
                );
              }
              return TxnRow(txn: it as Txn, showDate: sort != TxnSortKey.date);
            },
          ),
        ),
    ];

    // the Transactions tab: a large title; a filtered view opened from a card
    // or a chart (it has its own title): a plain bar with a back button
    if (widget.title == null) {
      return LargeTitlePage(title: 'Transactions', actions: actions, floatingActionButton: fab, slivers: slivers);
    }
    return Scaffold(
      appBar: AppBar(
        title: widget.subtitle == null
            ? Text(widget.title!)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.title!),
                  Text(
                    widget.subtitle!,
                    style: TextStyle(fontSize: 12.5, color: pal.muted, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
        actions: actions,
      ),
      floatingActionButton: fab,
      body: CustomScrollView(physics: const AlwaysScrollableScrollPhysics(), slivers: slivers),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.active, required this.onTap, required this.onClear});
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return InputChip(
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 180),
        child: Text(label, overflow: TextOverflow.ellipsis),
      ),
      selected: active,
      showCheckmark: false,
      onPressed: onTap,
      onDeleted: active ? onClear : null,
      deleteIcon: active ? const Icon(Icons.close, size: 16) : null,
      avatar: active ? null : const Icon(Icons.arrow_drop_down, size: 18),
    );
  }
}

class _PickerSheet extends StatelessWidget {
  const _PickerSheet({required this.title, required this.options, required this.selected});
  final String title;
  final List<(String, String)> options;
  final String selected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final o in options)
                  ListTile(
                    title: Text(o.$2),
                    trailing: o.$1 == selected ? Icon(Icons.check, color: cs.primary) : null,
                    selected: o.$1 == selected,
                    onTap: () => Navigator.pop(context, o.$1),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One ledger row.
class TxnRow extends StatelessWidget {
  const TxnRow({super.key, required this.txn, this.showDate = false, this.interactive = true});
  final Txn txn;
  final bool showDate;

  /// Taps, swipes and long presses (off for the copy a menu lifts out).
  final bool interactive;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final t = txn;
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final cat = v.catById(t.categoryId);
    final card = v.cardById(t.cardId);

    final (IconData? icon, String? emoji) = switch (t.kind) {
      TxnKind.payment => (Icons.account_balance_outlined, null),
      TxnKind.cashback => (Icons.auto_awesome, null),
      TxnKind.refund => (Icons.undo, null),
      _ => cat != null ? (null, cat.icon) : (Icons.shopping_bag_outlined, null),
    };

    final tags = <String>[
      if (t.kind == TxnKind.refund || (t.kind == null && t.amount < 0)) 'Refund',
      if (t.kind == TxnKind.payment) 'Bill payment',
      if (t.kind == TxnKind.cashback) 'Cashback credit',
      if (t.isShared) 'for ${v.personName(t.forId)}${t.isSettled ? ' · settled' : ''}',
    ];

    Widget amount;
    if (t.kind == TxnKind.cashback) {
      amount = Text(
        '+${fmtInr(t.cashback)}',
        style: TextStyle(fontWeight: FontWeight.w700, color: pal.goodInk, fontFeatures: tabular),
      );
    } else {
      final color = t.kind == TxnKind.payment
          ? pal.muted
          : t.amount < 0
          ? pal.goodInk
          : cs.onSurface;
      amount = Text(
        fmtInr(t.amount),
        style: TextStyle(fontWeight: FontWeight.w700, color: color, fontFeatures: tabular),
      );
    }

    final tile = ListTile(
      onTap: interactive ? () => openTxnEditor(context, txn: t) : null,
      leading: CircleAvatar(
        radius: 19,
        backgroundColor: cs.surfaceContainerHighest,
        foregroundColor: cs.onSurfaceVariant,
        child: emoji != null ? Text(emoji, style: const TextStyle(fontSize: 17)) : Icon(icon, size: 19),
      ),
      title: Text(
        t.desc.isEmpty ? '(no description)' : t.desc,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Swatch(card?.color, size: 8),
              const SizedBox(width: 6),
              Expanded(
                child: CardName(
                  card,
                  style: TextStyle(fontSize: 12.5, color: pal.muted, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          if (tags.isNotEmpty || showDate)
            Text([if (showDate) fmtDate(t.date), ...tags].join(' · '), style: TextStyle(fontSize: 12, color: pal.faint)),
        ],
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          amount,
          if (t.kind != TxnKind.cashback && t.cashback != 0)
            Text(
              '✦ ${fmtInr(t.cashback)}',
              style: TextStyle(fontSize: 11.5, color: t.cashback < 0 ? pal.badInk : pal.goodInk, fontFeatures: tabular),
            ),
        ],
      ),
    );
    if (!interactive) return tile;

    return Dismissible(
      key: ValueKey('txn-${t.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: pal.bad,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: const Icon(Icons.delete_outline, color: Colors.white),
      ),
      onDismissed: (_) {
        final undo = ctl.deleteTxn(t.id);
        if (undo != null) toast(context, 'Transaction deleted', undo: () => ctl.undoDeleteTxn(undo));
      },
      // long-press: the row lifts out (with its date) above its actions
      child: LongPressMenu(
        actions: () => txnActions(context, t),
        preview: (_) => TxnRow(txn: t, showDate: true, interactive: false),
        onPreviewTap: () => openTxnEditor(context, txn: t),
        child: tile,
      ),
    );
  }
}

/// What can be done to a row: its long-press menu.
LedgerActionGroups txnActions(BuildContext context, Txn t) {
  final ctl = CardLedgerScope.read(context);
  final v = ctl.view;
  final card = v.cardById(t.cardId);
  final value = t.kind == TxnKind.cashback ? t.cashback : t.amount;
  return [
    [
      LedgerAction('Edit', Icons.edit_outlined, () => openTxnEditor(context, txn: t)),
      // the same spend again, dated today (a monthly bill, say)
      if (card != null && !card.isClosed) LedgerAction('Duplicate', Icons.add_to_photos_outlined, () => openTxnEditor(context, template: t)),
      LedgerAction('Copy amount', Icons.content_copy, () {
        Clipboard.setData(ClipboardData(text: inputAmount(value.abs())));
        toast(context, 'Copied ${fmtInr(value.abs())}');
      }),
    ],
    [
      if (card != null)
        LedgerAction(
          'Card transactions',
          Icons.credit_card,
          () => pushLedgerPage(
            context,
            LedgerTransactionsScreen(
              initialFilter: TxnFilter(card: card.id),
              title: cardIdent(card).name,
            ),
          ),
        ),
    ],
    [
      LedgerAction('Delete', Icons.delete_outline, destructive: true, () {
        final undo = ctl.deleteTxn(t.id);
        HapticFeedback.mediumImpact();
        if (undo != null) toast(context, 'Transaction deleted', undo: () => ctl.undoDeleteTxn(undo));
      }),
    ],
  ];
}
