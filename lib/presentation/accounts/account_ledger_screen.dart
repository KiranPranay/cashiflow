import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/presentation/accounts/statement_rows.dart';
import 'package:cashi_flow/presentation/shared/confirm_delete.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';

/// A bank-statement view of one account: newest first, each row showing the
/// balance left after it, with the end-of-day and end-of-month balance called
/// out and editable so it can be matched against a real statement.
class AccountLedgerScreen extends ConsumerWidget {
  final String accountId;

  const AccountLedgerScreen({super.key, required this.accountId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountsAsync = ref.watch(accountsStreamProvider);
    final txsAsync = ref.watch(transactionsStreamProvider);

    return accountsAsync.when(
      loading: () => const _Busy(),
      error: (e, _) => _Failed(message: '$e'),
      data: (accounts) {
        final account =
            accounts.where((a) => a.id == accountId).cast<AccountModel?>().firstOrNull;
        if (account == null) {
          return const _Failed(message: 'This account is no longer here.');
        }
        return txsAsync.when(
          loading: () => const _Busy(),
          error: (e, _) => _Failed(message: '$e'),
          data: (txs) => _Statement(account: account, transactions: txs),
        );
      },
    );
  }
}

class _Busy extends StatelessWidget {
  const _Busy();
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class _Failed extends StatelessWidget {
  final String message;
  const _Failed({required this.message});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(message))),
      );
}

class _Statement extends ConsumerStatefulWidget {
  final AccountModel account;
  final List<TransactionModel> transactions;

  const _Statement({required this.account, required this.transactions});

  @override
  ConsumerState<_Statement> createState() => _StatementState();
}

class _StatementState extends ConsumerState<_Statement> {
  int _shown = kLedgerPageSize;

  AccountModel get account => widget.account;
  List<TransactionModel> get transactions => widget.transactions;

