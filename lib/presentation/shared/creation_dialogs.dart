import 'package:flutter/material.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/billing_cycle.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/shared_limits.dart';

Future<void> showAddAccountDialog(BuildContext context, WidgetRef ref) async {
  final nameCtrl = TextEditingController();
  final balCtrl = TextEditingController();
  final limitCtrl = TextEditingController();
  final billDayCtrl = TextEditingController();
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
            if (type == 'Credit')
              TextField(
                controller: billDayCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Bill generates on day',
                  helperText: 'The day of the month the statement is cut',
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
                // The day the statement is cut, when it is known. Only a card
                // has one.
                statementDay: type == 'Credit'
                    ? validStatementDay(int.tryParse(billDayCtrl.text.trim()))
                    : null,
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
  final billDayCtrl =
      TextEditingController(text: account.statementDay?.toString() ?? '');
  String type = account.type;

  // Cards this one could be sharing a sanctioned limit with.
  final cards = [
    for (final a in ref.read(accountsStreamProvider).value ??
        const <AccountModel>[])
      if (isCreditAccount(a) && a.id != account.id) a
  ]..sort((a, b) => a.name.compareTo(b.name));
  final alreadyWith = otherCardsOnTheLimit(
      account, ref.read(accountsStreamProvider).value ?? const []);
  String? sharesWithId = alreadyWith.isEmpty ? null : alreadyWith.first.id;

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
              // The statement day, not the due date. Two cards on one limit
              // can still be billed on different days, so this is asked per
              // card and never copied across a pool.
              if (type == 'Credit')
                TextField(
                  controller: billDayCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Bill generates on day',
                    helperText: 'The day of the month the statement is cut',
                  ),
                ),
              // Some cards are issued against another card's limit rather
              // than one of their own. Saying so here stops the app counting
              // the same sanctioned limit — and the same debt — twice.
              if (type == 'Credit' && cards.isNotEmpty)
                DropdownButtonFormField<String?>(
                  initialValue: sharesWithId,
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('It has its own limit'),
                    ),
                    for (final c in cards)
                      DropdownMenuItem<String?>(
                        value: c.id,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setLocal(() => sharesWithId = v),
                  decoration: const InputDecoration(
                    labelText: 'Shares its limit with',
                    helperText: 'Spending on either card leaves less on both',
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

  final accountRepo = ref.read(accountRepositoryProvider);
  final allAccounts =
      ref.read(accountsStreamProvider).value ?? const <AccountModel>[];
  final partner = sharesWithId == null
      ? null
      : cards.where((c) => c.id == sharesWithId).firstOrNull;

  // Joining a pool means taking its label. The partner may already be in one
  // — then its label is the pool's — and otherwise a new one is minted from
  // both ids so it survives either card being renamed.
  String? group;
  if (partner != null) {
    group = limitPoolOf(partner) ??
        'pool_${([account.id, partner.id]..sort()).join('_')}';
  }

  var limit =
      type == 'Credit' ? (double.tryParse(limitCtrl.text.trim()) ?? 0) : 0.0;
  // A card joining a pool is sanctioned the pool's limit, so there is no need
  // to make the user type the same figure twice.
  if (partner != null && limit <= 0) limit = partner.creditLimit;

  // Anything that is not a day of the month is taken as "not recorded", and
  // an account that stops being a card stops having a billing day.
  final billDay = type == 'Credit'
      ? validStatementDay(int.tryParse(billDayCtrl.text.trim()))
      : null;

  final updated = account
      .copyWith(
        name: name,
        type: type,
        openingBalance: opening,
        creditLimit: limit,
      )
      .copyWithLimitGroup(group)
      .copyWithStatementDay(billDay);
  await accountRepo.updateAccount(updated);

  if (partner != null && limitPoolOf(partner) != group) {
    // The other card has to carry the label too, or the pool has one member.
    await accountRepo.updateAccount(partner.copyWithLimitGroup(group));
  }

  // Leaving a pool that then holds a single card leaves no pool at all.
  final leftBehind = limitPoolOf(account);
  if (leftBehind != null && leftBehind != group) {
    final remaining = [
      for (final a in allAccounts)
        if (a.id != account.id && limitPoolOf(a) == leftBehind) a
    ];
    if (remaining.length == 1) {
      await accountRepo.updateAccount(remaining.single.copyWithLimitGroup(null));
    }
  }

  final repinned =
      repinAdjustments(account: updated, all: transactions, targets: targets);
  final txRepo = ref.read(transactionRepositoryProvider);
  for (final tx in repinned) {
    await txRepo.updateTransaction(tx);
  }
}
