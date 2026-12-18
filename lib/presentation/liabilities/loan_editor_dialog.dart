/// Entering a loan's terms, and seeing what they come to before saving.
///
/// The form works out the instalment from the terms, or the terms from the
/// instalment the lender actually charges — whichever the user has to hand.
/// What is owed today is never typed in, because a figure typed in once is a
/// figure that is wrong a month later.
///
/// The one exception is a loan that was already running before the app knew
/// about it: there the user copies the outstanding balance off a statement,
/// says when it was true, and the schedule carries on from there.
///
/// A whole page rather than a dialog in the middle of one. There are eight
/// things to fill in and a summary of what they come to, and on a phone a
/// dialog with the keyboard up showed four fields and none of the summary —
/// which is the one part worth seeing while the numbers are still being
/// typed.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/amortisation.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/presentation/shared/confirm_delete.dart';

class LoanEditorDialog extends ConsumerStatefulWidget {
  const LoanEditorDialog({super.key, this.loan});

  /// The loan being changed, or null when a new one is being added.
  final LoanModel? loan;

  @override
  ConsumerState<LoanEditorDialog> createState() => _LoanEditorDialogState();
}

class _LoanEditorDialogState extends ConsumerState<LoanEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _lender;
  late final TextEditingController _principal;
  late final TextEditingController _rate;
  late final TextEditingController _emi;
  late final TextEditingController _tenure;
  late final TextEditingController _outstanding;

  late DateTime _start;
  DateTime? _outstandingAsOf;
  String? _accountId;
  late bool _closed;

  bool get _isNew => widget.loan == null;

  @override
  void initState() {
    super.initState();
    final loan = widget.loan;
    _name = TextEditingController(text: loan?.name ?? '');
    _lender = TextEditingController(text: loan?.lender ?? '');
    _principal = TextEditingController(
        text: loan == null ? '' : _plain(loan.principal));
    _rate = TextEditingController(
        text: loan == null ? '' : _plain(loan.annualInterestRate));
    _emi = TextEditingController(
        text: (loan?.emiAmount ?? 0) > 0 ? _plain(loan!.emiAmount) : '');
    _tenure = TextEditingController(
        text: (loan?.tenureMonths ?? 0) > 0 ? '${loan!.tenureMonths}' : '');
    _outstanding = TextEditingController(
        text: loan?.outstandingOverride == null
            ? ''
            : _plain(loan!.outstandingOverride!));
    _start = loan?.startDate ?? DateTime.now();
    _outstandingAsOf = loan?.outstandingAsOf;
    _accountId = loan?.accountId;
    _closed = loan?.closed ?? false;
  }

  static String _plain(double value) =>
      value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value';

  @override
  void dispose() {
    for (final c in [
      _name,
      _lender,
      _principal,
      _rate,
      _emi,
      _tenure,
      _outstanding
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  double get _principalValue => double.tryParse(_principal.text.trim()) ?? 0;
  double get _rateValue => double.tryParse(_rate.text.trim()) ?? 0;
  double get _emiValue => double.tryParse(_emi.text.trim()) ?? 0;
  int get _tenureValue => int.tryParse(_tenure.text.trim()) ?? 0;
  double? get _outstandingValue {
    final text = _outstanding.text.trim();
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  /// When the typed balance was true.
  ///
  /// A balance with no date behind it does not mean "no date": the schedule
  /// then runs from the loan's own start, and the form reports a figure the
  /// user never typed — enter 3,23,358 and watch it preview 1,01,218. Today
  /// is the only sensible default, because today is when they are reading it
  /// off a statement, and the row below stays tappable to say otherwise.
  DateTime? get _balanceAsOf {
    if (_outstandingValue == null) return null;
    final fixed = _outstandingAsOf;
    if (fixed != null) return fixed;
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  LoanTerms get _terms => LoanTerms(
        principal: _principalValue,
        annualRate: _rateValue,
        months: _tenureValue,
        start: _start,
        emi: _emiValue > 0 ? _emiValue : null,
        outstandingOverride: _outstandingValue,
        outstandingAsOf: _balanceAsOf,
      );

  bool get _canSave =>
      _name.text.trim().isNotEmpty && _principalValue > 0 && _tenureValue > 0;

  Future<void> _save() async {
    final repo = ref.read(loanRepositoryProvider);
    final loan = LoanModel(
      id: widget.loan?.id ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      name: _name.text.trim(),
      lender: _lender.text.trim(),
      principal: _principalValue,
      annualInterestRate: _rateValue,
      emiAmount: _emiValue,
      tenureMonths: _tenureValue,
      startDate: _start,
      accountId: _accountId,
      outstandingOverride: _outstandingValue,
      outstandingAsOf: _balanceAsOf,
      closed: _closed,
    );
    if (_isNew) {
      await repo.addLoan(loan);
    } else {
      await repo.updateLoan(loan);
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final loan = widget.loan;
    if (loan == null) return;
    final sure = await confirmDelete(
      context,
      title: 'Remove this loan?',
      message: 'Its terms go with it. If it has been paid off, mark it '
          'settled instead and it stays on the list.',
    );
    if (!sure) return;
    await ref.read(loanRepositoryProvider).deleteLoan(loan.id);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickStart() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: 'First instalment due',
    );
    if (picked != null) setState(() => _start = picked);
  }

  Future<void> _pickAsOf() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _outstandingAsOf ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: 'Balance is as of',
    );
    if (picked != null) setState(() => _outstandingAsOf = picked);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsStreamProvider).value ?? const [];
    final scheme = Theme.of(context).colorScheme;

    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isNew ? 'Add a loan' : 'Loan'),
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Cancel',
            onPressed: () => Navigator.of(context).pop(),
          ),
          actions: [
            if (!_isNew)
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Remove',
                color: scheme.error,
                onPressed: _delete,
              ),
          ],
        ),
        // Always on screen, so the answer to "can I save this yet?" never
        // depends on how far down the form has been scrolled.
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            onPressed: _canSave ? _save : null,
            style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48)),
            child: const Text('Save'),
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            _field(_name, 'What is it?', hint: 'Car loan'),
            _field(_lender, 'Who is it with?', hint: 'Kotak'),
            _field(_principal, 'Amount borrowed', number: true),
            Row(
              children: [
                Expanded(
                    child: _field(_rate, 'Rate % a year', number: true)),
                const SizedBox(width: 12),
                Expanded(
                    child: _field(_tenure, 'Months', number: false, whole: true)),
              ],
            ),
            _field(_emi, 'Instalment the lender charges', number: true,
                help: _emiHelp()),
            const SizedBox(height: 12),
            _DateRow(
              label: 'First instalment due',
              value: formatDay(_start),
              onTap: _pickStart,
            ),
            const SizedBox(height: 16),
            _AccountPicker(
              accounts: accounts,
              value: _accountId,
              onChanged: (id) => setState(() => _accountId = id),
            ),
            const Divider(height: 28),

            // For a loan that has been running for years, the honest thing is
            // to let the user copy one figure off a statement rather than
            // invent a start date that makes the arithmetic come out.
            Text('Already part way through?',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            Text(
              'Put in what you owe now and when that was true, and the rest is '
              'worked out from there.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            _field(_outstanding, 'Owed now (optional)', number: true),
            if (_outstandingValue != null)
              _DateRow(
                label: 'That figure is as of',
                value: _balanceAsOf == null
                    ? 'Pick a date'
                    : formatDay(_balanceAsOf!),
                onTap: _pickAsOf,
              ),
            if (!_isNew) ...[
              const Divider(height: 28),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _closed,
                onChanged: (v) => setState(() => _closed = v),
                title: const Text('Settled'),
                subtitle: const Text('Keeps it on record, off the total.'),
              ),
            ],
            const SizedBox(height: 16),
            _Preview(terms: _terms, enabled: _canSave),
          ],
        ),
      ),
    );
  }

  /// Says what the instalment would be if the user does not know it, so the
  /// field can be left blank without the schedule being a guess.
  String? _emiHelp() {
    if (_emiValue > 0) return null;
    if (_principalValue <= 0 || _tenureValue <= 0) return null;
    final worked = emiFor(
        principal: _principalValue,
        annualRate: _rateValue,
        months: _tenureValue);
    return 'Leave blank and these terms come to '
        '${formatMoney(worked, withPaise: false)} a month.';
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool number = false,
    bool whole = false,
    String? help,
  }) =>
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: controller,
          keyboardType: number || whole
              ? TextInputType.numberWithOptions(decimal: number)
              : TextInputType.text,
          inputFormatters: whole
              ? [FilteringTextInputFormatter.digitsOnly]
              : number
                  ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))]
                  : null,
          textCapitalization:
              number || whole ? TextCapitalization.none : TextCapitalization.words,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            helperText: help,
            helperMaxLines: 2,
            isDense: true,
          ),
          onChanged: (_) => setState(() {}),
        ),
      );
}