  @override
  Widget build(BuildContext context) {
    final ledger = buildLedger(account, transactions);
    final isCredit = isCreditAccount(account);
    final rows = buildStatementRows(
      ledger: ledger,
      openingBalance: account.openingBalance,
      openingBalanceDate: account.openingBalanceDate,
      pageSize: _shown,
    );
    final current = currentBalanceOf(account, transactions);

    return Scaffold(
      appBar: AppBar(title: Text(account.name.trim())),
      body: Column(
        children: [
          _BalanceHeader(
            account: account,
            current: current,
            isCredit: isCredit,
            entryCount: ledger.length,
            available: availableCreditOn(account, transactions),
            utilisation: creditUtilisationOf(account, transactions),
            onEditOpening: _editOpeningBalance,
          ),
          Expanded(
            child: ledger.isEmpty
                ? _Empty(account: account)
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 32),
                    itemCount: rows.length,
                    itemBuilder: (context, i) => switch (rows[i]) {
                      OpeningRow(:final balance, :final asOf) => _OpeningTile(
                          balance: balance,
                          asOf: asOf,
                          onEdit: _editOpeningBalance,
                        ),
                      LoadMoreRow(:final remaining) => _LoadMoreTile(
                          remaining: remaining,
                          onTap: () => setState(() => _shown += kLedgerPageSize),
                        ),
                      DayHeaderRow(:final day) => _DayHeader(day: day),
                      EntryRow(:final entry) => _EntryTile(
                          entry: entry,
                          onTap: () => _openEntry(entry),
                        ),
                      ClosingRow(:final cutoff, :final balance, :final isMonth) =>
                        _ClosingTile(
                          cutoff: cutoff,
                          balance: balance,
                          isMonth: isMonth,
                          onMatch: () => _matchToBank(cutoff, balance, isMonth,
                              bankStatedBalanceAt(ledger, cutoff)),
                        ),
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _openEntry(LedgerEntry entry) {
    if (entry.tx.type == kAdjustmentType) {
      _removeFix(entry.tx);
      return;
    }
    showDialog(context: context, builder: (_) => TransactionEditorDialog(tx: entry.tx));
  }

  Future<void> _removeFix(TransactionModel tx) async {
    final repo = ref.read(transactionRepositoryProvider);
    await confirmAndDelete(
      context,
      title: 'Remove this fix?',
      message: 'You matched ${formatDay(tx.timestamp)} to your bank by adding '
          '${formatMoney(tx.amount, signed: true)}. Take it away and the '
          'balance goes back to what this app worked out on its own.',
      confirmLabel: 'Remove',
      undoMessage: 'Fix removed.',
      onDelete: () => repo.deleteTransaction(tx.id),
      onUndo: () => repo.addTransaction(tx),
    );
  }

  /// Asks what the bank actually shows and records the difference.
  Future<void> _matchToBank(
      DateTime cutoff, double appBalance, bool isMonth, double? bankSaid) async {
    final label = isMonth ? formatMonth(cutoff) : formatDay(cutoff);
    // The bank's own figure is usually exactly what the user is about to type.
    final controller =
        TextEditingController(text: (bankSaid ?? appBalance).toStringAsFixed(2));

    final entered = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isMonth ? 'Balance at end of $label' : 'Balance on $label'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This app shows ${formatMoney(appBalance)}.',
                style: Theme.of(context).textTheme.bodyMedium),
            if (bankSaid != null) ...[
              const SizedBox(height: 4),
              Text(
                'Your bank\'s own message said ${formatMoney(bankSaid)}.',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.tertiary),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'If your bank shows a different amount, type it below. We add one '
              'small entry for the difference so this app matches your bank. '
              'Nothing after this date changes.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(
                prefixText: '₹',
                labelText: 'What your bank shows',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, double.tryParse(controller.text.trim().replaceAll(',', ''))),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (entered == null) return;
    final difference = entered - appBalance;
    if (difference.abs() < 0.005) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Already the same as your bank. Nothing to change.')),
        );
      }
      return;
    }

    await ref.read(transactionRepositoryProvider).addTransaction(
          buildAdjustment(
            accountId: account.id,
            asAt: cutoff,
            ledgerBalance: appBalance,
            statementBalance: entered,
            note: 'Matched to your bank for $label.',
          ),
        );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added ${formatMoney(difference, signed: true)} so this '
              'matches your bank.'),
        ),
      );
    }
  }

  Future<void> _editOpeningBalance() async {
    final isCredit = isCreditAccount(account);
    // Cards are held as a debt but read and written as an amount owed, so the
    // field shows a positive figure and the sign is put back on save.
    final controller = TextEditingController(
        text: (isCredit ? -account.openingBalance : account.openingBalance)
            .toStringAsFixed(2));
    final entered = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isCredit ? 'Starting amount owed' : 'Starting balance'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isCredit
                  ? 'How much you owed on this card before the oldest item in '
                      'this list. Everything here is added up from it, so '
                      'changing it updates the whole list. Any fixes you made '
                      'to match your statement stay exactly as they are.'
                  : 'How much was in this account before the oldest item in '
                      'this list. Everything here is added up from this number, '
                      'so changing it updates the whole list. Any fixes you '
                      'made to match your bank stay exactly as they are.',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: InputDecoration(
                  prefixText: '₹',
                  labelText: isCredit ? 'Amount owed' : 'Starting balance'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(
                ctx, double.tryParse(controller.text.trim().replaceAll(',', ''))),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (entered == null) return;
    // Back to the ledger's convention: a card holds what is owed as a negative.
    final stored = openingBalanceFromInput(account.type, entered);
    if ((stored - account.openingBalance).abs() < 0.005) return;

    // A fix means "my bank showed X on this date". Moving the starting balance
    // shifts everything after it, so each fix is worked out again to keep that
    // promise.
    final targets = adjustmentTargets(account, transactions);
    final updated = account.copyWith(openingBalance: stored);
    final repinned =
        repinAdjustments(account: updated, all: transactions, targets: targets);

    await ref.read(accountRepositoryProvider).updateAccount(updated);
    final txRepo = ref.read(transactionRepositoryProvider);
    for (final tx in repinned) {
      await txRepo.updateTransaction(tx);
    }

    if (mounted && repinned.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Starting balance saved. '
              '${repinned.length} earlier ${repinned.length == 1 ? 'fix was' : 'fixes were'} '
              'updated so ${repinned.length == 1 ? 'it' : 'they'} still match your bank.'),
        ),
      );
    }
  }
}

