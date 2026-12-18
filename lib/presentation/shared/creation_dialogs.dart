import 'package:flutter/material.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/billing_cycle.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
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

/// Lets the user correct a category, and say how its money should be counted.
///
/// The two switches here are the whole of the pass-through feature as far as
/// the user is concerned. They are worded as plain statements about the money
/// rather than as jargon, because the decision is about what the figures ought
/// to mean, and nobody should have to learn a term to make it.
Future<void> showEditCategoryDialog(
  BuildContext context,
  WidgetRef ref,
  CategoryModel category,
) async {
  final nameCtrl = TextEditingController(text: category.name.trim());
  final groupCtrl =
      TextEditingController(text: category.handlingGroup?.trim() ?? '');
  final rateCtrl = TextEditingController();
  String type = category.type;
  var passesThrough = category.isPassThrough;
  var holdsCharges = category.isServiceCharge;

  // The category's own rate if it has one, otherwise the app-wide figure as a
  // starting point — most people have one arrangement and the same rate twice
  // is a pointless thing to type.
  final agreed = validServiceChargeRate(category.expectedRate) ??
      validServiceChargeRate(
          ref.read(userSettingsStreamProvider).value?.serviceChargeRate);
  if (agreed != null) {
    rateCtrl.text = agreed % 1 == 0
        ? agreed.toStringAsFixed(0)
        : agreed.toStringAsFixed(2);
  }

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setLocal) => AlertDialog(
        title: const Text('Edit category'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<String>(
                initialValue: type,
                items: ['Expense', 'Income', 'Transfer']
                    .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                    .toList(),
                onChanged: (v) => setLocal(() => type = v!),
                decoration: const InputDecoration(labelText: 'Type'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: nameCtrl,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 12),
              const Text('How this money is counted',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: passesThrough,
                onChanged: (v) => setLocal(() {
                  passesThrough = v;
                  if (v) holdsCharges = false;
                }),
                title: const Text('This money only passes through',
                    style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  'Funds you handle for someone else, or route through one '
                  'account to reach another. Your balances still show every '
                  'movement; it is left out of what you spent and earned, '
                  'because it was never yours to spend.',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: holdsCharges,
                onChanged: (v) => setLocal(() {
                  holdsCharges = v;
                  if (v) passesThrough = false;
                }),
                title: const Text('These are charges for handling it',
                    style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  'A fee, commission or convenience charge someone bills you '
                  'for moving that money. It is counted in what you spent, '
                  'and reported on its own so you can see what the '
                  'arrangement costs.',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
              if (passesThrough || holdsCharges) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: groupCtrl,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Which arrangement',
                    helperText: 'Give each route its own name and they are '
                        'reported separately. Categories sharing a name are '
                        'reported together.',
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: rateCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Rate you expect (%)',
                    helperText: 'Checks what you were actually charged. Where '
                        'the fee is taken out before the money comes back, '
                        'this is the only way the cost can be known.',
                    helperMaxLines: 4,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    ),
  );

  if (saved != true) return;
  final name = nameCtrl.text.trim();
  if (name.isEmpty) return;

  final group = groupCtrl.text.trim();
  final rate = validServiceChargeRate(double.tryParse(rateCtrl.text.trim()));

  await ref.read(categoryRepositoryProvider).updateCategory(
        category.copyWith(name: name, type: type).withHandling(
              passesThrough: passesThrough,
              holdsCharges: holdsCharges,
              group: group.isEmpty ? null : group,
              rate: rate,
            ),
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
