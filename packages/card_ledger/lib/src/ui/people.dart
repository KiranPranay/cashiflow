import 'package:flutter/material.dart';

import '../core/format.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import 'common.dart';
import 'large_title.dart';
import 'scope.dart';
import 'theme.dart';
import 'transactions_screen.dart';

/// Money other people owe you for spends you put on your cards — the mirror
/// of the dues board. Silent until something is marked as shared.
class OwedPanel extends StatelessWidget {
  const OwedPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final pal = LedgerPalette.of(context);
    final rows = v.owedByPerson();
    final open = rows.where((r) => r.amount != 0 || r.count > 0).toList();
    final total = rows.fold<double>(0, (a, r) => a + r.amount);
    final people = open.where((r) => r.count > 0).length;
    String age(String iso) {
      final n = -v.daysUntil(iso);
      return n <= 0
          ? 'today'
          : n == 1
          ? '1 day'
          : '$n days';
    }

    return Panel(
      title: 'Owed to me',
      subtitle: 'Spends you made for other people. Your card still owes the bank the full amount.',
      trailing: TextButton(
        onPressed: () => pushLedgerPage(
          context,
          const LedgerTransactionsScreen(
            initialFilter: TxnFilter(who: 'others'),
            title: 'Spent for others',
          ),
        ),
        child: const Text('All'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Eyebrow('Still to come back'),
          const SizedBox(height: 4),
          Money(total, size: 24, weight: FontWeight.w800),
          Hint(people > 0 ? plural(people, 'person', 'people') : 'Everything has been received'),
          const SizedBox(height: 8),
          if (open.isEmpty) const Hint('No shared spends yet. Mark one with “Spent for” when you add or edit a transaction.'),
          for (final r in open)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(r.person.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                r.count > 0
                    ? '${plural(r.count, 'unsettled spend')}${r.oldest.isNotEmpty ? ' · oldest ${age(r.oldest)} ago' : ''}'
                    : 'Nothing outstanding',
              ),
              onTap: () => pushLedgerPage(
                context,
                LedgerTransactionsScreen(
                  initialFilter: TxnFilter(who: 'p:${r.person.id}'),
                  title: r.person.name,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Money(r.amount, size: 15, color: r.amount < 0 ? pal.goodInk : null),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: r.count > 0 ? () => openReceiptSheet(context, r.person.id) : null,
                    child: const Text('Received'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> openReceiptSheet(BuildContext context, String personId) async {
  final msg = await showLedgerSheet<String>(context, (ctx) => ReceiptSheet(personId: personId));
  if (msg != null && context.mounted) toast(context, msg);
}

/// Records money coming back from a person and settles the spends it covers.
class ReceiptSheet extends StatefulWidget {
  const ReceiptSheet({super.key, required this.personId});
  final String personId;
  @override
  State<ReceiptSheet> createState() => _ReceiptSheetState();
}

class _ReceiptSheetState extends State<ReceiptSheet> {
  late String personId = widget.personId;
  late Set<String> picked;
  late String date;
  final amount = TextEditingController();
  final note = TextEditingController();
  final bank = TextEditingController();
  final last4 = TextEditingController();
  final otherApp = TextEditingController();
  String acctId = '';
  String app = '';
  bool amountTouched = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    final ctl = CardLedgerScope.read(context);
    final v = ctl.view;
    date = v.today;
    _pickAll(v);
    final lastAcct = ctl.pref('lastAcct') as String?;
    acctId = v.s.accts.any((a) => a.id == lastAcct) ? lastAcct! : (v.s.accts.isNotEmpty ? v.s.accts.first.id : 'new');
    final lastApp = ctl.pref('lastApp') as String?;
    app = v.s.apps.contains(lastApp) ? lastApp! : (v.s.apps.isNotEmpty ? v.s.apps.first : 'other');
  }

  void _pickAll(LedgerView v) {
    picked = v.openSpendsFor(personId).map((t) => t.id).toSet();
    if (!amountTouched) amount.text = inputAmount(_sum(v));
  }

  double _sum(LedgerView v) => v.s.txns.where((t) => picked.contains(t.id)).fold(0, (a, t) => a + t.amount);

  @override
  void dispose() {
    for (final c in [amount, note, bank, last4, otherApp]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final ctl = CardLedgerScope.read(context);
    if (picked.isEmpty) return setState(() => error = 'Tick at least one spend this money settles.');
    var a = acctId;
    if (a == 'new') {
      if (bank.text.trim().isEmpty && last4.text.trim().isEmpty) {
        return setState(() => error = 'Name the account the money arrived in (bank and last four digits).');
      }
      a = ctl.addAccount(bank: bank.text, last4: last4.text).id;
    }
    var how = app;
    if (how == 'other') {
      how = otherApp.text.trim();
      if (how.isEmpty) return setState(() => error = 'Say how the money reached you.');
    }
    final r = ctl.recordReceipt(
      personId: personId,
      date: date,
      txnIds: picked.toList(),
      amount: parseRupees(amount.text),
      acctId: a,
      app: how,
      note: note.text.trim(),
    );
    Navigator.pop(context, 'Received ${fmtInr(r.amount)} from ${ctl.view.personName(personId)}');
  }

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final pal = LedgerPalette.of(context);
    final rows = v.openSpendsFor(personId);
    final sum = _sum(v);
    final got = parseRupees(amount.text) ?? sum;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        automaticallyImplyLeading: false,
        title: const Text('Record money received'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: personId,
            decoration: const InputDecoration(labelText: 'From'),
            items: [for (final p in v.s.people) DropdownMenuItem(value: p.id, child: Text(p.name))],
            onChanged: (id) => setState(() {
              personId = id ?? personId;
              _pickAll(v);
            }),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(child: Eyebrow('Spends this settles')),
              TextButton(onPressed: () => setState(() => _pickAll(v)), child: const Text('All')),
              TextButton(onPressed: () => setState(() => picked = {}), child: const Text('None')),
            ],
          ),
          if (rows.isEmpty) const Hint('Nothing unsettled for this person.'),
          for (final t in rows)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: picked.contains(t.id),
              onChanged: (on) => setState(() {
                on == true ? picked.add(t.id) : picked.remove(t.id);
                if (!amountTouched) amount.text = inputAmount(_sum(v));
              }),
              title: Text(t.desc.isEmpty ? '(no description)' : t.desc),
              subtitle: Text('${fmtDate(t.date)} · ${v.cardById(t.cardId)?.name ?? ''}'),
              secondary: Money(t.amount, size: 14),
            ),
          const SizedBox(height: 8),
          TextField(
            controller: amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Amount received (₹)', helperText: 'Ticked spends add up to ${fmtInr(sum)}'),
            onChanged: (_) => setState(() => amountTouched = true),
          ),
          if ((got - sum).abs() >= 0.01 && picked.isNotEmpty) ...[
            const SizedBox(height: 4),
            Hint(
              got < sum
                  ? '${fmtInr(sum - got)} less than the spends — they are still all marked settled.'
                  : '${fmtInr(got - sum)} more than the spends.',
              color: pal.warnInk,
            ),
          ],
          const SizedBox(height: 12),
          InkWell(
            onTap: () async {
              final d = await pickDate(context, initial: parseIso(date) ?? DateTime.now());
              if (d != null) setState(() => date = isoOf(d));
            },
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'Received on'),
              child: Text(fmtDayHeading(date)),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: acctId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Into account'),
            items: [
              for (final a in v.s.accts) DropdownMenuItem(value: a.id, child: Text(a.label)),
              const DropdownMenuItem(value: 'new', child: Text('+ Another account…')),
            ],
            onChanged: (id) => setState(() => acctId = id ?? acctId),
          ),
          if (acctId == 'new') ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: bank,
                    decoration: const InputDecoration(labelText: 'Bank'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: last4,
                    keyboardType: TextInputType.number,
                    maxLength: 4,
                    decoration: const InputDecoration(labelText: 'Last 4', counterText: ''),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: app,
            decoration: const InputDecoration(labelText: 'Via'),
            items: [
              for (final a in v.s.apps) DropdownMenuItem(value: a, child: Text(a)),
              const DropdownMenuItem(value: 'other', child: Text('Something else…')),
            ],
            onChanged: (x) => setState(() => app = x ?? app),
          ),
          if (app == 'other') ...[
            const SizedBox(height: 8),
            TextField(
              controller: otherApp,
              decoration: const InputDecoration(labelText: 'How it arrived'),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: note,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
          ),
          if (error.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              error,
              style: TextStyle(color: pal.badInk, fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

/// People you spend for, the receipts recorded, and your savings accounts.
class PeopleScreen extends StatelessWidget {
  const PeopleScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final owed = {for (final r in v.owedByPerson()) r.person.id: r};
    final rcpts = List<Receipt>.of(v.s.rcpts)..sort((a, b) => b.date.compareTo(a.date));
    return Scaffold(
      appBar: AppBar(title: const Text('People & receipts')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        children: [
          const SectionHeader('People'),
          if (v.s.people.isEmpty) const Hint('Nobody yet. Choose “Spent for → Someone new…” when adding a transaction.'),
          for (final p in v.s.people)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${fmtInr(owed[p.id]?.amount ?? 0)} outstanding · ${fmtInr(owed[p.id]?.settled ?? 0)} settled'),
                trailing: PopupMenuButton<String>(
                  onSelected: (k) async {
                    if (k == 'rename') {
                      final name = await _ask(context, 'Rename', p.name);
                      if (name != null) ctl.renamePerson(p.id, name);
                    } else if (k == 'receipt') {
                      if (context.mounted) await openReceiptSheet(context, p.id);
                    } else if (k == 'remove') {
                      if (!ctl.removePerson(p.id) && context.mounted) {
                        toast(context, '${p.name} still has spends against them — change those first');
                      }
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'receipt', child: Text('Record money received')),
                    PopupMenuItem(value: 'rename', child: Text('Rename')),
                    PopupMenuItem(value: 'remove', child: Text('Remove')),
                  ],
                ),
                onTap: () => pushLedgerPage(
                  context,
                  LedgerTransactionsScreen(
                    initialFilter: TxnFilter(who: 'p:${p.id}'),
                    title: p.name,
                  ),
                ),
              ),
            ),
          const SectionHeader('Receipts'),
          if (rcpts.isEmpty) const Hint('No money recorded as received yet.'),
          for (final r in rcpts)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text('${fmtInr(r.amount)} from ${v.personName(r.personId)}', style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  [
                    fmtDate(r.date),
                    if (v.acctById(r.acctId) != null) v.acctById(r.acctId)!.label,
                    if (r.app.isNotEmpty) r.app,
                    plural(r.txnIds.length, 'spend'),
                    if (r.note.isNotEmpty) r.note,
                  ].join(' · '),
                ),
                trailing: TextButton(
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Undo this receipt?',
                      message:
                          '${fmtInr(r.amount)} from ${v.personName(r.personId)}, received ${fmtDate(r.date)}.\n\n'
                          'Its spends go back to being owed to you. The transactions themselves are not touched.',
                      confirmLabel: 'Undo receipt',
                    );
                    if (ok) ctl.undoReceipt(r.id);
                  },
                  child: const Text('Undo'),
                ),
              ),
            ),
          const SectionHeader('Your savings accounts'),
          if (v.s.accts.isEmpty) const Hint('Added when you record money received.'),
          for (final a in v.s.accts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_balance_outlined),
              title: Text(a.label),
              subtitle: a.nick.isNotEmpty ? Text(a.bank) : null,
            ),
        ],
      ),
    );
  }
}

Future<String?> _ask(BuildContext context, String title, String initial) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
      ],
    ),
  );
}
