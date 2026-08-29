import 'package:flutter/material.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/data/services/notification_service.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';
import 'package:cashi_flow/presentation/accounts/statement_rows.dart' show kLedgerPageSize;
import 'package:cashi_flow/presentation/shared/last_scanned_label.dart';

class InboxScreen extends ConsumerStatefulWidget {
  const InboxScreen({super.key});

  @override
  ConsumerState<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends ConsumerState<InboxScreen> {
  /// The inbox can hold a large backlog after a long offline stretch, so only
  /// a page of it is built at a time.
  int _shown = kLedgerPageSize;

  @override
  Widget build(BuildContext context) {
    final transactionsAsync = ref.watch(transactionsStreamProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Things to check')),
      body: Column(
        children: [
          // Last-scanned indicator + manual "Scan now" trigger.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                const Expanded(child: LastScannedLabel(showSyncAction: false)),
                TextButton.icon(
                  onPressed: () =>
                      ref.read(notificationServiceProvider).syncOfflineQueue(),
                  icon: const Icon(Icons.sync_rounded, size: 18),
                  label: const Text('Scan now'),
                ),
              ],
            ),
          ),
          Expanded(
            child: transactionsAsync.when(
        data: (txs) {
          final pending = txs.where((t) => t.status == 'needs_review').toList();
          final hasMore = pending.length > _shown;
          final visible = hasMore ? pending.sublist(0, _shown) : pending;
          
          if (pending.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.check_circle_outline, size: 80, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 16),
                  const Text('All done!', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  const Text('Every payment we found has been checked.'),
                  const SizedBox(height: 24),
                  FilledButton(onPressed: () => context.pop(), child: const Text('Back to home')),
                ],
              ),
            );
          }

          return ListView.builder(
            itemCount: visible.length + (hasMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == visible.length) {
                final remaining = pending.length - visible.length;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                  child: OutlinedButton.icon(
                    onPressed: () => setState(() => _shown += kLedgerPageSize),
                    icon: const Icon(Icons.history_rounded, size: 18),
                    label: Text('Show more ($remaining left)'),
                  ),
                );
              }
              final tx = visible[index];
              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                shape: RoundedRectangleBorder(
                  side: BorderSide(
                    color: tx.type == 'Transfer'
                      ? Theme.of(context).colorScheme.secondary.withValues(alpha: 0.5)
                      : (tx.type == 'Expense' 
                          ? Theme.of(context).colorScheme.error.withValues(alpha: 0.5) 
                          : Theme.of(context).colorScheme.primary.withValues(alpha: 0.5)),
                    width: 1
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ListTile(
                  leading: Icon(
                    tx.type == 'Transfer' ? Icons.swap_horiz : (tx.type == 'Expense' ? Icons.call_made_rounded : Icons.call_received_rounded),
                    color: tx.type == 'Transfer'
                      ? Theme.of(context).colorScheme.secondary
                      : (tx.type == 'Expense' ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary),
                  ),
                  title: Text(tx.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${tx.type == 'Income' ? 'Money in' : tx.type == 'Expense' ? 'Money out' : 'Moved between your accounts'}'
                      ' • Found in a notification\n${formatMoney(tx.amount)}'),
                  trailing: const Icon(Icons.edit),
                  isThreeLine: true,
                  onTap: () => showDialog(
                    context: context, 
                    builder: (ctx) => TransactionEditorDialog(tx: tx)
                  ),
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, s) => Center(child: Text('Error: $e')),
            ),
          ),
        ],
      ),
    );
  }
}