// ─────────────────────────── pieces ───────────────────────────

class _BalanceHeader extends StatelessWidget {
  final AccountModel account;
  final double current;
  final bool isCredit;
  final int entryCount;

  /// Limit less what is owed, or null when this is not a card or has no limit
  /// recorded. "Unknown" and "nothing left" must not look the same.
  final double? available;

  /// Share of the limit in use, 0..1, or null when there is no limit.
  final double? utilisation;

  final VoidCallback onEditOpening;

  const _BalanceHeader({
    required this.account,
    required this.current,
    required this.isCredit,
    required this.entryCount,
    required this.available,
    required this.utilisation,
    required this.onEditOpening,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(isCredit ? Icons.credit_card : Icons.account_balance_wallet,
                  color: scheme.primary, size: 22),
              const SizedBox(width: 8),
              Text(isCredit ? 'You owe' : 'Money in this account',
                  style: TextStyle(
                      color: scheme.onSurface.withValues(alpha: 0.7),
                      fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            // A card is held as a debt and shown as an amount owed, so the sign
            // is flipped here rather than anywhere the ledger can see it.
            formatMoney(isCredit ? -current : current),
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: (isCredit ? -current : current) < 0 ? scheme.error : null,
            ),
          ),
          if (isCredit && available != null) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (utilisation ?? 0).clamp(0.0, 1.0),
                minHeight: 6,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.12),
                // Nearly maxed out is worth noticing without being alarming.
                color: (utilisation ?? 0) > 0.8 ? scheme.error : scheme.primary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${formatMoney(available!)} left of '
              '${formatMoney(account.creditLimit)}',
              style: TextStyle(
                  fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.7)),
            ),
          ],
          const SizedBox(height: 6),
          InkWell(
            onTap: onEditOpening,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Started at '
                  '${formatMoney(isCredit ? -account.openingBalance : account.openingBalance)}'
                  ' · '
                  '$entryCount ${entryCount == 1 ? 'item' : 'items'}',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.6)),
                ),
                const SizedBox(width: 4),
                Icon(Icons.edit_outlined, size: 12, color: scheme.primary.withValues(alpha: 0.8)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OpeningTile extends StatelessWidget {
  final double balance;
  final DateTime? asOf;
  final VoidCallback onEdit;
  const _OpeningTile({required this.balance, required this.asOf, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                asOf == null
                    ? 'Starting balance, before everything above'
                    : 'Starting balance on ${formatDay(asOf!)}',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface.withValues(alpha: 0.6)),
              ),
            ),
            Text(formatMoney(balance),
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface.withValues(alpha: 0.7))),
            const SizedBox(width: 4),
            Icon(Icons.edit_outlined, size: 13, color: scheme.onSurface.withValues(alpha: 0.4)),
          ],
        ),
      ),
    );
  }
}

class _LoadMoreTile extends StatelessWidget {
  final int remaining;
  final VoidCallback onTap;
  const _LoadMoreTile({required this.remaining, required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: OutlinedButton.icon(
          onPressed: onTap,
          icon: const Icon(Icons.history_rounded, size: 18),
          label: Text('Show older items ($remaining more)'),
        ),
      );
}

class _DayHeader extends StatelessWidget {
  final DateTime day;
  const _DayHeader({required this.day});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
        child: Text(
          formatDay(day),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.0,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
}

class _EntryTile extends StatelessWidget {
  final LedgerEntry entry;
  final VoidCallback onTap;

