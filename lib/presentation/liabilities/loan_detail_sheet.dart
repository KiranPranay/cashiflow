/// A loan, read-only.
///
/// Tapping a loan used to open the editor, with every figure sitting in a live
/// text field. Looking up what you owe should not put you one stray tap away
/// from changing the rate on it, and on a phone the difference between reading
/// and editing is a thumb's width. So tapping now opens this, and editing is a
/// button you have to mean to press.
///
/// It also shows the things the editor cannot: what the next instalments
/// actually cost, split into interest and principal. That is the question a
/// loan screen exists to answer, and it is never worth typing in.
library;

import 'package:flutter/material.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/amortisation.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';

Future<void> showLoanDetailSheet(
  BuildContext context,
  LoanModel loan, {
  required VoidCallback onEdit,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => LoanDetailSheet(loan: loan, onEdit: onEdit),
  );
}

class LoanDetailSheet extends StatelessWidget {
  const LoanDetailSheet({
    super.key,
    required this.loan,
    required this.onEdit,
    this.asOf,
  });

  final LoanModel loan;
  final VoidCallback onEdit;

  /// The day to read the loan as of. Injected so a test does not have to
  /// depend on what today happens to be.
  final DateTime? asOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final now = asOf ?? DateTime.now();
    final standing = loan.standing(now);
    final schedule = scheduleFor(loan.terms);
    final upcoming = schedule.where((i) => i.due.isAfter(now)).take(3).toList();

    // Measured against what was borrowed, not against the balance the loan
    // was typed in with — see liabilities.dart for why that matters.
    final borrowed = loan.principal > standing.outstanding
        ? loan.principal
        : loan.terms.openingBalance;
    final paidShare = borrowed <= 0
        ? null
        : ((borrowed - standing.outstanding) / borrowed).clamp(0.0, 1.0);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        children: [
          Text(loan.name,
              style: const TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w800)),
          if (loan.lender.trim().isNotEmpty)
            Text(loan.lender.trim(),
                style:
                    TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          const SizedBox(height: 18),

          Text(standing.isSettled ? 'Settled' : 'Owed now',
              style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 0.3,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant)),
          Text(formatMoney(standing.outstanding, withPaise: false),
              style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  color: scheme.error)),

          if (paidShare != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: paidShare,
                minHeight: 6,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${(paidShare * 100).round()}% paid off · '
              '${formatMoney(borrowed - standing.outstanding, withPaise: false)} '
              'of ${formatMoney(borrowed, withPaise: false)}',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],

          if (!standing.settles) ...[
            const SizedBox(height: 14),
            _Warning(
              text: 'The instalment does not cover the interest, so these '
                  'terms never clear the debt. Check the rate and the '
                  'instalment.',
            ),
          ],

          const Divider(height: 32),

          _Fact(label: 'Borrowed', value: formatMoney(loan.principal, withPaise: false)),
          _Fact(label: 'Rate', value: '${_trim(loan.annualInterestRate)}% a year'),
          _Fact(
              label: 'Instalment',
              value: formatMoney(standing.instalment, withPaise: false)),
          // A loan with no term is not a loan of zero months. An
          // interest-only arrangement — a standing charge that runs until the
          // principal is repaid in its own time — has no instalment count to
          // report, and printing "0 months" reads as a loan that is over.
          _Fact(
              label: 'Term',
              value: loan.tenureMonths > 0
                  ? '${loan.tenureMonths} months'
                  : 'No fixed term'),
          _Fact(label: 'First instalment', value: formatDay(loan.startDate)),
          if (!standing.isSettled)
            _Fact(label: 'Left to run', value: standing.remainingTenureLabel),
          if (standing.nextDue != null)
            _Fact(label: 'Next due', value: formatDay(standing.nextDue!)),
          if (standing.lastDue != null)
            _Fact(label: 'Last instalment', value: formatDay(standing.lastDue!)),
          // Only meaningful on a loan that ends. When the instalment barely
          // covers the interest the schedule runs to its hard stop rather
          // than to a payoff, and the total it accumulates on the way is an
          // artefact of that stop, not a figure the user will ever pay.
          if (standing.settles && standing.interestRemaining > 0)
            _Fact(
                label: 'Interest still to pay',
                value: formatMoney(standing.interestRemaining,
                    withPaise: false)),
          if (loan.outstandingAsOf != null)
            _Fact(
                label: 'Balance pinned to',
                value: formatDay(loan.outstandingAsOf!)),

          if (upcoming.isNotEmpty) ...[
            const Divider(height: 32),
            Text('What comes next',
                style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.3,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant)),
            const SizedBox(height: 8),
            for (final i in upcoming)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(formatDay(i.due),
                          style: const TextStyle(fontSize: 13)),
                    ),
                    // The split is the point: early on, most of an instalment
                    // is rent on the money rather than paying it back.
                    Text(
                      '${formatMoney(i.interest, withPaise: false)} interest',
                      style: TextStyle(
                          fontSize: 11, color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 12),
                    Text(formatMoney(i.payment, withPaise: false),
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
          ],

          if ((loan.notes ?? '').trim().isNotEmpty) ...[
            const Divider(height: 32),
            Text('Notes',
                style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.3,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            Text(loan.notes!.trim(),
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ],

          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              onEdit();
            },
            icon: const Icon(Icons.edit_outlined, size: 18),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48)),
            label: const Text('Edit this loan'),
          ),
        ],
      ),
    );
  }

  static String _trim(double value) =>
      value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value';
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
          Text(value,
              style:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: TextStyle(fontSize: 12, color: scheme.error)),
        ),
      ],
    );
  }
}
