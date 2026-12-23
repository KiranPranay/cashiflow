import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/format.dart';
import '../core/json_util.dart';
import '../core/ledger_state.dart';
import '../core/models.dart';
import 'common.dart';
import 'scope.dart';
import 'theme.dart';

Future<void> openCardEditor(BuildContext context, {LedgerCard? card}) async {
  final msg = await showLedgerSheet<String>(context, (ctx) => CardEditor(card: card));
  if (msg != null && context.mounted) toast(context, msg);
}

/// Add or edit a card: name, colour, limit, fee and waiver, cashback cap.
class CardEditor extends StatefulWidget {
  const CardEditor({super.key, this.card});
  final LedgerCard? card;
  @override
  State<CardEditor> createState() => _CardEditorState();
}

class _CardEditorState extends State<CardEditor> {
  late final LedgerCard? c = widget.card;
  late final name = TextEditingController(text: c?.name ?? '');
  late final bank = TextEditingController(text: c?.bank ?? '');
  late final limit = TextEditingController(text: (c?.limit ?? 0) > 0 ? groupIndian(c!.limit!.round().toString()) : '');
  late final points = TextEditingController(text: (c?.rewardPoints ?? 0) > 0 ? c!.rewardPoints!.round().toString() : '');
  late final fee = TextEditingController(text: (c?.annualFee ?? 0) > 0 ? groupIndian(c!.annualFee.round().toString()) : '');
  late final waiver = TextEditingController(text: (c?.waiverSpend ?? 0) > 0 ? groupIndian(c!.waiverSpend.round().toString()) : '');
  late final feeDay = TextEditingController(text: (c?.feeDay ?? 0) > 0 ? '${c!.feeDay}' : '');
  late final cap = TextEditingController(text: (c?.cbCap ?? 0) > 0 ? groupIndian(c!.cbCap!.round().toString()) : '');
  late final capDay = TextEditingController(text: c?.cbCapDay != null ? '${c!.cbCapDay}' : '');
  late final capKeys = TextEditingController(text: c?.cbCapKeys.join(', ') ?? '');
  late String color;
  late String network = c?.network ?? '';
  late bool annual = (c?.annualFee ?? 0) > 0;
  late bool gst = c?.feeGst ?? true;
  late int feeMonth = c?.feeMonth ?? 0;
  late int capFrom = c?.cbCapFrom ?? 3;
  bool tried = false;

  @override
  void initState() {
    super.initState();
    color = c?.color ?? CardLedgerScope.read(context).nextCardColor();
  }

  @override
  void dispose() {
    for (final t in [name, bank, limit, points, fee, waiver, feeDay, cap, capDay, capKeys]) {
      t.dispose();
    }
    super.dispose();
  }

  double _rs(TextEditingController t) {
    final v = parseRupees(t.text) ?? 0;
    return v > 0 ? v : 0;
  }

  void _save() {
    setState(() => tried = true);
    final n = name.text.trim();
    if (n.isEmpty) return;
    final ctl = CardLedgerScope.read(context);
    final lim = _rs(limit);
    final capV = _rs(cap);
    final capD = int.tryParse(capDay.text.trim()) ?? 0;
    final keys = capKeys.text.split(',').map((k) => k.trim().toLowerCase()).where((k) => k.isNotEmpty).take(20).toList();
    final base = c ?? LedgerCard(id: newId(), name: n, color: color);
    final card = base.copyWith(
      name: n,
      color: color,
      bank: bank.text.trim().isEmpty ? (c?.bank) : bank.text.trim(),
      network: CardNetwork.isKey(network) ? network : null,
      // typed in by hand ⇒ statements stop overwriting it; cleared ⇒ automatic again
      limit: lim > 0 ? lim : null,
      limitSrc: lim > 0 ? 'manual' : null,
      rewardPoints: _rs(points) > 0 ? _rs(points).roundToDouble() : null,
      annualFee: annual ? _rs(fee) : 0,
      feeGst: annual ? gst : true,
      waiverSpend: annual ? _rs(waiver) : 0,
      feeMonth: annual ? feeMonth : 0,
      feeDay: annual ? (int.tryParse(feeDay.text.trim()) ?? 0).clamp(0, 31) : 0,
      // the cap is independent of the fee — a lifetime-free card can still cap its cashback
      cbCap: capV > 0 ? capV : null,
      cbCapFrom: capV > 0 ? capFrom : null,
      cbCapDay: capV > 0 && capD >= 1 && capD <= 31 ? capD : null,
      cbCapKeys: capV > 0 ? keys : const [],
    );
    ctl.saveCard(card);
    Navigator.pop(context, c == null ? 'Card added' : 'Card updated');
  }