  const _EntryTile({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tx = entry.tx;
    final counted = entry.countsTowardBalance;
    final shownDelta = counted ? entry.delta : entry.provisionalAmount;
    final incoming = shownDelta >= 0;
    final isFix = tx.type == kAdjustmentType;
    final unreviewed = tx.status == 'needs_review';

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(
          children: [
            Icon(
              isFix
                  ? Icons.tune_rounded
                  : (tx.isSelfTransfer || tx.type == 'Transfer'
                      ? Icons.swap_horiz_rounded
                      : (incoming ? Icons.call_received_rounded : Icons.call_made_rounded)),
              size: 18,
              color: isFix ? scheme.tertiary : (incoming ? scheme.primary : scheme.error),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tx.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Text(formatTime(tx.timestamp),
                          style: TextStyle(
                              fontSize: 11, color: scheme.onSurface.withValues(alpha: 0.5))),
                      if (tx.isSelfTransfer || tx.type == 'Transfer') ...[
                        const SizedBox(width: 6),
                        _Chip(label: 'Your own money', color: scheme.secondary),
                      ],
                      if (unreviewed) ...[
                        const SizedBox(width: 6),
                        _Chip(label: 'Check this', color: scheme.error),
                      ],
                      if (tx.categoryGuessed) ...[
                        const SizedBox(width: 6),
                        _Chip(label: 'Category guessed', color: scheme.tertiary),
                      ],
                    ],
                  ),
                  // The bank told us its balance in this message and it does not
                  // match, so something is missing from the list.
                  if (entry.disagreesWithBank)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        'Your bank said ${formatMoney(entry.statedBalance!)} here — '
                        'we are off by ${formatMoney(entry.drift!, signed: true)}',
                        style: TextStyle(
                            fontSize: 10, fontWeight: FontWeight.w600, color: scheme.tertiary),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  formatMoney(shownDelta, signed: true),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: counted
                        ? (incoming ? scheme.primary : scheme.error)
                        : scheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  counted ? formatMoney(entry.balanceAfter) : 'not counted yet',
                  style: TextStyle(
                      fontSize: 11,
                      fontStyle: counted ? FontStyle.normal : FontStyle.italic,
                      color: scheme.onSurface.withValues(alpha: 0.55)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final Color color;
  const _Chip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(label,
            style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: color)),
      );
}

class _ClosingTile extends StatelessWidget {
  final DateTime cutoff;
  final double balance;
  final bool isMonth;
  final VoidCallback onMatch;

  const _ClosingTile({
    required this.cutoff,
    required this.balance,
    required this.isMonth,
    required this.onMatch,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = isMonth
        ? 'Balance at end of ${formatMonth(cutoff)}'
        : 'Balance at end of this day';

    return InkWell(
      onTap: onMatch,
      child: Container(
        margin: EdgeInsets.fromLTRB(20, isMonth ? 16 : 2, 20, isMonth ? 2 : 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isMonth
              ? scheme.primary.withValues(alpha: 0.10)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(12),
          border:
              isMonth ? Border.all(color: scheme.primary.withValues(alpha: 0.35)) : null,
        ),
        child: Row(
          children: [
            Icon(isMonth ? Icons.event_available_rounded : Icons.done_all_rounded,
                size: 15,
                color: isMonth ? scheme.primary : scheme.onSurface.withValues(alpha: 0.55)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: isMonth ? 12 : 11,
                  fontWeight: isMonth ? FontWeight.w800 : FontWeight.w600,
                  color: isMonth ? scheme.primary : scheme.onSurface.withValues(alpha: 0.65),
                ),
              ),
            ),
            Text(
              formatMoney(balance),
              style: TextStyle(
                fontSize: isMonth ? 14 : 12,
                fontWeight: FontWeight.w800,
                color: balance < 0 ? scheme.error : null,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.edit_outlined, size: 13, color: scheme.onSurface.withValues(alpha: 0.4)),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final AccountModel account;
  const _Empty({required this.account});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.receipt_long_outlined,
                  size: 56,
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.3)),
              const SizedBox(height: 16),
              const Text('Nothing here yet',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                'Payments for ${account.name.trim()} will show up here, newest '
                'first, with a running balance you can check against your bank.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
              ),
            ],
          ),
        ),
      );
}