/// What the terms as typed actually come to, before anything is saved.
///
/// Worth showing in the form rather than only on the list: a rate typed with
/// the decimal point in the wrong place is obvious here and invisible once it
/// is a row among others.
class _Preview extends StatelessWidget {
  const _Preview({required this.terms, required this.enabled});

  final LoanTerms terms;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!enabled) return const SizedBox.shrink();

    final standing = standingAt(terms, DateTime.now());
    final interest = totalInterestOf(terms);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!standing.settles)
            Text(
              'The instalment does not cover the interest, so these terms '
              'never clear the debt.',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.error),
            )
          else ...[
            _row('Owed now', formatMoney(standing.outstanding, withPaise: false)),
            _row('Instalment',
                '${formatMoney(standing.instalment, withPaise: false)} a month'),
            _row('Left to run', standing.remainingTenureLabel),
            if (standing.nextDue != null)
              _row('Next due', formatDay(standing.nextDue!)),
            if (standing.lastDue != null)
              _row('Last instalment', formatDay(standing.lastDue!)),
            _row('Interest still to pay',
                formatMoney(standing.interestRemaining, withPaise: false)),
            _row('Interest over the whole loan',
                formatMoney(interest, withPaise: false)),
          ],
        ],
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            Text(value,
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w700)),
          ],
        ),
      );
}

class _DateRow extends StatelessWidget {
  const _DateRow({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(Icons.event_rounded, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
                child: Text(label, style: const TextStyle(fontSize: 13))),
            Text(value,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

class _AccountPicker extends StatelessWidget {
  const _AccountPicker({
    required this.accounts,
    required this.value,
    required this.onChanged,
  });

  final List accounts;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (accounts.isEmpty) return const SizedBox.shrink();
    return DropdownButtonFormField<String?>(
      initialValue: value,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Paid from',
        isDense: true,
      ),
      items: [
        const DropdownMenuItem<String?>(
            value: null, child: Text('Not saying')),
        for (final a in accounts)
          DropdownMenuItem<String?>(value: a.id as String, child: Text(a.name)),
      ],
      onChanged: onChanged,
    );
  }
}
