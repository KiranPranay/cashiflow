import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';

/// A statement view for one account: every transaction that touched it, oldest
/// first, each showing the balance it left behind — plus a closing balance at
/// the end of every day and every month that can be overridden to match a real
/// bank statement.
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
          return const _Failed(message: 'This account no longer exists.');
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

// ─────────────────────────── statement rows ───────────────────────────

sealed class _Row {}

class _OpeningRow extends _Row {
  final double balance;
  final DateTime? asOf;
  _OpeningRow(this.balance, this.asOf);
}

class _DayHeaderRow extends _Row {
  final DateTime day;
  _DayHeaderRow(this.day);
}

class _EntryRow extends _Row {
  final LedgerEntry entry;
  _EntryRow(this.entry);
}

/// A closing balance the user can override. [isMonth] renders it as the
/// heavier month-end line.
class _ClosingRow extends _Row {
  final DateTime cutoff;
  final double balance;
  final bool isMonth;
  _ClosingRow(this.cutoff, this.balance, this.isMonth);
}

class _Statement extends ConsumerWidget {
  final AccountModel account;
  final List<TransactionModel> transactions;

  const _Statement({required this.account, required this.transactions});

  /// Interleaves day headers and day/month closing balances into the ledger.
  List<_Row> _rows(List<LedgerEntry> ledger) {
    final rows = <_Row>[_OpeningRow(account.openingBalance, account.openingBalanceDate)];

    for (var i = 0; i < ledger.length; i++) {
      final entry = ledger[i];
      final day = entry.tx.timestamp;

      if (i == 0 || !isSameDay(ledger[i - 1].tx.timestamp, day)) {
        rows.add(_DayHeaderRow(day));
      }
      rows.add(_EntryRow(entry));

      final isLast = i == ledger.length - 1;
      final next = isLast ? null : ledger[i + 1].tx.timestamp;

      // Close the day once its last transaction has been listed.
      if (isLast || !isSameDay(next!, day)) {
        rows.add(_ClosingRow(endOfDay(day), entry.balanceAfter, false));
      }
      // Close the month once its last transaction has been listed.
      if (isLast || !isSameMonth(next!, day)) {
        rows.add(_ClosingRow(endOfMonth(day), entry.balanceAfter, true));
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ledger = buildLedger(account, transactions);
    final rows = _rows(ledger);
    final current = currentBalanceOf(account, transactions);
    final isCredit = account.type == 'Credit';

    return Scaffold(
      appBar: AppBar(
        title: Text(account.name.trim()),
        actions: [
          IconButton(
            tooltip: 'Set opening balance',
            icon: const Icon(Icons.flag_outlined),
            onPressed: () => _editOpeningBalance(context, ref),
          ),
        ],
      ),
      body: Column(
        children: [
          _BalanceHeader(
            account: account,
            current: current,
            isCredit: isCredit,
            entryCount: ledger.length,
            onEditOpening: () => _editOpeningBalance(context, ref),
          ),
          Expanded(
            child: ledger.isEmpty
                ? _Empty(account: account)
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 32),
                    itemCount: rows.length,
                    itemBuilder: (context, i) => switch (rows[i]) {
                      _OpeningRow(:final balance, :final asOf) => _OpeningTile(
                          balance: balance,
                          asOf: asOf,
                          onEdit: () => _editOpeningBalance(context, ref),
                        ),
                      _DayHeaderRow(:final day) => _DayHeader(day: day),
                      _EntryRow(:final entry) => _EntryTile(
                          entry: entry,
                          accountId: account.id,
                          onTap: () => _openEntry(context, ref, entry),
                        ),
                      _ClosingRow(:final cutoff, :final balance, :final isMonth) => _ClosingTile(
                          cutoff: cutoff,
                          balance: balance,
                          isMonth: isMonth,
                          onOverride: () => _override(context, ref, cutoff,
                              balance, isMonth, bankStatedBalanceAt(ledger, cutoff)),
                        ),
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _openEntry(BuildContext context, WidgetRef ref, LedgerEntry entry) {
    if (entry.tx.type == kAdjustmentType) {
      _confirmRemoveOverride(context, ref, entry.tx);
      return;
    }
    showDialog(context: context, builder: (_) => TransactionEditorDialog(tx: entry.tx));
  }

  Future<void> _confirmRemoveOverride(
      BuildContext context, WidgetRef ref, TransactionModel tx) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this override?'),
        content: Text(
          'The ${formatMoney(tx.amount, signed: true)} correction recorded on '
          '${formatDay(tx.timestamp)} will be deleted and every balance after it '
          'will go back to what the ledger says.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(transactionRepositoryProvider).deleteTransaction(tx.id);
    }
  }

  /// Asks what the statement actually said, then records the difference as a
  /// balance adjustment stamped at [cutoff].
  Future<void> _override(BuildContext context, WidgetRef ref, DateTime cutoff,
      double ledgerBalance, bool isMonth, double? bankSaid) async {
    final label = isMonth ? formatMonth(cutoff) : formatDay(cutoff);
    // Prefer the bank's own stated balance as the starting figure — it is
    // usually exactly what the user is about to type in from their statement.
    final controller = TextEditingController(
        text: (bankSaid ?? ledgerBalance).toStringAsFixed(2));

    final entered = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isMonth ? 'Closing balance — $label' : 'Closing balance — $label'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This ledger says ${formatMoney(ledgerBalance)}.',
                style: Theme.of(context).textTheme.bodyMedium),
            if (bankSaid != null) ...[
              const SizedBox(height: 4),
              Text(
                'Your bank stated ${formatMoney(bankSaid)} in its own message.',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.tertiary),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'If your bank statement says something else, enter it here. The '
              'difference is recorded as a balance adjustment so the two match '
              'from this point on. Later transactions keep their own amounts.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(
                prefixText: '₹',
                labelText: 'Balance on your statement',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(controller.text.trim().replaceAll(',', ''));
              Navigator.pop(ctx, v);
            },
            child: const Text('Match statement'),
          ),
        ],
      ),
    );

    if (entered == null) return;
    final delta = entered - ledgerBalance;
    if (delta.abs() < 0.005) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Already matches — nothing to correct.')),
        );
      }
      return;
    }

    await ref.read(transactionRepositoryProvider).addTransaction(
          buildAdjustment(
            accountId: account.id,
            asAt: cutoff,
            ledgerBalance: ledgerBalance,
            statementBalance: entered,
            note: 'Matched to ${isMonth ? 'month-end' : 'day-end'} statement for $label.',
          ),
        );

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Recorded a ${formatMoney(delta, signed: true)} balance adjustment.'),
        ),
      );
    }
  }

  Future<void> _editOpeningBalance(BuildContext context, WidgetRef ref) async {
    final controller =
        TextEditingController(text: account.openingBalance.toStringAsFixed(2));
    final entered = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Opening balance'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The balance this account held before the first transaction '
              'below. Every figure on this screen is built up from it, so '
              'changing it re-flows the whole statement. Any balance '
              'adjustments you have made stay pinned to the figures you '
              'matched them to.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(prefixText: '₹', labelText: 'Opening balance'),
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
    if ((entered - account.openingBalance).abs() < 0.005) return;

    // An override promised "my statement read X on this date". Moving the
    // opening balance shifts everything after it, so re-solve each override's
    // amount to keep that promise intact.
    final targets = adjustmentTargets(account, transactions);
    final updated = account.copyWith(openingBalance: entered);
    final repinned = repinAdjustments(
      account: updated,
      all: transactions,
      targets: targets,
    );

    await ref.read(accountRepositoryProvider).updateAccount(updated);
    final txRepo = ref.read(transactionRepositoryProvider);
    for (final tx in repinned) {
      await txRepo.updateTransaction(tx);
    }

    if (context.mounted && repinned.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Opening balance updated. '
              '${repinned.length} balance adjustment'
              '${repinned.length == 1 ? '' : 's'} re-solved to keep matching '
              'your statement.'),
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
  final VoidCallback onEditOpening;

  const _BalanceHeader({
    required this.account,
    required this.current,
    required this.isCredit,
    required this.entryCount,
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
              Text(isCredit ? 'Outstanding' : 'Balance now',
                  style: TextStyle(
                      color: scheme.onSurface.withValues(alpha: 0.7),
                      fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            formatMoney(current),
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: current < 0 ? scheme.error : null,
            ),
          ),
          const SizedBox(height: 6),
          InkWell(
            onTap: onEditOpening,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Opened at ${formatMoney(account.openingBalance)} · '
                  '$entryCount ${entryCount == 1 ? 'entry' : 'entries'}',
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.6)),
                ),
                const SizedBox(width: 4),
                Icon(Icons.edit_outlined,
                    size: 12, color: scheme.primary.withValues(alpha: 0.8)),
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
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              asOf == null ? 'Opening balance' : 'Opening balance · ${formatDay(asOf!)}',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface.withValues(alpha: 0.6)),
            ),
            Row(
              children: [
                Text(formatMoney(balance),
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface.withValues(alpha: 0.7))),
                const SizedBox(width: 4),
                Icon(Icons.edit_outlined,
                    size: 13, color: scheme.onSurface.withValues(alpha: 0.4)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  final DateTime day;
  const _DayHeader({required this.day});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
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
}

class _EntryTile extends StatelessWidget {
  final LedgerEntry entry;
  final String accountId;
  final VoidCallback onTap;

  const _EntryTile({required this.entry, required this.accountId, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tx = entry.tx;
    final incoming = entry.delta >= 0;
    final isAdjustment = tx.type == kAdjustmentType;
    final unreviewed = tx.status == 'needs_review';

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(
          children: [
            Icon(
              isAdjustment
                  ? Icons.tune_rounded
                  : (tx.isSelfTransfer || tx.type == 'Transfer'
                      ? Icons.swap_horiz_rounded
                      : (incoming ? Icons.call_received_rounded : Icons.call_made_rounded)),
              size: 18,
              color: isAdjustment
                  ? scheme.tertiary
                  : (incoming ? scheme.primary : scheme.error),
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
                              fontSize: 11,
                              color: scheme.onSurface.withValues(alpha: 0.5))),
                      if (tx.isSelfTransfer) ...[
                        const SizedBox(width: 6),
                        _Chip(label: 'Self transfer', color: scheme.secondary),
                      ],
                      if (unreviewed) ...[
                        const SizedBox(width: 6),
                        _Chip(label: 'To review', color: scheme.error),
                      ],
                    ],
                  ),
                  // The bank stated its own balance in this message and it does
                  // not match — something is missing from the ledger.
                  if (entry.disagreesWithBank)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        'Bank said ${formatMoney(entry.statedBalance!)} · '
                        'off by ${formatMoney(entry.drift!, signed: true)}',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: scheme.tertiary),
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
                  formatMoney(entry.delta, signed: true),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: incoming ? scheme.primary : scheme.error,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  formatMoney(entry.balanceAfter),
                  style: TextStyle(
                      fontSize: 11, color: scheme.onSurface.withValues(alpha: 0.55)),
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
  final VoidCallback onOverride;

  const _ClosingTile({
    required this.cutoff,
    required this.balance,
    required this.isMonth,
    required this.onOverride,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = isMonth
        ? 'Month-end closing · ${formatMonth(cutoff)}'
        : 'Closing balance';

    return InkWell(
      onTap: onOverride,
      child: Container(
        margin: EdgeInsets.fromLTRB(20, isMonth ? 8 : 4, 20, isMonth ? 4 : 0),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isMonth
              ? scheme.primary.withValues(alpha: 0.10)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(12),
          border: isMonth
              ? Border.all(color: scheme.primary.withValues(alpha: 0.35))
              : null,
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
            Icon(Icons.edit_outlined,
                size: 13, color: scheme.onSurface.withValues(alpha: 0.4)),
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
              const Text('Nothing recorded yet',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                'Transactions matched to ${account.name.trim()} will appear here '
                'with a running balance you can check against your statement.',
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
