import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/card_ledger_provider.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/data/services/background_screening.dart';
import 'package:cashi_flow/data/services/daily_backup.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/notification_service.dart';
import 'package:cashi_flow/data/services/backup_service.dart';
import 'package:cashi_flow/presentation/settings/ai_export_sheet.dart';
import 'package:cashi_flow/presentation/settings/app_access_screen.dart';
import 'package:cashi_flow/presentation/settings/drive_backup_screen.dart';
import 'package:cashi_flow/presentation/shared/confirm_delete.dart';
import 'package:cashi_flow/presentation/shared/creation_dialogs.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 16, bottom: 8, top: 24),
      child: Text(
        title,
        style: TextStyle(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w800,
          fontSize: 12,
          letterSpacing: 1.5,
        ),
      ),
    );
  }

  Widget _buildSettingsGroup(List<Widget> children) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          children: children,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(userSettingsStreamProvider);
    final accountsAsync = ref.watch(accountsStreamProvider);
    final categoriesAsync = ref.watch(categoriesStreamProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        elevation: 0,
        backgroundColor: Colors.transparent,
      ),
      body: CustomScrollView(
        physics: const BouncingScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildSectionHeader('FINANCIAL STRUCTURE'),
                _buildSettingsGroup([
                  // Income
                  settingsAsync.when(
                    data: (settings) {
                      if (settings == null) return const SizedBox.shrink();
                      final totalIncome = settings.expectedIncomes.values.fold<double>(0.0, (s, amt) => s + amt);
                      return ExpansionTile(
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: const Icon(Icons.account_balance_wallet_rounded, color: Colors.green),
                        title: const Text('Income Sources', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('Expected: ₹${totalIncome.toStringAsFixed(0)} / mo'),
                        children: [
                          ...settings.expectedIncomes.entries.map((e) => ListTile(
                            contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                            title: Text(e.key),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('₹${e.value.toStringAsFixed(0)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                                IconButton(icon: const Icon(Icons.delete_outline, color: Colors.red), onPressed: () => _deleteIncome(settings, e.key)),
                              ],
                            ),
                          )),
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                            leading: const Icon(Icons.add_circle_outline, color: Colors.green),
                            title: const Text('Add Income Source', style: TextStyle(color: Colors.green)),
                            onTap: () => _showAddIncomeDialog(settings),
                          ),
                        ],
                      );
                    },
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),

                  // Accounts
                  accountsAsync.when(
                    data: (accounts) => ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      leading: const Icon(Icons.account_balance_rounded, color: Colors.blue),
                      title: const Text('Accounts & Cards', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${accounts.length} ${accounts.length == 1 ? 'account' : 'accounts'}'),
                      children: [
                        ...accounts.map((acc) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                          title: Text(acc.name.trim()),
                          subtitle: Text(acc.type == 'Credit'
                              ? '${acc.type} · tap to edit'
                              : '${acc.type} · tap to edit'),
                          // Anything typed can be mistyped: a name, a type, an
                          // opening balance, a card's limit. Tapping the row
                          // opens all of them rather than leaving delete as the
                          // only way to correct a mistake.
                          onTap: () => showEditAccountDialog(context, ref, acc),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                formatMoney(
                                  displayBalanceOf(
                                    acc,
                                    ref.watch(transactionsStreamProvider).value ??
                                        const <TransactionModel>[],
                                  ),
                                  withPaise: false,
                                ),
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              IconButton(icon: const Icon(Icons.delete_outline, color: Colors.red), onPressed: () => _deleteAccount(acc.id)),
                            ],
                          ),
                        )),
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                          leading: const Icon(Icons.add_circle_outline, color: Colors.blue),
                          title: const Text('Link New Account', style: TextStyle(color: Colors.blue)),
                          onTap: () => showAddAccountDialog(context, ref),
                        ),
                      ],
                    ),
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),

                  // Categories
                  categoriesAsync.when(
                    data: (cats) => ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      leading: const Icon(Icons.category_rounded, color: Colors.orange),
                      title: const Text('Categories', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${cats.length} ${cats.length == 1 ? 'category' : 'categories'}'),
                      children: [
                        ...cats.map((cat) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                          title: Text(cat.name.trim()),
                          // Says how the category's money is counted, so a
                          // category that is quietly being kept out of the
                          // spending figures announces it here rather than
                          // only inside its own dialog.
                          subtitle: Text(_categoryNote(cat)),
                          onTap: () => showEditCategoryDialog(context, ref, cat),
                          trailing: IconButton(icon: const Icon(Icons.delete_outline, color: Colors.red), onPressed: () => _deleteCategory(cat.id)),
                        )),
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 32),
                          leading: const Icon(Icons.add_circle_outline, color: Colors.orange),
                          title: const Text('Create Category', style: TextStyle(color: Colors.orange)),
                          onTap: () => showAddCategoryDialog(context, ref),
                        ),
                      ],
                    ),
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                  ),
                ]),

                _buildSectionHeader('SYSTEM INTEGRATIONS'),
                _buildSettingsGroup([
                  // AI Parser
                  settingsAsync.when(
                    data: (settings) {
                      final chosen = LocalAiBackend.fromId(settings?.localAiBackend);
                      return ListTile(
                        leading: const Icon(Icons.auto_awesome, color: Colors.purpleAccent),
                        title: const Text('Sorting payments',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(chosen == null
                            ? 'Built-in rules only'
                            : '${chosen.label}, on this phone'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showLocalAiDialog(settings),
                      );
                    },
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => const SizedBox.shrink(),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  
                  // Permissions
                  FutureBuilder<bool>(
                    future: NotificationService.isPermissionGranted(),
                    builder: (context, snapshot) {
                      final isGranted = snapshot.data ?? false;
                      return ListTile(
                        leading: const Icon(Icons.shield_rounded, color: Colors.blueGrey),
                        title: const Text('Reading payment notifications', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(isGranted ? 'Active' : 'Missing access'),
                        trailing: Icon(isGranted ? Icons.check_circle : Icons.warning_amber_rounded, color: isGranted ? Colors.green : Colors.red),
                        onTap: () async {
                          await NotificationService.requestPermission();
                          setState(() {});
                        },
                      );
                    },
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),

                  // Battery
                  ListTile(
                    leading: const Icon(Icons.battery_charging_full_rounded, color: Colors.blueGrey),
                    title: const Text('Unrestricted Battery', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('Needed so we can catch payments while the app is closed'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Please allow background usage in Android App Info settings.')),
                      );
                    },
                  ),
                ]),

                _buildSectionHeader('MAINTENANCE'),
                _buildSettingsGroup([
                  ListTile(
                    leading: const Icon(Icons.delete_forever_rounded, color: Colors.red),
                    title: const Text('Erase everything', style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
                    subtitle: const Text('Deletes all your data and starts over'),
                    onTap: () => _confirmWipe(context, ref),
                  ),
                ]),

                _buildSectionHeader('DATA MANAGEMENT'),
                _buildSettingsGroup([
                  FutureBuilder<BackupStatus>(
                    future: DailyBackup.status(),
                    builder: (context, snap) {
                      final status = snap.data;
                      final subtitle = status == null
                          ? 'Checking...'
                          : status.lastBackup == null
                              ? 'Runs overnight. Nothing saved yet.'
                              : '${status.isCurrent ? "Saved today" : "Last saved "
                                  "${formatDay(status.lastBackup!)}"}'
                                  ' · ${status.snapshots.length} kept';
                      return ListTile(
                        leading: const Icon(Icons.backup_outlined, color: Colors.teal),
                        title: const Text('Automatic daily backup',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(subtitle),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showBackupsDialog(status),
                      );
                    },
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  ListTile(
                    leading: const Icon(Icons.upload_file, color: Colors.blue),
                    title: const Text('Export Backup', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('Save a copy of everything to a file'),
                    onTap: () => _exportData(context, ref),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  ListTile(
                    leading: const Icon(Icons.download_rounded, color: Colors.green),
                    title: const Text('Restore from a backup', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('Bring your data back from a saved file'),
                    onTap: () => _confirmImport(context, ref),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  ListTile(
                    leading: const Icon(Icons.cloud_outlined, color: Colors.indigo),
                    title: const Text('Google Drive backup',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'A copy that is not on this phone, in your own Drive'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const DriveBackupScreen(),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  // Said here rather than buried with the assistant, because
                  // this is about what leaves the phone, not about chatting.
                  SwitchListTile(
                    secondary: const Icon(Icons.forum_outlined,
                        color: Colors.indigo),
                    title: const Text('Conversations in backups',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      settingsAsync.valueOrNull?.backupIncludesChat ?? true
                          ? 'What you asked the assistant is saved in exported '
                              'and Drive backups'
                          : 'Backups you export or send to Drive leave your '
                              'conversations out',
                      style: const TextStyle(fontSize: 12),
                    ),
                    value:
                        settingsAsync.valueOrNull?.backupIncludesChat ?? true,
                    onChanged: settingsAsync.valueOrNull == null
                        ? null
                        : (on) async {
                            final current = settingsAsync.valueOrNull!;
                            await ref
                                .read(userSettingsRepositoryProvider)
                                .saveSettings(current
                                    .copyWith(backupIncludesChat: on));
                          },
                  ),
                  Divider(height: 1, color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5)),
                  // Card Ledger keeps its own file and its own backups, so
                  // none of the copies above hold it. Said here, where someone
                  // would otherwise believe they had saved everything.
                  ListTile(
                    leading: const Icon(Icons.credit_card, color: Colors.indigo),
                    title: const Text('Card bills backup', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text('Kept separately. The copies above do not include it'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/cards?tab=settings'),
                  ),
                ]),

                // Deliberately its own section, not a third line under the
                // backups. It is the opposite kind of file: a backup holds
                // everything so the phone can be put back, and this holds as
                // little as will still answer a question. Somebody who
                // mistook one for the other would either share their API key
                // or fail to restore their data.
                _buildSectionHeader('FOR AN ASSISTANT'),
                _buildSettingsGroup([
                  ListTile(
                    leading: const Icon(Icons.forum_outlined,
                        color: Colors.deepPurple),
                    title: const Text('Ask about your money',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'Type a question. Answered on this phone, from your '
                        'own figures'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/ask'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.auto_awesome_outlined,
                        color: Colors.deepPurple),
                    title: const Text('Export for AI',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'Your figures, without the secrets. Not a backup'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => showAiExportSheet(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.phonelink_lock_outlined,
                        color: Colors.deepPurple),
                    title: const Text('App access',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                        'Which apps on this phone may read your figures'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AppAccessScreen(),
                      ),
                    ),
                  ),
                ]),

                const SizedBox(height: 48),
                Center(
                  child: Column(
                    children: [
                      Image.asset(
                        'assets/logo.png',
                        height: 60,
                        opacity: const AlwaysStoppedAnimation(0.5),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'CashiFlow v1.0.0',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.3),
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                
                const SizedBox(height: 120),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // --- Actions ---

  Future<void> _deleteIncome(UserSettingsModel settings, String key) async {
    final repo = ref.read(userSettingsRepositoryProvider);
    final amount = settings.expectedIncomes[key] ?? 0;
    await confirmAndDelete(
      context,
      title: 'Remove "$key"?',
      message: 'This income source is used to work out what you expect to '
          'earn each month. Your past transactions are not affected.',
      confirmLabel: 'Remove',
      undoMessage: 'Removed "$key".',
      onDelete: () async {
        final next = Map<String, double>.from(settings.expectedIncomes)..remove(key);
        await repo.saveSettings(settings.copyWith(expectedIncomes: next));
      },
      onUndo: () async {
        final current = await repo.getSettings() ?? settings;
        final restored = Map<String, double>.from(current.expectedIncomes)
          ..[key] = amount;
        await repo.saveSettings(current.copyWith(expectedIncomes: restored));
      },
    );
  }

  void _showAddIncomeDialog(UserSettingsModel settings) {
    final nameCtrl = TextEditingController();
    final amtCtrl = TextEditingController();
    showDialog(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Add Income Source'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Name (e.g. Freelance)')),
          TextField(controller: amtCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Amount/Month')),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () {
          final amt = double.tryParse(amtCtrl.text) ?? 0;
          if (nameCtrl.text.isNotEmpty && amt > 0) {
            final newIncomes = Map<String, double>.from(settings.expectedIncomes);
            newIncomes[nameCtrl.text] = amt;
            ref.read(userSettingsRepositoryProvider).saveSettings(settings.copyWith(expectedIncomes: newIncomes));
            Navigator.pop(ctx);
          }
        }, child: const Text('Add')),
      ],
    ));
  }

  Future<void> _deleteAccount(String id) async {
    final repo = ref.read(accountRepositoryProvider);
    final account = await repo.getAccountById(id);
    if (account == null) return;

    // Deleting an account leaves its transactions pointing at nothing, so say
    // how many are involved before anything is removed.
    final txs = await ref.read(transactionRepositoryProvider).getAllTransactions();
    final attached = txs
        .where((t) => t.accountId == id || t.destinationAccountId == id)
        .length;

    await confirmAndDelete(
      context,
      title: 'Delete ${account.name.trim()}?',
      message: attached == 0
          ? 'Nothing is recorded against this account yet.'
          : '$attached ${attached == 1 ? 'transaction is' : 'transactions are'} '
              'recorded against this account. They stay in your history but '
              'will no longer show a bank name until you move them.',
      undoMessage: 'Deleted ${account.name.trim()}.',
      onDelete: () => repo.deleteAccount(id),
      onUndo: () => repo.addAccount(account),
    );
  }

  /// The line under a category's name in the list.
  ///
  /// Kept to one short clause: the list is long, and the point is only to make
  /// a category whose money is treated differently visible at a glance.
  String _categoryNote(CategoryModel cat) {
    if (cat.isServiceCharge) return '${cat.type} · charges for handling money';
    if (cat.isPassThrough) return '${cat.type} · only passes through';
    return cat.type;
  }

  Future<void> _deleteCategory(String id) async {
    final repo = ref.read(categoryRepositoryProvider);
    final category = await repo.getCategoryById(id);
    if (category == null) return;

    final txs = await ref.read(transactionRepositoryProvider).getAllTransactions();
    final attached = txs.where((t) => t.categoryId == id).length;

    await confirmAndDelete(
      context,
      title: 'Delete "${category.name}"?',
      message: attached == 0
          ? 'Nothing is filed under this category yet.'
          : '$attached ${attached == 1 ? 'transaction is' : 'transactions are'} '
              'filed under it. They stay in your history but will no longer '
              'show a category.',
      undoMessage: 'Deleted "${category.name}".',
      onDelete: () => repo.deleteCategory(id),
      onUndo: () => repo.addCategory(category),
    );
  }

  void _exportData(BuildContext context, WidgetRef ref) async {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Preparing backup...')));
    final backupSvc = ref.read(backupServiceProvider);
    final success = await backupSvc.exportBackup();
    if (mounted) {
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup exported successfully!')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Export cancelled or failed.')));
      }
    }
  }

  void _confirmImport(BuildContext context, WidgetRef ref) async {
    final txBox = Hive.box<TransactionModel>('transactions_v2');
    final accBox = Hive.box<AccountModel>('accounts');
    final catBox = Hive.box<CategoryModel>('categories');
    final setBox = Hive.box<UserSettingsModel>('user_settings');
    final loanBox = Hive.box<LoanModel>('loans');

    final ok = await confirmDelete(
      context,
      title: 'Replace your data with a backup?',
      message: 'Everything in the app right now — ${txBox.length} transactions, '
          'your accounts, categories and settings — is replaced by what is in '
          'the backup file you pick. Loans are replaced too, if the backup '
          'has them. You will have a few seconds to undo it.',
      confirmLabel: 'Choose a file',
    );
    if (!ok) return;

    // Snapshot before the import so the undo can put the old data back.
    final txs = {for (final t in txBox.values) t.id: t};
    final accounts = {for (final a in accBox.values) a.id: a};
    final categories = {for (final c in catBox.values) c.id: c};
    final settings = setBox.get('settings');
    final loans = {for (final l in loanBox.values) l.id: l};

    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Pick your backup file...')));
    }
    final restored = await ref.read(backupServiceProvider).importBackup();
    if (!mounted) return;

    if (!restored) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nothing was changed — no file chosen, or the file could not be read.')),
      );
      return;
    }

    showUndoBar(
      context,
      message: 'Backup restored.',
      window: const Duration(seconds: 10),
      onUndo: () async {
        await txBox.clear();
        await accBox.clear();
        await catBox.clear();
        await setBox.clear();
        await loanBox.clear();
        await txBox.putAll(txs);
        await accBox.putAll(accounts);
        await catBox.putAll(categories);
        await loanBox.putAll(loans);
        if (settings != null) await setBox.put('settings', settings);
      },
    );
    context.go('/');
  }

  void _confirmWipe(BuildContext context, WidgetRef ref) async {
    final cards = ref.read(cardLedgerProvider);
    if (cards.syncing) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Card statements are being read. Try again when that finishes.')),
      );
      return;
    }
    final txBox = Hive.box<TransactionModel>('transactions_v2');
    final accBox = Hive.box<AccountModel>('accounts');
    final catBox = Hive.box<CategoryModel>('categories');
    final setBox = Hive.box<UserSettingsModel>('user_settings');
    final loanBox = Hive.box<LoanModel>('loans');

    final ok = await confirmDelete(
      context,
      title: 'Erase everything?',
      message: 'This clears all ${txBox.length} transactions, your accounts, '
          'your loans, your categories, your settings and your card bills, '
          'and starts the app over from setup. Card backup files already saved are kept. You '
          'will have a few seconds to undo it.',
      confirmLabel: 'Erase everything',
    );
    if (!ok) return;

    // Hold a copy in memory so the undo below can genuinely put it all back.
    final txs = {for (final t in txBox.values) t.id: t};
    final accounts = {for (final a in accBox.values) a.id: a};
    final categories = {for (final c in catBox.values) c.id: c};
    final settings = setBox.get('settings');
    final loans = {for (final l in loanBox.values) l.id: l};

    final restoreCards = await eraseCardLedger(cards);
    await txBox.clear();
    await accBox.clear();
    await catBox.clear();
    await setBox.clear();
    await loanBox.clear();

    if (!context.mounted) return;
    showUndoBar(
      context,
      message: 'Everything erased.',
      window: const Duration(seconds: 10),
      onUndo: () async {
        restoreCards();
        await txBox.putAll(txs);
        await accBox.putAll(accounts);
        await catBox.putAll(categories);
        await loanBox.putAll(loans);
        if (settings != null) await setBox.put('settings', settings);
      },
    );
    context.go('/onboarding');
  }

  /// Shows what has been saved automatically, and offers to save or restore.
  Future<void> _showBackupsDialog(BackupStatus? status) async {
    var current = status ?? await DailyBackup.status();
    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Automatic daily backup'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Once a day, while your phone is idle and charged, a copy of '
                  'everything is saved on this phone. The last seven days are '
                  'kept.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                if (current.snapshots.isEmpty)
                  const Text('Nothing saved yet.',
                      style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic))
                else
                  for (final snap in current.snapshots)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history, size: 18),
                      title: Text(snap.date == null
                          ? snap.day
                          : formatDay(snap.date!)),
                      trailing: TextButton(
                        onPressed: () => _restoreBackup(ctx, snap),
                        child: const Text('Restore'),
                      ),
                    ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 8),
                if (current.folderUnreachable)
                  // Said plainly, and in the dialog rather than a log. The
                  // folder is still on record, so the app cannot simply forget
                  // it; what it must not do is go on claiming copies are
                  // arriving there.
                  Text(
                    'Nothing is reaching "${current.folderName}" any more — '
                    'this phone has withdrawn permission to write there. '
                    'Copies on the phone are still being taken. Choose the '
                    'folder again to start copies going out to it.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  )
                else
                  Text(
                    current.hasDurableFolder
                        ? 'Also copied to "${current.folderName}", which stays '
                            'even if the app is uninstalled.'
                        : 'Copies on the phone are removed if you uninstall the '
                            'app. Pick a folder to keep one that survives.',
                    style: const TextStyle(fontSize: 12),
                  ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        final name = await DailyBackup.pickFolder();
                        current = await DailyBackup.status();
                        setLocal(() {});
                        if (name != null && ctx.mounted) {
                          // Fill it straight away rather than leaving the user
                          // to wonder until tonight.
                          await DailyBackup.backupNow();
                          current = await DailyBackup.status();
                          setLocal(() {});
                        }
                      },
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: Text(current.folderUnreachable
                          ? 'Choose it again'
                          : current.hasDurableFolder
                              ? 'Change folder'
                              : 'Choose a folder'),
                    ),
                    if (current.folderChosen)
                      TextButton(
                        onPressed: () async {
                          await DailyBackup.clearFolder();
                          current = await DailyBackup.status();
                          setLocal(() {});
                        },
                        child: const Text('Stop'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'On this phone: ${current.location}',
                  style: const TextStyle(fontSize: 10, fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
            FilledButton(
              onPressed: () async {
                final ok = await DailyBackup.backupNow();
                current = await DailyBackup.status();
                setLocal(() {});
                if (ctx.mounted) {
                  ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                    content: Text(ok ? 'Saved a copy now.' : 'Could not save a copy.'),
                  ));
                }
              },
              child: const Text('Save now'),
            ),
          ],
        ),
      ),
    );
  }

  /// Restoring replaces everything, so it asks first and then restarts.
  Future<void> _restoreBackup(BuildContext dialogContext, BackupSnapshot snap) async {
    final label = snap.date == null ? snap.day : formatDay(snap.date!);
    final ok = await confirmDelete(
      dialogContext,
      title: 'Go back to $label?',
      message: 'Everything in the app right now is replaced by the copy saved '
          'on $label. Anything recorded since then is lost.',
      confirmLabel: 'Restore',
      permanent: true,
    );
    if (!ok) return;

    final restored = await DailyBackup.restore(snap.day);
    if (!mounted) return;
    if (dialogContext.mounted) Navigator.pop(dialogContext);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(restored
          ? 'Restored $label. Close and reopen the app to see it.'
          : 'Could not restore that copy.'),
      duration: const Duration(seconds: 6),
    ));
  }

  /// Lets the user pick which on-device engine sorts their payments. Nothing
  /// here sends anything anywhere — both options run on the phone.
  Future<void> _showLocalAiDialog(UserSettingsModel? settings) async {
    if (settings == null) return;
    final repo = ref.read(userSettingsRepositoryProvider);

    // Ask the device what it can actually run before offering it.
    final availability = await LocalAi.probe();
    if (!mounted) return;

    var chosen = LocalAiBackend.fromId(settings.localAiBackend);
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Sorting payments'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Payments are always found and checked by built-in rules on '
                  'your phone. An on-device assistant can also guess a category '
                  'for shops the rules do not recognise.\n\n'
                  'Nothing is ever sent off your phone, either way.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                RadioListTile<LocalAiBackend?>(
                  value: null,
                  groupValue: chosen,
                  onChanged: (v) => setLocal(() => chosen = v),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Built-in rules only'),
                  subtitle: const Text('Fastest, and uses no extra battery.',
                      style: TextStyle(fontSize: 11)),
                ),
                for (final backend in LocalAiBackend.values)
                  RadioListTile<LocalAiBackend?>(
                    value: backend,
                    groupValue: chosen,
                    onChanged: (availability[backend]?.available ?? false)
                        ? (v) => setLocal(() => chosen = v)
                        : null,
                    contentPadding: EdgeInsets.zero,
                    title: Text(backend.label),
                    subtitle: Text(
                        availability[backend]?.explanation ?? 'Checking...',
                        style: const TextStyle(fontSize: 11)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                await repo.saveSettings(settings.copyWith(
                  localAiBackend: chosen?.id,
                  clearLocalAiBackend: chosen == null,
                ));
                // The background isolate reads a published snapshot, so the new
                // choice has to be pushed now — otherwise screening with the app
                // closed keeps using the old engine until the next launch.
                await publishBackgroundContext(
                  accounts: await ref.read(accountRepositoryProvider).watchAccounts().first,
                  categories:
                      await ref.read(categoryRepositoryProvider).watchCategories().first,
                  accountHolderName: settings.accountHolderName?.trim() ?? '',
                  backend: chosen,
                );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
