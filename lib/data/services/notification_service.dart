import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/data/services/background_screening.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/local_categoriser.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/last_scan_provider.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/repositories/account_repository.dart';
import 'package:cashi_flow/domain/repositories/category_repository.dart';
import 'package:cashi_flow/domain/repositories/transaction_repository.dart';
import 'package:cashi_flow/domain/repositories/user_settings_repository.dart';

const _upiChannel = MethodChannel('com.weberq.cashiflow/upi');
const _notifChannel = EventChannel('com.weberq.cashiflow/notifications');

/// Two notifications for the same payment (bank SMS + the UPI app's own
/// receipt) arrive within seconds of each other. Same amount and direction
/// inside this window counts as one payment.
const Duration _kCrossSourceWindow = Duration(minutes: 6);

/// One transfer between the user's own accounts is announced twice: the bank
/// says money left, the wallet or the other bank says money arrived. The two
/// land seconds apart and describe the same movement.
const Duration _kTransferPairWindow = Duration(minutes: 10);

/// How far back to look for an identical re-post of the same notification.
const Duration _kFingerprintWindow = Duration(hours: 48);

class NotificationService {
  final TransactionRepository _repo;
  final AccountRepository _accountRepo;
  final CategoryRepository _categoryRepo;
  final UserSettingsRepository _settingsRepo;

  StreamSubscription? _subscription;
  bool _isProcessingQueue = false;

  /// Called with the timestamp whenever a scan completes, so the UI's
  /// "Last scanned" indicator can update. Wired up in the provider.
  void Function(DateTime)? onScanTimestampUpdated;

  NotificationService(
      this._repo, this._accountRepo, this._categoryRepo, this._settingsRepo);

  // ───────────────────────────── lifecycle ─────────────────────────────

