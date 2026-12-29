import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:quick_actions/quick_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:cashi_flow/data/services/background_screening.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/ai_gateway_service.dart';
import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/data/services/notification_service.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/presentation/core/router.dart';
import 'package:cashi_flow/presentation/core/theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  // Initialize Hive
  await Hive.initFlutter();

  // BUGFIX(1): Previously the legacy 'transactions' box was deleted from disk
  // on EVERY launch, which risked data loss. Run it as a guarded one-time
  // migration instead: only delete the stale box once, then persist a flag so
  // it never runs again.
  final prefs = await SharedPreferences.getInstance();
  if (!(prefs.getBool('legacy_tx_migrated') ?? false)) {
    try {
      await Hive.deleteBoxFromDisk('transactions');
    } catch (_) {}
    await prefs.setBool('legacy_tx_migrated', true);
  }

  // Register Adapters
  Hive.registerAdapter(TransactionModelAdapter());
  Hive.registerAdapter(AccountModelAdapter());
  Hive.registerAdapter(CategoryModelAdapter());
  Hive.registerAdapter(UserSettingsModelAdapter());
  Hive.registerAdapter(LoanModelAdapter());
  Hive.registerAdapter(ChatMessageModelAdapter());
  
  // Bulletproof Hive bootloader
  final boxes = [
    ('transactions_v2', () => Hive.openBox<TransactionModel>('transactions_v2')),
    ('accounts', () => Hive.openBox<AccountModel>('accounts')),
    ('categories', () => Hive.openBox<CategoryModel>('categories')),
    ('user_settings', () => Hive.openBox<UserSettingsModel>('user_settings')),
    ('loans', () => Hive.openBox<LoanModel>('loans')),
    (kChatBoxName, () => Hive.openBox<ChatMessageModel>(kChatBoxName)),
  ];

  for (final box in boxes) {
    try {
      await box.$2();
    } catch (e) {
      print('Hive Error opening ${box.$1}: $e. Forcing nuke.');
      await Hive.deleteBoxFromDisk(box.$1);
      await box.$2(); // Try again with fresh slate
    }
  }
  
  // MIGRATION: balances used to be a running total stored on the account and
  // patched by hand; they are now derived from the ledger (domain/balance.dart).
  //
  // The opening balance is BACK-SOLVED rather than copied: the stored total
  // already had some transactions folded into it, so copying it would count
  // those twice. Solving `opening = stored - sum(ledger)` means the first
  // derived balance equals the figure the user last saw, and every figure after
  // it re-flows from the ledger. Where the old total was itself wrong — it
  // never counted notification captures — the statement view now shows the
  // drift against the bank's own stated balance and offers to reconcile it.
  if (!(prefs.getBool('opening_balance_backsolved') ?? false)) {
    try {
      final accountBox = Hive.box<AccountModel>('accounts');
      final txBox = Hive.box<TransactionModel>('transactions_v2');
      final transactions = txBox.values.toList();

      DateTime? earliest;
      for (final tx in transactions) {
        if (earliest == null || tx.timestamp.isBefore(earliest)) earliest = tx.timestamp;
      }
      final anchor = earliest?.subtract(const Duration(seconds: 1));

      for (final account in accountBox.values.toList()) {
        var applied = 0.0;
        for (final tx in transactions) {
          applied += signedAmountFor(tx, account.id);
        }
        await accountBox.put(
          account.id,
          account.copyWith(
            // ignore: deprecated_member_use_from_same_package
            openingBalance: account.balance - applied,
            openingBalanceDate: anchor,
          ),
        );
      }
    } catch (e) {
      print('Opening balance migration failed: $e');
    }
    await prefs.setBool('opening_balance_backsolved', true);
  }

  // REPAIR: captures taken before transfer pairing existed.
  //
  // A transfer between two of the user's own accounts is announced twice, once
  // by each side, and until now both halves were recorded as separate rows —
  // the same money showing up as both spending and income, asking to be
  // reviewed twice. New captures are paired as they arrive; this joins the ones
  // already sitting in the ledger.
  //
  // Deliberately narrow: only rows still awaiting review are touched, so
  // anything the user has already confirmed or edited by hand is left exactly
  // as they left it.
  if (!(prefs.getBool('transfer_pairs_merged') ?? false)) {
    try {
      final txBox = Hive.box<TransactionModel>('transactions_v2');
      final unreviewed = txBox.values
          .where((t) =>
              t.status == 'needs_review' &&
              t.destinationAccountId == null &&
              t.accountId != 'unknown_bank' &&
              (t.type == 'Income' || t.type == 'Expense'))
          .toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

      final consumed = <String>{};
      for (final left in unreviewed) {
        if (consumed.contains(left.id)) continue;
        for (final right in unreviewed) {
          if (right.id == left.id || consumed.contains(right.id)) continue;
          if (right.type == left.type) continue;
          if ((right.amount - left.amount).abs() > 0.01) continue;
          if (right.accountId == left.accountId) continue;
          if (left.timestamp.difference(right.timestamp).abs() >
              const Duration(minutes: 10)) {
            continue;
          }

          final out = left.type == 'Expense' ? left : right;
          final into = left.type == 'Expense' ? right : left;
          await txBox.put(
            out.id,
            TransactionModel(
              id: out.id,
              amount: out.amount,
              timestamp: out.timestamp,
              title: 'Moved between your accounts',
              type: 'Transfer',
              accountId: out.accountId,
              destinationAccountId: into.accountId,
              categoryId: null,
              referenceNumber: out.referenceNumber ?? into.referenceNumber,
              description: 'Joined from two notifications recorded separately.',
              status: 'needs_review',
              rawNotificationText: out.rawNotificationText,
              isSelfTransfer: true,
            ),
          );
          await txBox.delete(into.id);
          consumed..add(left.id)..add(right.id);
          break;
        }
      }
    } catch (e) {
      print('Could not join existing transfer pairs: $e');
    }
    await prefs.setBool('transfer_pairs_merged', true);
  }

  // REPAIR: undo a wrong reading of what a card's balance means.
  //
  // A card's balance is the credit it has left; the debt is the gap between
  // that and the limit. An earlier build read the balance as the debt itself
  // and negated it on the way in, so a card with 84.39 of headroom was stored
  // as -84.39 and shown as being 84.39 in credit. Nothing else writes a
  // negative opening to a card, so any negative one is that mistake.
  if (!(prefs.getBool('credit_balance_meaning_fixed') ?? false)) {
    try {
      final accountBox = Hive.box<AccountModel>('accounts');
      for (final account in accountBox.values.toList()) {
        if (account.type != 'Credit') continue;

        // The add-account form used to invent a limit of twice the balance
        // rather than asking. That is not a limit and must not drive a debt
        // figure, so a limit matching the formula exactly is cleared.
        final magnitude = account.openingBalance.abs();
        final invented = account.creditLimit > 0 &&
            (account.creditLimit - magnitude * 2).abs() < 0.01;

        final wronglyNegated = account.openingBalance < 0;
        if (!wronglyNegated && !invented) continue;

        await accountBox.put(
          account.id,
          account.copyWith(
            openingBalance: wronglyNegated ? magnitude : account.openingBalance,
            creditLimit: invented ? 0 : account.creditLimit,
          ),
        );
      }
    } catch (e) {
      print('Could not correct card balances: $e');
    }
    await prefs.setBool('credit_balance_meaning_fixed', true);
  }

  // REPAIR: "Unknown Bank" is a placeholder the app creates to park a capture
  // whose account it could not work out. The user never held money in it, so it
  // must never carry an opening balance — its balance is only ever the sum of
  // whatever is parked there.
  //
  // The back-solve above could give it one. It ran while a capture sat on the
  // placeholder, solved `opening = stored - ledger`, and left a negative
  // opening behind; when that capture was later moved or deleted there was
  // nothing to cancel it, and the account showed a balance with no transactions
  // inside it. Forced to zero on every launch, since there is no case where a
  // non-zero value here is right.
  try {
    final accountBox = Hive.box<AccountModel>('accounts');
    final placeholder = accountBox.get('unknown_bank');
    if (placeholder != null && placeholder.openingBalance != 0) {
      await accountBox.put(
        'unknown_bank',
        placeholder.copyWith(openingBalance: 0, openingBalanceDate: null),
      );
    }
  } catch (e) {
    print('Could not reset the placeholder account: $e');
  }

  runApp(
    const ProviderScope(
      child: CashiFlowApp(),
    ),
  );
}

