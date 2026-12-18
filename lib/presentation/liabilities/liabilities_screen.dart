/// What I owe, all of it, in one place.
///
/// Cards and loans together, because they are the same thing from this side of
/// the ledger and keeping them apart is how a person ends up knowing both
/// figures and never the total. The arithmetic lives in [liabilities] and
/// [amortisation]; this only draws it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/presentation/liabilities/loan_detail_sheet.dart';
import 'package:cashi_flow/presentation/liabilities/loan_editor_dialog.dart';

class LiabilitiesScreen extends ConsumerWidget {
  const LiabilitiesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsStreamProvider).value ?? const [];
    final transactions = ref.watch(transactionsStreamProvider).value ?? const [];
    final loans = ref.watch(loansStreamProvider).value ?? const [];
    final now = DateTime.now();

    final lines = liabilitiesFrom(
      accounts: accounts,
      transactions: transactions,
      loans: loans,
      asOf: now,
    );
    final owed = totalOutstanding(lines);
    final committed = monthlyCommitment(lines);
    final soonest = nextDueAmong(lines);

    return Scaffold(
      appBar: AppBar(title: const Text('What I owe')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showDialog(
          context: context,
          builder: (_) => const LoanEditorDialog(),
        ),
        // The app's theme makes every button a circle, for the notch in the
        // bottom bar. An extended one has to say otherwise or its label spills
        // out of its own background.
        shape: const StadiumBorder(),
        icon: const Icon(Icons.add),
        label: const Text('Add a loan'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          _Summary(owed: owed, committed: committed, soonest: soonest),
          if (lines.isEmpty)
            const _NothingOwed()
          else
            for (final line in lines)
              _LiabilityCard(
                line: line,
                onTap: line.kind == LiabilityKind.loan
                    ? () => _openLoan(context, loans, line.id)
                    : null,
              ),
          if (loans.any((l) => l.closed)) _ClosedLoans(loans: loans),
        ],
      ),
    );
  }

  /// Tapping a loan shows it. Changing it is a second, deliberate step.
  void _openLoan(BuildContext context, List<LoanModel> loans, String id) {
    final loan = loans.where((l) => l.id == id).firstOrNull;
    if (loan == null) return;
    openLoan(context, loan);
  }
}

/// Show a loan, with editing one deliberate step further on.
///
/// Both places that open a loan go through here, so the settled list cannot
/// quietly keep the old straight-to-the-editor behaviour.
void openLoan(BuildContext context, LoanModel loan) {
  showLoanDetailSheet(
    context,
    loan,
    onEdit: () => showDialog(
      context: context,
      builder: (_) => LoanEditorDialog(loan: loan),
    ),
  );
}

class _Summary extends StatelessWidget {
  const _Summary({
    required this.owed,
    required this.committed,
    required this.soonest,
  });

  final double owed;
  final double committed;
  final Liability? soonest;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.error.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Owed in total',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant)),
          const SizedBox(height: 6),
          Text(formatMoney(owed, withPaise: false),
              style: TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  color: scheme.onSurface)),
          if (committed > 0) ...[
            const SizedBox(height: 10),
            _Line(
              icon: Icons.event_repeat_rounded,
              text: '${formatMoney(committed, withPaise: false)} a month in '
                  'instalments',
            ),
          ],
          if (soonest?.nextDue != null)
            _Line(
              icon: Icons.schedule_rounded,
              text: '${soonest!.sentenceName} next, on '
                  '${formatDay(soonest!.nextDue!)}',
            ),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(icon, size: 15, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}

