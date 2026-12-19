import 'package:card_ledger/card_ledger.dart' show relWhen;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/providers/card_ledger_provider.dart';

/// The dashboard's door into Card Ledger: what the card statements ask for,
/// and by when.
///
/// Shown before there is anything in it too. The dashboard is the only place a
/// person reliably looks, so a section that waited for data would never be
/// found by someone who has none yet.
class CardDuesSection extends ConsumerWidget {
  const CardDuesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cards = ref.watch(cardLedgerProvider);
    if (!cards.loaded) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final view = cards.view;
    final due = view.paymentPicture();
    final next = due.nextGroup.isEmpty ? null : due.nextGroup.first;

    final String headline;
    final String summary;
    var detail = '';
    var late = false;
    if (!due.anyStatements) {
      headline = 'Follow your card bills';
      summary = 'Statements, due dates and cashback for each card';
    } else if (due.payable.isEmpty && due.unreadable > 0) {
      // Not "all paid": what these ask for is simply not known.
      headline = 'Check your card statements';
      summary = '${due.unreadable} could not be read';
    } else if (due.payable.isEmpty) {
      headline = 'All paid';
      summary = 'Nothing due on your card statements';
    } else {
      headline = formatMoney(due.known, withPaise: false);
      final count = due.payable.length;
      summary = 'Due on $count card statement${count == 1 ? '' : 's'}'
          '${due.unreadable > 0 ? ', ${due.unreadable} more could not be read' : ''}';
      if (due.overdue.isNotEmpty) {
        detail = '${formatMoney(due.overdueTotal, withPaise: false)} overdue';
        late = true;
      } else if (next != null) {
        detail = '${formatMoney(due.nextTotal, withPaise: false)} '
            '${_when(view.daysUntil(next.dueDate!))}';
      }
    }

    return Padding(
      padding: const EdgeInsets.only(left: 24, right: 24, top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text('Card bills',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
          ),
          InkWell(
            onTap: () => context.push('/cards'),
            borderRadius: BorderRadius.circular(20),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          headline,
                          style: TextStyle(
                              fontSize: due.payable.isEmpty ? 18 : 26,
                              fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(summary,
                            style: TextStyle(
                                fontSize: 13, color: scheme.onSurfaceVariant)),
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(detail,
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: late ? scheme.error : scheme.primary)),
                        ],
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "due today", "due tomorrow", "due in 5 days".
String _when(int days) =>
    days == 0 ? 'due today' : 'due ${relWhen(days).toLowerCase()}';