class CashiFlowApp extends ConsumerStatefulWidget {
  const CashiFlowApp({super.key});

  @override
  ConsumerState<CashiFlowApp> createState() => _CashiFlowAppState();
}

class _CashiFlowAppState extends ConsumerState<CashiFlowApp>
    with WidgetsBindingObserver {
  final QuickActions quickActions = const QuickActions();

  @override
  void initState() {
    super.initState();

    // Observe app lifecycle so we can drain the offline queue on every resume.
    WidgetsBinding.instance.addObserver(this);

    // Initialize the notification service at app root (creating the provider
    // starts listening) and drain any queued notifications once on startup —
    // independent of which screen mounts first.
    ref.read(notificationServiceProvider).syncOfflineQueue();

    // Claim the foreground so the background isolate stands down, and hand the
    // native side what it needs to screen captures while the app is closed.
    setAppForeground(true);
    _publishBackgroundContext();

    quickActions.initialize((String shortcutType) {
      if (shortcutType == 'action_scan') {
        ref.read(routerProvider).push('/scan');
      }
    });

    quickActions.setShortcutItems(<ShortcutItem>[
      const ShortcutItem(
        type: 'action_scan',
        localizedTitle: 'Scan & Pay',
        icon: 'ic_launcher',
      )
    ]);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    setAppForeground(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Reliably drain the native offline queue whenever the app returns to the
    // foreground — fixes delayed/missed transactions that previously only synced
    // when the Dashboard happened to mount the provider.
    if (state == AppLifecycleState.resumed) {
      setAppForeground(true);
      ref.read(notificationServiceProvider).syncOfflineQueue();
      _publishBackgroundContext();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // Hand the queue back to the background isolate on the way out.
      setAppForeground(false);
    }
  }

  /// Mirrors the accounts, categories, holder name and chosen engine the
  /// background isolate needs. It cannot read Hive itself — two isolates opening the same
  /// box fight over its lock — so the app publishes a snapshot instead.
  Future<void> _publishBackgroundContext() async {
    try {
      final accounts = await ref.read(accountRepositoryProvider).watchAccounts().first;
      final categories =
          await ref.read(categoryRepositoryProvider).watchCategories().first;
      final settings = await ref.read(userSettingsRepositoryProvider).getSettings();
      await registerBackgroundScreening(
        accounts: accounts,
        categories: categories,
        accountHolderName: settings?.accountHolderName?.trim() ?? '',
        backend: LocalAiBackend.fromId(settings?.localAiBackend),
      );
    } catch (e) {
      print('Could not publish background screening context: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep the notification service alive at the app root so listening + syncing
    // run regardless of the active route.
    ref.watch(notificationServiceProvider);
    // Keeps the figures other apps may read in step with the ledger. Watched
    // here rather than on a screen, because the whole point is that the file is
    // current without anybody having opened the right page.
    ref.watch(gatewayPublishingProvider);
    final router = ref.watch(routerProvider);
    
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        // Feed the dynamic colors into our AppTheme generator
        final isDark = Brightness.dark == MediaQuery.platformBrightnessOf(context);
        final theme = AppTheme.buildAdaptiveTheme(
          lightDynamic, 
          darkDynamic, 
          isDark ? Brightness.dark : Brightness.light
        );
        
        return MaterialApp.router(
          title: 'Cashi Flow',
          theme: theme,
          routerConfig: router,
          debugShowCheckedModeBanner: false,
        );
      },
    );
  }
}
