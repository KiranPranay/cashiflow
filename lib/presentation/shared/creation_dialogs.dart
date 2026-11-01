import 'package:flutter/material.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';

Future<void> showAddAccountDialog(BuildContext context, WidgetRef ref) async {
  final nameCtrl = TextEditingController();
  final balCtrl = TextEditingController();
  final limitCtrl = TextEditingController();
  String type = 'Bank';
  
  await showDialog(
    context: context, 
    builder: (ctx) => StatefulBuilder(
      builder: (context, setStateBuilder) => AlertDialog(
        title: const Text('Add Account'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: type,
              items: ['Bank', 'Credit', 'Wallet', 'Cash'].map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
              onChanged: (v) => setStateBuilder(() => type = v!),
              decoration: const InputDecoration(labelText: 'Type'),
            ),
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Account Name')),
            TextField(
              controller: balCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                prefixText: '₹',
                labelText: type == 'Credit'
                    ? 'Credit left to spend'
                    : 'Current balance',
              ),
            ),
            if (type == 'Credit')
              TextField(
                controller: limitCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  prefixText: '₹',
                  labelText: 'Total limit',
                  helperText: 'What you owe is this less the credit left',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final bal = double.tryParse(balCtrl.text) ?? 0;
            if (nameCtrl.text.isNotEmpty) {
              ref.read(accountRepositoryProvider).addAccount(AccountModel(
                id: DateTime.now().millisecondsSinceEpoch.toString(),
                name: nameCtrl.text,
                type: type,
                balance: openingBalanceFromInput(type, bal),
                // What the user typed is the balance before any transaction is
                // applied; every figure shown is derived from it. For a card
                // they type what they owe and it is stored as a debt.
                openingBalance: openingBalanceFromInput(type, bal),
                openingBalanceDate: DateTime.now(),
                // The real limit, not a guess. It was previously invented as
                // twice the outstanding, which made "how much is left" fiction.
                creditLimit:
                    type == 'Credit' ? (double.tryParse(limitCtrl.text) ?? 0) : 0,
                iconName: 'account_balance',
              ));
              Navigator.pop(ctx);
            }
          }, child: const Text('Add')),
        ],
      )
    )
  );
}

Future<void> showAddCategoryDialog(BuildContext context, WidgetRef ref, {String? defaultType}) async {
  final nameCtrl = TextEditingController();
  String type = defaultType ?? 'Expense';
  
  await showDialog(
    context: context, 
    builder: (ctx) => StatefulBuilder(
      builder: (context, setStateBuilder) => AlertDialog(
        title: const Text('Add Category'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: type,
              items: ['Expense', 'Income', 'Transfer'].map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
              onChanged: (v) => setStateBuilder(() => type = v!),
              decoration: const InputDecoration(labelText: 'Type'),
            ),
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Category Name')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (nameCtrl.text.isNotEmpty) {
              ref.read(categoryRepositoryProvider).addCategory(CategoryModel(
                id: DateTime.now().millisecondsSinceEpoch.toString(),
                name: nameCtrl.text,
                type: type,
                iconName: 'label',
                colorHex: 0xFF00E676,
              ));
              Navigator.pop(ctx);
            }
          }, child: const Text('Add')),
        ],
      )
    )
  );
}

/// Lets the user correct an account: a misspelled name, the wrong type, an
/// opening balance typed in a hurry, or a card's limit.
///
/// Editing the opening balance re-solves any balance adjustments on the account
/// the same way the statement screen does — a fix means "my statement read X on
/// this date", and moving the starting figure must not quietly break that
/// promise just because the correction was made from Settings instead.
Future<void> showEditAccountDialog(
  BuildContext context,
  WidgetRef ref,
  AccountModel account,
) async {
  final nameCtrl = TextEditingController(text: account.name.trim());
  final balCtrl =
      TextEditingController(text: account.openingBalance.toStringAsFixed(2));
  final limitCtrl = TextEditingController(
      text: account.creditLimit > 0 ? account.creditLimit.toStringAsFixed(2) : '');
  String type = account.type;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setLocal) => AlertDialog(
        title: const Text('Edit account'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              DropdownButtonFormField<String>(
                initialValue: type,
                items: ['Bank', 'Credit', 'Wallet', 'Cash']
                    .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                    .toList(),
                onChanged: (v) => setLocal(() => type = v!),
                decoration: const InputDecoration(labelText: 'Type'),
              ),
              TextField(
                controller: balCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true, signed: true),
                decoration: InputDecoration(
                  prefixText: '₹',
                  labelText: type == 'Credit'
                      ? 'Credit left at the start'
                      : 'Balance at the start',
                  helperText: 'Everything on the statement is added up from this',
                ),
              ),
              if (type == 'Credit')
                TextField(
                  controller: limitCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    prefixText: '₹',
                    labelText: 'Total limit',
                    helperText: 'What you owe is this less the credit left',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (saved != true) return;

  final name = nameCtrl.text.trim();
  if (name.isEmpty) return;
  final opening =
      openingBalanceFromInput(type, double.tryParse(balCtrl.text.trim()) ?? 0);

  final transactions =
      await ref.read(transactionRepositoryProvider).getAllTransactions();
  // Captured before the account changes, so each fix keeps pinning its period
  // to the figure it was matched to.
  final targets = adjustmentTargets(account, transactions);

  final updated = account.copyWith(
    name: name,
    type: type,
    openingBalance: opening,
    creditLimit:
        type == 'Credit' ? (double.tryParse(limitCtrl.text.trim()) ?? 0) : 0,
  );
  await ref.read(accountRepositoryProvider).updateAccount(updated);

  final repinned =
      repinAdjustments(account: updated, all: transactions, targets: targets);
  final txRepo = ref.read(transactionRepositoryProvider);
  for (final tx in repinned) {
    await txRepo.updateTransaction(tx);
  }
}