  @override
  Widget build(BuildContext context) {
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final money = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];
    const gap = SizedBox(height: 14);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        automaticallyImplyLeading: false,
        title: Text(c == null ? 'Add card' : 'Edit card'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save card')),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, 8, 16, 32 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          TextField(
            controller: name,
            autofocus: c == null,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              labelText: 'Card name',
              hintText: 'e.g. Amazon Pay ICICI ••1234',
              helperText: 'End it with ••1234 to show the last four digits apart.',
              errorText: tried && name.text.trim().isEmpty ? 'Give the card a name.' : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
          gap,
          const Eyebrow('Colour'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final col in kCardColors)
                GestureDetector(
                  onTap: () => setState(() => color = col),
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: hexColor(col),
                      shape: BoxShape.circle,
                      border: Border.all(color: color == col ? cs.onSurface : Colors.transparent, width: 3),
                    ),
                    child: color == col ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
                  ),
                ),
            ],
          ),
          gap,
          TextField(
            controller: bank,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Bank (optional)'),
          ),
          gap,
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: network,
            decoration: const InputDecoration(labelText: 'Network'),
            items: [
              const DropdownMenuItem(value: '', child: Text('Automatic (from statements or the name)')),
              for (final k in CardNetwork.keys) DropdownMenuItem(value: k, child: Text(CardNetwork.label(k))),
            ],
            onChanged: (k) => setState(() => network = k ?? ''),
          ),
          gap,
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: limit,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: money,
                  decoration: const InputDecoration(labelText: 'Credit limit (₹)', helperText: 'Blank = from statements'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: points,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Reward points', helperText: 'Statement wins'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Eyebrow('Annual fee'),
          const SizedBox(height: 8),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Lifetime free')),
              ButtonSegment(value: true, label: Text('Annual fee')),
            ],
            selected: {annual},
            onSelectionChanged: (s) => setState(() => annual = s.first),
          ),
          if (annual) ...[
            gap,
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: fee,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: money,
                    decoration: const InputDecoration(labelText: 'Fee (₹)'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: gst,
                    title: const Text('+ 18% GST'),
                    onChanged: (b) => setState(() => gst = b ?? true),
                  ),
                ),
              ],
            ),
            gap,
            TextField(
              controller: waiver,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: money,
              decoration: const InputDecoration(labelText: 'Spend that waives the fee (₹)', helperText: 'Blank if it cannot be waived'),
            ),
            gap,
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: DropdownButtonFormField<int>(
                    isExpanded: true,
                    initialValue: feeMonth,
                    decoration: const InputDecoration(labelText: 'Fee year starts'),
                    items: [
                      const DropdownMenuItem(value: 0, child: Text('Rolling 12 months')),
                      for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(kMonthsLong[m - 1])),
                    ],
                    onChanged: (m) => setState(() => feeMonth = m ?? 0),
                  ),
                ),
                if (feeMonth > 0) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: feeDay,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(labelText: 'Day'),
                    ),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 20),
          const Eyebrow('Quarterly cashback cap'),
          const SizedBox(height: 4),
          const Hint(
            'Some cards cap the cashback they pay per quarter (Flipkart Axis: ₹4,000 on Flipkart, Cleartrip, Myntra). Leave blank for no cap.',
          ),
          gap,
          TextField(
            controller: cap,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: money,
            decoration: const InputDecoration(labelText: 'Cap per quarter (₹)'),
            onChanged: (_) => setState(() {}),
          ),
          if (_rs(cap) > 0) ...[
            gap,
            DropdownButtonFormField<int>(
              isExpanded: true,
              initialValue: capFrom,
              decoration: const InputDecoration(labelText: 'Quarters end in'),
              items: const [
                DropdownMenuItem(value: 3, child: Text('Mar · Jun · Sep · Dec (calendar)')),
                DropdownMenuItem(value: 1, child: Text('Jan · Apr · Jul · Oct')),
                DropdownMenuItem(value: 2, child: Text('Feb · May · Aug · Nov')),
              ],
              onChanged: (m) => setState(() => capFrom = m ?? 3),
            ),
            gap,
            TextField(
              controller: capDay,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Statement day (optional)',
                helperText: 'With 15, a quarter runs 16 Mar – 15 Jun. Blank = whole calendar months.',
                helperMaxLines: 2,
              ),
            ),
            gap,
            TextField(
              controller: capKeys,
              decoration: const InputDecoration(
                labelText: 'Only these merchants (optional)',
                hintText: 'flipkart, cleartrip, myntra',
                helperText: 'Comma-separated. Blank = all cashback on the card.',
              ),
            ),
            const SizedBox(height: 8),
            Hint(
              'Counted from the cashback earned on this card’s transactions in the quarter — not from what the bank has paid.',
              color: pal.muted,
            ),
          ],
        ],
      ),
    );
  }
}