class _NothingOwed extends StatelessWidget {
  const _NothingOwed();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 48, 32, 0),
      child: Column(
        children: [
          Icon(Icons.verified_outlined, size: 64, color: scheme.primary),
          const SizedBox(height: 16),
          const Text('Nothing owed',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(
            'No card is carrying a balance and no loan is running. Add a loan '
            'here to keep its rate, instalment and remaining tenure in one '
            'place.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _LiabilityCard extends StatelessWidget {
  const _LiabilityCard({required this.line, this.onTap});

  final Liability line;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCard = line.kind == LiabilityKind.creditCard;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      clipBehavior: Clip.antiAlias,
      // An outline, because on a dark theme a card of the same colour as the
      // page behind it is not a card, it is a list of floating numbers.
      shape: RoundedRectangleBorder(
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                      isCard
                          ? Icons.credit_card_rounded
                          : Icons.account_balance_rounded,
                      size: 20,
                      color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(line.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 15)),
                        Text(line.subtitle,
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(formatMoney(line.outstanding, withPaise: false),
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: scheme.error)),
                ],
              ),
              const SizedBox(height: 12),
              _Progress(line: line),
              const SizedBox(height: 10),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  if (line.annualRate != null)
                    _Fact(
                        label: 'Rate',
                        value: '${_trim(line.annualRate!)}% a year'),
                  if (line.monthlyPayment != null)
                    _Fact(
                        label: 'Instalment',
                        value: formatMoney(line.monthlyPayment!,
                            withPaise: false)),
                  if (line.remainingLabel != null)
                    _Fact(label: 'Left to run', value: line.remainingLabel!),
                  if (line.nextDue != null)
                    _Fact(label: 'Next due', value: formatDay(line.nextDue!)),
                  if (line.creditLimit != null && line.creditLimit! > 0)
                    _Fact(
                        label: line.sharedLimitNote == null
                            ? 'Limit'
                            : 'Shared limit',
                        value:
                            formatMoney(line.creditLimit!, withPaise: false)),
                  if (line.sharedAvailable != null)
                    _Fact(
                        label: 'Left to spend',
                        value: formatMoney(line.sharedAvailable!)),
                  if (line.nextStatement != null)
                    _Fact(
                      label: 'Bill generates',
                      value: formatDay(line.nextStatement!),
                      // The countdown is the half of this worth acting on:
                      // what goes on the card after the bill is cut has a
                      // whole extra month before it has to be paid.
                      hint: _statementTiming(line.daysToNextStatement),
                    ),
                ],
              ),
              if (line.sharedLimitNote != null) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.link_rounded,
                        size: 14, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        // Worth spelling out: spending on either card leaves
                        // less for both, which is not how two cards normally
                        // behave.
                        '${line.sharedLimitNote!}, so what is spent on one '
                        'leaves less on the other.',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ],
              if (!line.settles) ...[
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline_rounded,
                        size: 14, color: scheme.error),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'The instalment does not cover the interest, so these '
                        'terms never clear the debt. Check the rate and the '
                        'instalment.',
                        style:
                            TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _trim(double value) =>
      value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value';

  /// How far off the bill is, in words. Null days means no date to count to.
  static String? _statementTiming(int? days) {
    if (days == null) return null;
    if (days == 0) return 'today';
    if (days == 1) return 'tomorrow';
    return 'in $days days';
  }
}

/// How far through this debt the user is.
///
/// A card measures the opposite way round to a loan: a full card is bad news
/// and a nearly-paid loan is good, so the bar is labelled rather than left to
/// be read as "progress" either way.
class _Progress extends StatelessWidget {
  const _Progress({required this.line});

  final Liability line;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCard = line.kind == LiabilityKind.creditCard;
    final value = isCard ? line.utilisation : line.paidShare;
    if (value == null) return const SizedBox.shrink();

    final share = value.clamp(0.0, 1.0);
    final heavy = isCard && share > 0.5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: share,
            minHeight: 6,
            backgroundColor: scheme.surfaceContainerHighest,
            valueColor: AlwaysStoppedAnimation(
                heavy ? scheme.error : scheme.primary),
          ),
        ),
        const SizedBox(height: 5),
        Text(
          isCard
              ? '${(share * 100).round()}% of the '
                  '${line.sharedLimitNote == null ? 'limit' : 'shared limit'} used'
              : '${(share * 100).round()}% paid off',
          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value, this.hint});

  final String label;
  final String value;

  /// A quieter line under the value, for context the value cannot carry on
  /// its own — how far off a date is, say.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 10,
                letterSpacing: 0.3,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant)),
        Text(value,
            style:
                const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        if (hint != null)
          Text(hint!,
              style: TextStyle(
                  fontSize: 10.5, color: scheme.onSurfaceVariant)),
      ],
    );
  }
}

/// Loans that are done with, kept rather than deleted so a paid-off loan does
/// not take its terms with it.
class _ClosedLoans extends StatelessWidget {
  const _ClosedLoans({required this.loans});

  final List<LoanModel> loans;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final closed = loans.where((l) => l.closed).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Settled',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.3,
                  color: scheme.onSurfaceVariant)),
          for (final loan in closed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.check_circle_outline,
                  color: scheme.primary, size: 20),
              title: Text(loan.name),
              subtitle: Text(loan.lender),
              onTap: () => openLoan(context, loan),
            ),
        ],
      ),
    );
  }
}
