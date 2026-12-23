import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/format.dart';
import '../core/models.dart';
import '../core/txn_rules.dart';
import 'common.dart';
import 'large_title.dart';
import 'scope.dart';
import 'theme.dart';

/// Opens the add (no [txn]) or edit form.
///
/// [template] starts a new row as a copy of another one, dated today.
Future<void> openTxnEditor(BuildContext context, {Txn? txn, String? cardId, Txn? template}) async {
  final v = CardLedgerScope.read(context).view;
  if (txn == null && v.s.cards.isEmpty) {
    toast(context, 'Add a card first (Cards tab)');
    return;
  }
  if (txn == null && v.activeCards.isEmpty) {
    toast(context, 'Every card is marked closed — reopen one, or add a card, first');
    return;
  }
  final saved = await showLedgerSheet<String>(context, (ctx) => TxnEditor(txn: txn, cardId: cardId, template: template));
  if (saved != null && context.mounted) toast(context, saved);
}

class TxnEditor extends StatefulWidget {
  const TxnEditor({super.key, this.txn, this.cardId, this.template});
  final Txn? txn;
  final String? cardId;

  /// A row to copy into a new one (dated today); ignored with [txn].
  final Txn? template;
  @override
  State<TxnEditor> createState() => _TxnEditorState();
}

class _TxnEditorState extends State<TxnEditor> {
  late final Txn? t = widget.txn;

  /// What the form starts from: the row being edited, or the one being copied.
  late final Txn? src = widget.txn ?? widget.template;
  late final TextEditingController amount = TextEditingController(text: src == null ? '' : _num(src!.amount));
  late final TextEditingController desc = TextEditingController(text: src?.desc ?? '');
  late final TextEditingController cashback = TextEditingController(text: src == null || src!.cashback == 0 ? '' : _num(src!.cashback));
  late final TextEditingController newName = TextEditingController();
  late String date;
  late String cardId;
  late String categoryId;
  late String kind;
  late String forId;
  bool categoryTouched = false;
  bool submitted = false;