  void startListening() {
    _syncOfflineQueue();
    _subscription?.cancel();
    _subscription = _notifChannel.receiveBroadcastStream().listen(
      (event) async {
        if (event is! Map) return;
        final data = event.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
        await _processBatch([data]);
        await _recordScan();
      },
      onError: (_) {},
    );
  }

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }

  /// Public entry point to drain the native offline queue. Safe to call
  /// repeatedly (re-entrancy guarded). Invoked on startup and on every app
  /// resume so syncing never depends on which screen happens to mount.
  Future<void> syncOfflineQueue() => _syncOfflineQueue();

  Future<void> _recordScan() async {
    final now = DateTime.now();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kLastScanPrefKey, now.millisecondsSinceEpoch);
    } catch (e) {
      print('Failed to persist last scan time: $e');
    }
    onScanTimestampUpdated?.call(now);
  }

  Future<void> _syncOfflineQueue() async {
    if (_isProcessingQueue) return;
    _isProcessingQueue = true;

    try {
      final List<dynamic>? pendingRaw =
          await _upiChannel.invokeMethod('getPendingNotifications');

      if (pendingRaw != null && pendingRaw.isNotEmpty) {
        final queue = <Map<String, String>>[
          for (final item in pendingRaw)
            if (item is Map)
              item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')),
        ];
        print('Found ${queue.length} offline queued notifications. Syncing now...');

        // Screen in batches so a large backlog costs a couple of AI calls
        // rather than one per notification.
        for (var i = 0; i < queue.length; i += kScreenBatchSize) {
          final chunk = queue.sublist(
              i, (i + kScreenBatchSize).clamp(0, queue.length));
          final handled = await _processBatch(chunk);
          for (final id in handled) {
            await _upiChannel.invokeMethod('removeQueuedNotification', {'id': id});
          }
          print('Batch ${i ~/ kScreenBatchSize}: cleared ${handled.length}/${chunk.length}');
        }
      }
      await _recordScan();
    } catch (e) {
      print('Offline Sync Engine Error: $e');
    } finally {
      _isProcessingQueue = false;
    }
  }

  // ───────────────────────────── screening ─────────────────────────────

  /// The on-device engine the user picked, or null for rules only. Nothing
  /// here ever reaches the network.
  LocalAiBackend? _backend(UserSettingsModel? settings) =>
      LocalAiBackend.fromId(settings?.localAiBackend);

  /// Screens a batch of raw notifications and persists whatever survives.
  ///
  /// Returns the message ids that were fully handled — including the ones
  /// rejected as promotional — so the native queue can drop them. An id is
  /// withheld only when persisting genuinely failed, so it is retried later.
  Future<Set<String>> _processBatch(List<Map<String, String>> items) async {
    final handled = <String>{};
    if (items.isEmpty) return handled;

    final settings = await _settingsRepo.watchSettings().first;
    final accounts = await _accountRepo.watchAccounts().first;
    final categories = await _categoryRepo.watchCategories().first;

    // ── Pass 1: deterministic, on-device. Drops obvious promos for free. ──
    // Items the background isolate already judged carry their verdict with
    // them; those skip straight to being written, so opening the app after a
    // spell away is instant instead of waiting on the network.
    final survivors = <_Candidate>[];
    final preScreened = <int, ScreenedItem>{};
    for (final data in items) {
      final id = data['messageId'];
      final rawTitle = data['rawTitle'] ?? '';
      final rawText = data['rawText'] ?? '';

      final alreadyScreened = screenedItemFrom(data);
      if (alreadyScreened != null) {
        preScreened[survivors.length] = alreadyScreened;
        survivors.add(_Candidate(
          data: data,
          local: screenNotification(rawTitle, rawText),
        ));
        continue;
      }

      final local = screenNotification(rawTitle, rawText);
      if (local.verdict == ScreenVerdict.rejected) {
        final preview = normalizeNotificationText('$rawTitle $rawText');
        print('Rejected locally (${local.rejectReason}): '
            '${preview.length > 60 ? preview.substring(0, 60) : preview}');
        if (id != null) handled.add(id);
        continue;
      }
      survivors.add(_Candidate(data: data, local: local));
    }
    if (survivors.isEmpty) return handled;

    // ── Pass 2: work out a category for each survivor. ──
    //
    // Deciding whether something is a payment stays with the rules above. On a
    // Pixel 9a the small models available on-device were measurably worse at
    // that judgement — a 0.5B model called every advert a payment — so they are
    // not asked. They are asked only to place a merchant the keyword list does
    // not recognise, which is a short multiple-choice question and the shape
    // they handle well.
    final backend = _backend(settings);
    final resolvedCategories = <int, CategorySuggestion>{};
    for (var i = 0; i < survivors.length; i++) {
      final pre = preScreened[i];
      if (pre?.categoryId != null) {
        // A background pass already settled this one.
        final settled = categories
            .where((c) => c.id == pre!.categoryId)
            .cast<CategoryModel?>()
            .firstOrNull;
        resolvedCategories[i] =
            CategorySuggestion(settled, agreed: pre!.categoryAgreed);
        continue;
      }
      final merchant = (pre?.merchant ?? survivors[i].local.merchant).trim();
      resolvedCategories[i] = await categoriseMerchant(
        merchant: merchant,
        categories: categories,
        backend: backend,
        accountHolderName: settings?.accountHolderName?.trim() ?? '',
      );
    }

    // ── Pass 3: persist. ──
    for (var i = 0; i < survivors.length; i++) {
      final c = survivors[i];
      final ok = await _persist(
        c,
        preScreened[i],
        resolvedCategories[i] ?? CategorySuggestion.none,
        accounts,
        categories,
      );
      final id = c.data['messageId'];
      if (ok && id != null) handled.add(id);
    }

    return handled;
  }

  /// The account holder's name, used by the screener to spot payments the user
  /// made to themselves (which are Transfers, not income).
  String _primaryAccountHolder(UserSettingsModel? settings) =>
      settings?.accountHolderName?.trim() ?? '';

  // ───────────────────────────── persistence ─────────────────────────────

  Future<bool> _persist(
    _Candidate c,
    ScreenedItem? ai,
    CategorySuggestion suggestion,
    List<AccountModel> accounts,
    List<CategoryModel> categories,
  ) async {
    final data = c.data;
    final rawTitle = data['rawTitle'] ?? '';
    final rawText = data['rawText'] ?? '';
    final messageId = data['messageId'];

    final amount = c.local.amount;
    if (amount == null || amount <= 0) {
      print('Skipping: no usable amount. raw="$rawTitle : $rawText"');
      return true; // unparseable — clear it rather than retrying forever
    }

    // Use the real notification time so an item synced hours later is logged
    // at its true time; fall back to now() if the native side omitted it.
    final postedAtMs = int.tryParse(data['postedAt'] ?? '');
    final timestamp = postedAtMs != null
        ? DateTime.fromMillisecondsSinceEpoch(postedAtMs)
        : DateTime.now();

    final reference = c.local.reference;
    final merchant = (ai?.merchant ?? c.local.merchant).trim();

    // A payment between the user's own accounts must keep its real direction —
    // "Received Rs.500 ... from <your own name>" is money IN — or the account
    // balance cannot be derived. The self-transfer flag is what keeps it out of
    // the income and expense totals, where it would double-count.
    final type = c.local.type;
    // A transfer to the user's own name is money moving between their own
    // accounts, so it must not count as income or expense.
    final holder = _primaryAccountHolder(await _settingsRepo.getSettings());
    final isSelfTransfer = holder.isNotEmpty &&
        merchant.toLowerCase().contains(holder.toLowerCase().split(' ').first) &&
        merchant.toLowerCase().replaceAll(' ', '') ==
            holder.toLowerCase().replaceAll(' ', '');

    // ── Dedupe ──
    if (await _isDuplicate(
      reference: reference,
      fingerprint: notificationFingerprint(rawTitle, rawText),
      amount: amount,
      type: type,
      timestamp: timestamp,
    )) {
      return true;
    }

    final account = _resolveAccount(null, '$rawTitle $rawText', accounts);
    final category = suggestion.category;

    // A user-initiated payment from the Pay Hub sits in 'pending' waiting for
    // its confirmation notification. Match on that, never on other captures.
    final pending = await _repo.findPendingByAmount(amount);
    if (pending != null) {
      final confirmed = pending.copyWith(
        status: 'success',
        title: merchant.isNotEmpty ? merchant : pending.title,
        description: merchant.isNotEmpty ? 'Payee: $merchant (auto-matched)' : pending.description,
        type: type,
        accountId: account?.id ?? pending.accountId,
        categoryId: category?.id ?? pending.categoryId,
        referenceNumber: reference ?? pending.referenceNumber,
        isSelfTransfer: isSelfTransfer,
        categoryGuessed: suggestion.needsConfirming,
      );
      // Confirming the intent is enough: the balance is derived from the
      // ledger, and 'pending' rows are excluded until they reach this point.
      await _repo.updateTransaction(confirmed);
      return true;
    }

    // Before recording this as its own transaction, see whether it is the other
    // half of one already captured — money leaving one of the user's accounts
    // and arriving in another is one transfer, not two payments.
    if (account != null &&
        (type == 'Income' || type == 'Expense') &&
        await _pairWithOppositeLeg(
          amount: amount,
          type: type,
          accountId: account.id,
          timestamp: timestamp,
          reference: reference,
        )) {
      return true;
    }

    final resolvedAccount = account ?? await _getOrCreateUnknownAccount();
    final resolvedCategory = category ?? await _getOrCreateUnknownCategory();

    // A capture only skips the review inbox when everything about it is known
    // for certain: that it is a payment at all, which account, who it was with,
    // and a category both the keyword list and the on-device model
    // independently agreed on. Measured against real merchants neither method
    // alone is good enough to file silently — keywords 17/19, the best local
    // model 12/19 — but what both reach separately is worth trusting.
    //
    // The verdict matters as much as the fields. An undecided capture is one
    // where a payment verb and a promotional phrase both fired, so it may be a
    // real debit or an advert wearing banking words. Those are kept visible in
    // the review inbox rather than counted: filing them silently is how a
    // "Salary credited. FREE jewellery worth Rs.15,000" promo became income.
    final fullyResolved = c.local.verdict == ScreenVerdict.transaction &&
        account != null &&
        category != null &&
        suggestion.agreed &&
        merchant.isNotEmpty;

    final tx = TransactionModel(
      id: messageId ?? DateTime.now().millisecondsSinceEpoch.toString(),
      amount: amount,
      timestamp: timestamp,
      title: merchant.isNotEmpty ? merchant : 'Unknown Transfer',
      type: type,
      accountId: resolvedAccount.id,
      categoryId: resolvedCategory.id,
      referenceNumber: reference,
      description: null,
      status: fullyResolved ? 'success' : 'needs_review',
      rawNotificationText: '$rawTitle : $rawText',
      isSelfTransfer: isSelfTransfer,
      categoryGuessed: suggestion.needsConfirming,
    );

    try {
      await _repo.addTransaction(tx);
    } catch (e) {
      print('Failed to save synced transaction to Hive: $e');
      return false;
    }
    return true;
  }

  /// Joins this capture to the opposite half of the same transfer, if it is
  /// already recorded, and returns true when it did.
  ///
  /// A transfer between two accounts the user owns arrives as two separate
  /// notifications with opposite directions — Axis says Rs.100 left, Amazon Pay
  /// says Rs.100 arrived. The cross-source dedupe cannot catch that pair: it
  /// looks for the *same* direction, because it exists for one payment reported
  /// twice by two apps. So both halves used to land as unrelated rows, each
  /// asking to be reviewed, and the money looked like it had been both spent
  /// and earned.
  ///
  /// Matching on amount and opposite direction inside a short window is enough:
  /// two genuinely unrelated payments of exactly the same amount, in opposite
  /// directions, on two different accounts the user owns, minutes apart, is not
  /// a realistic coincidence — and the result still goes to the review inbox.
  Future<bool> _pairWithOppositeLeg({
    required double amount,
    required String type,
    required String accountId,
    required DateTime timestamp,
    required String? reference,
  }) async {
    final wanted = type == 'Expense' ? 'Income' : 'Expense';
    final all = await _repo.getAllTransactions();

    for (final other in all) {
      if (other.type != wanted) continue;
      if ((other.amount - amount).abs() > 0.01) continue;
      if (other.accountId == accountId) continue;
      // Only pair captures still in the ledger as plain one-sided rows; a
      // transfer the user has already built by hand must not be touched.
      if (other.destinationAccountId != null) continue;
      if (other.accountId == 'unknown_bank') continue;
      if (timestamp.difference(other.timestamp).abs() > _kTransferPairWindow) continue;

      final from = type == 'Expense' ? accountId : other.accountId;
      final to = type == 'Expense' ? other.accountId : accountId;

      // Built rather than copyWith'd: copyWith reads null as "keep what is
      // there", so it cannot clear the category, and a transfer between your
      // own accounts is not spending and must not keep one.
      await _repo.updateTransaction(TransactionModel(
        id: other.id,
        amount: other.amount,
        timestamp: other.timestamp,
        title: 'Moved between your accounts',
        type: 'Transfer',
        accountId: from,
        destinationAccountId: to,
        categoryId: null,
        referenceNumber: other.referenceNumber ?? reference,
        description: 'Matched from two notifications: money left one account '
            'and arrived in the other.',
        status: 'needs_review',
        rawNotificationText: other.rawNotificationText,
        isSelfTransfer: true,
      ));
      print('Paired ${amount.toStringAsFixed(2)} into one transfer.');
      return true;
    }
    return false;
  }

  /// True when this payment is already in the ledger.
  ///
  /// Three layers, cheapest first: an exact reference match, an identical
  /// notification re-post, and the same amount arriving from a second source
  /// (bank SMS plus the UPI app's own receipt) moments apart.
  Future<bool> _isDuplicate({
    required String? reference,
    required String fingerprint,
    required double amount,
    required String type,
    required DateTime timestamp,
  }) async {
    if (reference != null && reference.isNotEmpty) {
      final existing = await _repo.findByReferenceNumber(reference);
      if (existing != null) {
        print('Duplicate: reference $reference already recorded.');
        return true;
      }
    }

    final all = await _repo.getAllTransactions();
    for (final tx in all) {
      final raw = tx.rawNotificationText;
      if (raw != null &&
          timestamp.difference(tx.timestamp).abs() <= _kFingerprintWindow &&
          notificationFingerprint('', raw) == fingerprint) {
        print('Duplicate: identical notification already recorded.');
        return true;
      }

      if ((tx.amount - amount).abs() < 0.01 &&
          tx.type == type &&
          timestamp.difference(tx.timestamp).abs() <= _kCrossSourceWindow) {
        print('Duplicate: same ${amount.toStringAsFixed(2)} $type from a second source.');
        return true;
      }
    }
    return false;
  }

  // ───────────────────────────── resolution ─────────────────────────────

  /// Picks the account this notification refers to: the AI's choice when it
  /// matched one, else the account whose name appears in the notification text.
  AccountModel? _resolveAccount(
      String? aiAccountId, String text, List<AccountModel> accounts) {
    if (aiAccountId != null) {
      for (final a in accounts) {
        if (a.id == aiAccountId) return a;
      }
    }

    final lower = text.toLowerCase();
    const generic = {'bank', 'card', 'account', 'credit', 'wallet', 'cash'};
    AccountModel? best;
    var bestScore = 0;
    for (final a in accounts) {
      if (a.id == 'unknown_bank') continue;
      var score = 0;
      for (final token in a.name.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
        if (token.length < 4 || generic.contains(token)) continue;
        if (lower.contains(token)) score++;
      }
      if (score > bestScore) {
        bestScore = score;
        best = a;
      }
    }
    return best;
  }

  Future<AccountModel> _getOrCreateUnknownAccount() async {
    final accounts = await _accountRepo.watchAccounts().first;
    for (final a in accounts) {
      if (a.id == 'unknown_bank' || a.name == 'Unknown Bank') return a;
    }
    // openingBalance stays 0: this is a parking place for captures whose
    // account could not be worked out, not somewhere the user holds money.
    final unknown = AccountModel(
      id: 'unknown_bank',
      name: 'Unknown Bank',
      balance: 0,
      type: 'Bank',
      openingBalance: 0,
    );
    await _accountRepo.addAccount(unknown);
    return unknown;
  }

  Future<CategoryModel> _getOrCreateUnknownCategory() async {
    final categories = await _categoryRepo.watchCategories().first;
    for (final c in categories) {
      if (c.id == 'unknown_category' || c.name == 'Unknown Category') return c;
    }
    final unknown = CategoryModel(
      id: 'unknown_category',
      name: 'Unknown Category',
      type: 'Expense',
      iconName: 'help_outline',
      colorHex: 0xFF9E9E9E,
    );
    await _categoryRepo.addCategory(unknown);
    return unknown;
  }

  // ───────────────────────────── permissions ─────────────────────────────

  static Future<bool> isPermissionGranted() async {
    try {
      final result = await _upiChannel.invokeMethod<bool>('isNotificationAccessGranted');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> requestPermission() async {
    try {
      await _upiChannel.invokeMethod('requestNotificationAccess');
    } catch (_) {}
  }
}

/// A notification that survived the deterministic gate, paired with what that
/// pass managed to extract.
class _Candidate {
  final Map<String, String> data;
  final LocalScreenResult local;

  _Candidate({required this.data, required this.local});
}

final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService(
    ref.watch(transactionRepositoryProvider),
    ref.watch(accountRepositoryProvider),
    ref.watch(categoryRepositoryProvider),
    ref.watch(userSettingsRepositoryProvider),
  );
  // Push scan timestamps into the lastScanProvider for the "Last scanned" UI.
  service.onScanTimestampUpdated =
      (dt) => ref.read(lastScanProvider.notifier).set(dt);
  service.startListening();
  ref.onDispose(() => service.dispose());
  return service;
});
