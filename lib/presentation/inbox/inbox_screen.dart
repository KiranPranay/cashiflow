/// The review inbox: everything the app captured but could not file on its own.
///
/// Each row shows the notification it was read from. That is the whole point of
/// the screen — a promotional message and a real debit look identical once both
/// have been reduced to a payee and an amount, so without the original wording
/// the user is being asked to vouch for a reading they cannot see.
///
/// Beside it, what the app could not settle, named in plain words, and the two
/// answers that need no form: this is right, or this was never a payment.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/data/services/notification_service.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/review_reasons.dart';
import 'package:cashi_flow/presentation/accounts/statement_rows.dart'
    show kLedgerPageSize;
import 'package:cashi_flow/presentation/shared/confirm_delete.dart';
import 'package:cashi_flow/presentation/shared/last_scanned_label.dart';
import 'package:cashi_flow/presentation/shared/source_text_view.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';

class InboxScreen extends ConsumerStatefulWidget {
  const InboxScreen({super.key});

  @override
  ConsumerState<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends ConsumerState<InboxScreen> {
  /// The inbox can hold a large backlog after a long offline stretch, so only
  /// a page of it is built at a time.
  int _shown = kLedgerPageSize;

  /// True while the backlog is being re-read. The model is asked about one
  /// capture at a time and each answer costs a second or two, so a long inbox
  /// takes a while and has to say so.
  bool _rechecking = false;

  /// Re-reads everything waiting to be checked and drops what would not be
  /// kept today. See [NotificationService.recheckPendingReviews]: the rows are
  /// cancelled rather than deleted, and come back whole if this was wrong.
  Future<void> _recheck() async {
    setState(() => _rechecking = true);
    final service = ref.read(notificationServiceProvider);
    final repo = ref.read(transactionRepositoryProvider);
    try {
      final dropped = await service.recheckPendingReviews();
      if (!mounted) return;
      if (dropped.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nothing here reads as an advert.')),
        );
        return;
      }
      showUndoBar(
        context,
        message: dropped.length == 1
            ? 'Dropped 1 advert.'
            : 'Dropped ${dropped.length} adverts.',
        onUndo: () async {
          for (final tx in dropped) {
            await repo.updateTransaction(tx);
          }
        },
      );
    } finally {
      if (mounted) setState(() => _rechecking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final transactionsAsync = ref.watch(transactionsStreamProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Things to check'),
        actions: [
          IconButton(
            onPressed: _rechecking ? null : _recheck,
            icon: const Icon(Icons.auto_awesome_outlined),
            tooltip: 'Re-read these and drop the adverts',
          ),
        ],
        bottom: _rechecking
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: Column(
        children: [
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
                final pending =
                    txs.where((t) => t.status == 'needs_review').toList()
                      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
                if (pending.isEmpty) return const _AllDone();

                final hasMore = pending.length > _shown;
                final visible = hasMore ? pending.sublist(0, _shown) : pending;

                return ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: visible.length + (hasMore ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == visible.length) {
                      final remaining = pending.length - visible.length;
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              setState(() => _shown += kLedgerPageSize),
                          icon: const Icon(Icons.history_rounded, size: 18),
                          label: Text('Show more ($remaining left)'),
                        ),
                      );
                    }
                    return _ReviewCard(tx: visible[index]);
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

class _AllDone extends StatelessWidget {
  const _AllDone();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.check_circle_outline,
            size: 80,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 16),
          const Text(
            'All done!',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          const Text('Every payment we found has been checked.'),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () => context.pop(),
            child: const Text('Back to home'),
          ),
        ],
      ),
    );
  }
}

class _ReviewCard extends ConsumerWidget {
  const _ReviewCard({required this.tx});

  final TransactionModel tx;

  Color _tone(ColorScheme scheme) => switch (tx.type) {
    'Transfer' => scheme.secondary,
    'Income' => scheme.primary,
    _ => scheme.error,
  };

  IconData get _icon => switch (tx.type) {
    'Transfer' => Icons.swap_horiz,
    'Income' => Icons.call_received_rounded,
    _ => Icons.call_made_rounded,
  };

  String get _direction => switch (tx.type) {
    'Transfer' => 'Moved between your accounts',
    'Income' => 'Money in',
    _ => 'Money out',
  };

  /// Opens the capture to be finished off by hand.
  ///
  /// The whole card does this, not only the button: the card is the thing the
  /// user is looking at, and tapping what you are reading is what every row in
  /// this app has always done.
  void _openEditor(BuildContext context) => showDialog(
    context: context,
    builder: (ctx) => TransactionEditorDialog(tx: tx),
  );

  /// Files the capture as it stands. Only offered when nothing is missing —
  /// see [canAcceptAsIs].
  Future<void> _accept(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(transactionRepositoryProvider);
    await repo.updateTransaction(tx.copyWith(status: 'success'));
    if (!context.mounted) return;
    showUndoBar(
      context,
      message: 'Filed "${tx.title}".',
      onUndo: () => repo.updateTransaction(tx),
    );
  }

  /// Marks the capture as never having been a payment.
  ///
  /// Cancelled rather than deleted on purpose. A cancelled row counts towards
  /// nothing and shows nowhere, but it stays in the ledger, so the duplicate
  /// check still recognises the same notification if the phone re-posts it —
  /// which is the whole reason a deleted promo used to come straight back.
  Future<void> _reject(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(transactionRepositoryProvider);
    await repo.updateTransaction(
      tx.copyWith(
        status: 'cancelled',
        description: 'Marked as not a payment during review.',
      ),
    );
    if (!context.mounted) return;
    showUndoBar(
      context,
      message: 'Dropped "${tx.title}". It will not count towards anything.',
      onUndo: () => repo.updateTransaction(tx),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final tone = _tone(scheme);
    final reasons = reviewReasonsFor(tx);
    final acceptable = canAcceptAsIs(tx);
    final source = tx.rawNotificationText;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(
        side: BorderSide(color: tone.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openEditor(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(_icon, color: tone, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tx.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          '$_direction • ${formatDay(tx.timestamp)}, '
                          '${formatTime(tx.timestamp)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatMoney(tx.amount),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: tone,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // The evidence. Shown before the app's own opinion of it, because
              // this is what the decision is actually made on.
              if (source != null && source.trim().isNotEmpty)
                SourceTextView(text: source, dense: true)
              else
                Row(
                  children: [
                    Icon(
                      Icons.edit_note_rounded,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Entered by hand — there is no notification '
                        'behind this one.',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),

              ScreeningNoteView(note: tx.screeningNote, dense: true),

              if (reasons.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final reason in reasons)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          reason.blocking
                              ? Icons.error_outline_rounded
                              : Icons.info_outline_rounded,
                          size: 14,
                          color: reason.blocking
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            reason.summary,
                            style: TextStyle(
                              fontSize: 12,
                              color: reason.blocking
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],

              const SizedBox(height: 4),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => _reject(context, ref),
                    icon: const Icon(Icons.block_rounded, size: 16),
                    label: const Text('Not a payment'),
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _openEditor(context),
                    child: Text(acceptable ? 'Edit' : 'Fill in the rest'),
                  ),
                  if (acceptable) ...[
                    const SizedBox(width: 4),
                    FilledButton(
                      onPressed: () => _accept(context, ref),
                      child: const Text('Looks right'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