  static String _num(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void initState() {
    super.initState();
    final v = CardLedgerScope.read(context).view;
    date = t?.date ?? v.today;
    final copied = widget.template?.cardId;
    cardId =
        t?.cardId ??
        (copied != null && !v.isClosedCard(copied) && v.cardById(copied) != null ? copied : null) ??
        widget.cardId ??
        (v.activeCards.isNotEmpty ? v.activeCards.first.id : v.s.cards.first.id);
    categoryId = (src?.categoryId != null && v.catById(src!.categoryId) != null) ? src!.categoryId! : '';
    kind = (src?.kind == TxnKind.payment || src?.kind == TxnKind.cashback) ? src!.kind! : KindChoice.auto;
    forId = src?.forId ?? '';
    categoryTouched = src != null;
  }

  @override
  void dispose() {
    amount.dispose();
    desc.dispose();
    cashback.dispose();
    newName.dispose();
    super.dispose();
  }

  double get _amount => parseRupees(amount.text.replaceAll('−', '-')) ?? double.nan;
  double get _cashback => parseRupees(cashback.text.replaceAll('−', '-')) ?? 0;

  Future<void> _pickDate() async {
    final d = await pickDate(context, initial: parseIso(date) ?? DateTime.now());
    if (d != null) setState(() => date = isoOf(d));
  }

  void _save() {
    setState(() => submitted = true);
    final ctl = CardLedgerScope.read(context);
    final err = txnFormError(date: date, amount: _amount, choice: kind, cashback: _cashback, existing: t);
    if (err.isNotEmpty) return;
    var who = forId;
    if (who == 'new') {
      final p = ctl.addPerson(newName.text);
      if (p == null) return;
      who = p.id;
    }
    ctl.saveTxn(
      existing: t,
      date: date,
      amount: _amount,
      kindChoice: kind,
      cardId: cardId,
      categoryId: categoryId,
      desc: desc.text.trim(),
      cashback: _cashback,
      forId: who,
    );
    Navigator.pop(context, t == null ? 'Expense added' : 'Saved');
  }

  Future<void> _delete() async {
    final ctl = CardLedgerScope.read(context);
    final ok = await confirm(
      context,
      title: 'Delete this transaction?',
      message:
          '${t!.desc.isEmpty ? '(no description)' : t!.desc}\n${fmtDate(t!.date)} · ${fmtInr(t!.amount)}'
          '${t!.stmtGid != null ? '\n\nIt came from a statement, so re-reading that statement in the web app would bring it back.' : ''}',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final undo = ctl.deleteTxn(t!.id);
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.pop(context);
    if (undo != null) {
      messenger?.showSnackBar(
        SnackBar(
          content: const Text('Transaction deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () => ctl.undoDeleteTxn(undo)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final pal = LedgerPalette.of(context);
    final a = _amount;
    final err = txnFormError(date: date, amount: a, choice: kind, cashback: _cashback, existing: t);
    String hint;
    Color? hintColor;
    if (!a.isFinite) {
      hint = 'Type follows the sign of the amount — enter a refund as a negative number, or choose a Type.';
    } else if (err.isNotEmpty) {
      hint = '⚠ $err';
      hintColor = pal.badInk;
    } else {
      final r = resolveTxn(kind, a, t);
      hint = 'Saves as ${TxnKind.labels[r.kind]}${r.amount != a ? ' · amount stored as ${fmtInr(r.amount)}' : ''}.';
    }
    final shareable = () {
      if (!a.isFinite) return kind != KindChoice.payment && kind != KindChoice.cashback;
      final r = resolveTxn(kind, a, t);
      return r.kind != TxnKind.payment && r.kind != TxnKind.cashback;
    }();
    final settled = t?.isSettled ?? false;
    final cards = v.s.cards.where((c) => !c.isClosed || c.id == t?.cardId).toList();
    if (!cards.any((c) => c.id == cardId) && cards.isNotEmpty) cardId = cards.first.id;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        automaticallyImplyLeading: false,
        title: Text(t == null ? 'Add expense' : 'Edit expense'),
        actions: [
          if (t != null)
            IconButton(
              tooltip: 'Delete',
              icon: Icon(Icons.delete_outline, color: pal.bad),
              onPressed: _delete,
            ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          const SizedBox(width: 4),
          FilledButton(onPressed: _save, child: const Text('Save')),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          TextField(
            controller: amount,
            autofocus: t == null,
            keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-−]'))],
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: tabular),
            decoration: const InputDecoration(labelText: 'Amount (₹)', prefixText: '₹ '),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 6),
          Text(hint, style: TextStyle(fontSize: 12.5, color: hintColor ?? pal.muted)),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: kind,
            decoration: const InputDecoration(labelText: 'Type'),
            items: const [
              DropdownMenuItem(value: KindChoice.auto, child: Text('Automatic (from the sign)')),
              DropdownMenuItem(value: KindChoice.spend, child: Text('Purchase')),
              DropdownMenuItem(value: KindChoice.refund, child: Text('Refund')),
              DropdownMenuItem(value: KindChoice.payment, child: Text('Bill payment')),
              DropdownMenuItem(value: KindChoice.cashback, child: Text('Cashback credit')),
            ],
            onChanged: (k) => setState(() => kind = k ?? KindChoice.auto),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: _pickDate,
                  borderRadius: BorderRadius.circular(10),
                  child: InputDecorator(
                    decoration: const InputDecoration(labelText: 'Date', suffixIcon: Icon(Icons.calendar_today, size: 18)),
                    child: Text(fmtDayHeading(date)),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            initialValue: cardId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Card'),
            items: [
              for (final c in cards)
                DropdownMenuItem(
                  value: c.id,
                  child: Row(
                    children: [
                      Swatch(c.color),
                      const SizedBox(width: 8),
                      Expanded(child: Text(c.name + (c.isClosed ? ' (closed)' : ''), overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
            ],
            onChanged: (id) => setState(() => cardId = id ?? cardId),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: desc,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Description'),
            onChanged: (s) {
              // keep suggesting a category from the description until one is picked by hand
              if (!categoryTouched) setState(() => categoryId = v.categorize(s));
            },
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            key: ValueKey('cat-$categoryId'),
            initialValue: categoryId,
            isExpanded: true,
            decoration: InputDecoration(labelText: 'Category', helperText: categoryTouched ? null : 'Suggested from the description'),
            items: [
              const DropdownMenuItem(value: '', child: Text('— Uncategorised —')),
              for (final c in v.s.categories) DropdownMenuItem(value: c.id, child: Text('${c.icon}  ${c.name}')),
            ],
            onChanged: (id) => setState(() {
              categoryId = id ?? '';
              categoryTouched = true;
            }),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: cashback,
            keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-−]'))],
            decoration: InputDecoration(
              labelText: kind == KindChoice.cashback ? 'Cashback credited (₹)' : 'Cashback earned (₹)',
              helperText: kind == KindChoice.cashback ? 'The value of the payout' : 'Optional · negative for a reversal on a refund',
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (shareable) ...[
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: settled ? forId : (forId.isEmpty || v.personById(forId) != null || forId == 'new' ? forId : ''),
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Spent for',
                helperText: settled
                    ? 'Settled by a receipt on ${fmtDate(v.rcptById(t!.rcptId)?.date ?? t!.date)} — undo that receipt to change this.'
                    : forId.isEmpty
                    ? 'Counts as your own spending.'
                    : forId == 'new'
                    ? 'They are added to your list and this spend is marked as theirs.'
                    : '${v.personName(forId)} owes you this until you record the money coming back.',
                helperMaxLines: 3,
              ),
              items: [
                const DropdownMenuItem(value: '', child: Text('Myself')),
                for (final p in v.s.people) DropdownMenuItem(value: p.id, child: Text(p.name)),
                const DropdownMenuItem(value: 'new', child: Text('+ Someone new…')),
              ],
              onChanged: settled ? null : (id) => setState(() => forId = id ?? ''),
            ),
            if (forId == 'new') ...[
              const SizedBox(height: 10),
              TextField(
                controller: newName,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: 'Their name',
                  errorText: submitted && newName.text.trim().isEmpty ? 'Type the name of the person this spend was for.' : null,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ],
          if (t?.stmtGid != null) ...[
            const SizedBox(height: 16),
            const Hint(
              'Read from a statement. Editing it here changes only this ledger; re-reading the statement in the web app restores what the bank printed.',
            ),
          ],
        ],
      ),
    );
  }
}
