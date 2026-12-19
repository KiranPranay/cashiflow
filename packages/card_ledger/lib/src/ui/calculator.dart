import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/format.dart';
import '../core/ledger_view.dart';
import '../core/transfer.dart';
import 'common.dart';
import 'scope.dart';
import 'theme.dart';

Future<void> openCalculator(BuildContext context) => showLedgerSheet<void>(context, (ctx) => const TransferCalculator());

/// Card → bank transfer: what to transact so a given amount reaches the bank,
/// or what reaches the bank from a given transaction.
class TransferCalculator extends StatefulWidget {
  const TransferCalculator({super.key});
  @override
  State<TransferCalculator> createState() => _TransferCalculatorState();
}

class _TransferCalculatorState extends State<TransferCalculator> {
  final amount = TextEditingController();
  late final TextEditingController rate;
  late final TextEditingController flat;
  late bool gst;
  late bool toBank;
  late String cardId;

  @override
  void initState() {
    super.initState();
    final ctl = CardLedgerScope.read(context);
    final saved = ctl.pref('calc');
    final m = saved is Map ? saved : const {};
    rate = TextEditingController(text: m['ratePct'] != null ? '${m['ratePct']}' : '2.00');
    flat = TextEditingController(text: (m['flat'] is num && m['flat'] != 0) ? '${m['flat']}' : '');
    gst = m['gst'] == true;
    toBank = m['mode'] != 'gross';
    final cid = m['cardId'];
    cardId = cid is String && ctl.view.activeCards.any((c) => c.id == cid) ? cid : '';
  }

  void _remember() {
    CardLedgerScope.read(context).setPref('calc', {
      'ratePct': double.tryParse(rate.text) ?? 0,
      'flat': double.tryParse(flat.text) ?? 0,
      'gst': gst,
      'mode': toBank ? 'net' : 'gross',
      'cardId': cardId,
    });
  }

  @override
  void dispose() {
    amount.dispose();
    rate.dispose();
    flat.dispose();
    super.dispose();
  }

  TransferResult _calc({double? amt, bool? bank}) => transferMath(
    amount: amt ?? parseRupees(amount.text) ?? 0,
    ratePct: double.tryParse(rate.text) ?? 0,
    flat: double.tryParse(flat.text) ?? 0,
    gst: gst,
    toBank: bank ?? toBank,
  );

  @override
  Widget build(BuildContext context) {
    final v = CardLedgerScope.of(context).view;
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final r = _calc();
    final pct = double.tryParse(rate.text) ?? 0;
    final card = v.cardById(cardId);
    final head = (card != null && (card.limit ?? 0) > 0)
        ? (
            limit: card.limit!,
            owed: LedgerView.owedOf(v.latestDueByCard[card.id]),
            free: card.limit! - LedgerView.owedOf(v.latestDueByCard[card.id]),
          )
        : null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        automaticallyImplyLeading: false,
        title: const Text('Card → bank transfer'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        // scrolling puts the keyboard away (the number pad has no return key)
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Bank receives')),
              ButtonSegment(value: false, label: Text('I transact')),
            ],
            selected: {toBank},
            onSelectionChanged: (s) => setState(() {
              toBank = s.first;
              _remember();
            }),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: tabular),
            decoration: InputDecoration(
              labelText: toBank ? 'Amount to reach your bank (₹)' : 'Amount you will transact (₹)',
              prefixText: '₹ ',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: rate,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Charge %', suffixText: '%'),
                  onChanged: (_) => setState(_remember),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: flat,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Fixed fee (₹)'),
                  onChanged: (_) => setState(_remember),
                ),
              ),
            ],
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: gst,
            title: const Text('18% GST on the charge'),
            onChanged: (b) => setState(() {
              gst = b;
              _remember();
            }),
          ),
          DropdownButtonFormField<String>(
            initialValue: cardId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Check against card (optional)'),
            items: [
              const DropdownMenuItem(value: '', child: Text('— No card —')),
              for (final c in v.activeCards)
                DropdownMenuItem(
                  value: c.id,
                  child: Text(c.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (id) => setState(() {
              cardId = id ?? '';
              _remember();
            }),
          ),
          const SizedBox(height: 16),
          if (!r.ok)
            Hint(r.why)
          else
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Eyebrow(toBank ? 'Transact this amount' : 'Reaches your bank'),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(child: Money(toBank ? r.gross : r.net, size: 28, weight: FontWeight.w800)),
                      IconButton(
                        tooltip: 'Copy',
                        icon: const Icon(Icons.copy),
                        onPressed: () {
                          final val = (toBank ? r.gross : r.net).toStringAsFixed(2);
                          Clipboard.setData(ClipboardData(text: val));
                          toast(context, 'Copied $val');
                        },
                      ),
                    ],
                  ),
                  Hint(toBank ? 'to receive ${fmtInr(r.net)} in your bank' : 'after ${fmtInr(r.charges)} of charges on ${fmtInr(r.gross)}'),
                  const Divider(height: 24),
                  KV('Transaction amount', fmtInr(r.gross)),
                  KV(
                    'Charge (${fmtPct(pct)}${(double.tryParse(flat.text) ?? 0) > 0 ? ' + ${fmtInr(double.tryParse(flat.text))}' : ''})',
                    '− ${fmtInr(r.fee)}',
                  ),
                  if (r.gstAmt > 0) KV('GST on the charge (18%)', '− ${fmtInr(r.gstAmt)}'),
                  KV('Credited to your bank', fmtInr(r.net)),
                  const SizedBox(height: 8),
                  Text(
                    'You pay ${fmtInr(r.charges)} in charges: ${fmtPct(r.charges / r.gross * 100)} of what you transact, '
                    'which is ${fmtPct(r.effPct)} of what reaches your bank. The whole ${fmtInr(r.gross)} goes on the card bill.',
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (toBank) ...[
                    const SizedBox(height: 12),
                    const Eyebrow('Transact a rounder number'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final step in const [1.0, 10.0, 100.0])
                          () {
                            final g = roundUpTo(r.gross, step);
                            final rr = _calc(amt: g, bank: false);
                            if (!rr.ok) return const SizedBox.shrink();
                            final extra = rr.net - r.net;
                            return ActionChip(
                              label: Text(
                                '${fmtInr(g)} · ${extra >= 0.005 ? '+${fmtInr(extra)}' : 'exact'}',
                                style: const TextStyle(fontFeatures: tabular),
                              ),
                              onPressed: () => setState(() {
                                toBank = false;
                                amount.text = g.toStringAsFixed(2);
                                _remember();
                              }),
                            );
                          }(),
                      ],
                    ),
                  ],
                  if (head != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      r.gross > head.free
                          ? '⚠ ${fmtInr(r.gross)} is more than the ${fmtInr(head.free)} estimated to be free on ${card!.name} (${fmtInr(head.limit)} limit less ${fmtInr(head.owed)} unpaid).'
                          : '${fmtInr(head.free)} estimated to be free on ${card!.name} — ${fmtInr(head.limit)} limit less ${fmtInr(head.owed)} unpaid. The bank’s live available limit may differ.',
                      style: TextStyle(fontSize: 12.5, color: r.gross > head.free ? pal.badInk : pal.muted),
                    ),
                  ] else if (cardId.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Hint('No credit limit recorded for this card, so headroom cannot be checked.'),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
