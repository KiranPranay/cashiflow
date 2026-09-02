import 'package:flutter/material.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';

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
              value: type,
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
                labelText: type == 'Credit' ? 'How much you owe now' : 'Current balance',
              ),
            ),
            if (type == 'Credit')
              TextField(
                controller: limitCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  prefixText: '₹',
                  labelText: 'Total limit',
                  helperText: 'Used to show how much of the card is still free',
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
              value: type,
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
