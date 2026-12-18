import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/domain/account_routing.dart';
import 'package:cashi_flow/data/services/background_screening.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/local_categoriser.dart';
import 'package:cashi_flow/data/services/local_screener.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/last_scan_provider.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/reversals.dart';
import 'package:cashi_flow/domain/review_reasons.dart'
    show kUnknownAccountId, kUnknownCategoryId;
import 'package:cashi_flow/domain/transfer_pairing.dart';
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

    final backend = _backend(settings);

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
          note: alreadyScreened.screeningNote,
        ));
        continue;
      }

      final local = screenNotification(rawTitle, rawText);

      // Where the rules were undecided, or threw something away on a veto that
      // can be appealed, the model on the device gets a reading. What it is
      // allowed to change is bounded in [screenWithModel]; the short of it is
      // that it can move a capture into or out of the review inbox and nowhere
      // else.
      final decision = await screenWithModel(
        rawTitle: rawTitle,
        rawText: rawText,
        verdict: local.verdict,
        rejectReason: local.rejectReason,
        hasAmount: (local.amount ?? 0) > 0,
        backend: backend,
      );

      final dropped = decision.action == ScreenAction.drop ||
          (local.verdict == ScreenVerdict.rejected &&
              decision.action != ScreenAction.review);
      if (dropped) {
        final preview = normalizeNotificationText('$rawTitle $rawText');
        print('Rejected locally (${decision.note ?? local.rejectReason}): '
            '${preview.length > 60 ? preview.substring(0, 60) : preview}');
        if (id != null) handled.add(id);
        continue;
      }
      survivors.add(_Candidate(data: data, local: local, note: decision.note));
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

  /// Goes back over the captures already waiting to be checked and drops the
  /// ones that would not be kept today, returning them as they were.
  ///
  /// An inbox filled by an older version of this screening keeps its adverts
  /// forever: nothing re-reads a capture once it is stored. This re-runs the
  /// rules over each one's own notification and, where they cannot settle it,
  /// asks the model — the same judgement a new capture gets, applied to the
  /// backlog.
  ///
  /// Dropped means cancelled, not deleted: the row counts towards nothing and
  /// shows nowhere, but it stays in the ledger so a re-post is still
  /// recognised. The rows are returned so the caller can put them back.
  ///
  /// A capture entered by hand is never touched. There is no notification
  /// behind it to re-read, so there is nothing to re-read it with.
  Future<List<TransactionModel>> recheckPendingReviews() async {
    final settings = await _settingsRepo.watchSettings().first;
    final backend = _backend(settings);
    final all = await _repo.getAllTransactions();

    final dropped = <TransactionModel>[];
    for (final tx in all) {
      if (tx.status != 'needs_review') continue;
      final raw = tx.rawNotificationText;
      if (raw == null || raw.trim().isEmpty) continue;

      final local = screenNotification('', raw);
      if (local.verdict == ScreenVerdict.transaction) continue;

      final kind = worthAsking(
        verdict: local.verdict,
        rejectReason: local.rejectReason,
        hasAmount: (local.amount ?? 0) > 0,
      )
          ? await readWithModel(text: raw, backend: backend)
          : null;

      if (!wouldBeDroppedNow(
        verdict: local.verdict,
        rejectReason: local.rejectReason,
        hasAmount: (local.amount ?? 0) > 0,
        kind: kind,
      )) {
        continue;
      }

      dropped.add(tx);
      await _repo.updateTransaction(tx.copyWith(
        status: 'cancelled',
        description: 'Dropped on a re-check: not a payment.',
        screeningNote: kind == null
            ? 'The rules read this as an advert.'
            : 'Dropped: Tara Core read this as ${kind.label}.',
      ));
    }
    print('Re-checked the inbox: dropped ${dropped.length}.');
    return dropped;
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
    final paidToSelf = holder.isNotEmpty &&
        merchant.toLowerCase().contains(holder.toLowerCase().split(' ').first) &&
        merchant.toLowerCase().replaceAll(' ', '') ==
            holder.toLowerCase().replaceAll(' ', '');

    // Settling one's own credit card is the other way money moves between two
    // accounts the user owns. It is not a spend: the purchases it covers were
    // already recorded on the card, so counting the payment too would show the
    // same money going out twice.
    final isSelfTransfer =
        paidToSelf || looksLikeOwnCardPayment('$rawTitle $rawText', accounts);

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
    //
    // Attempted even when the account could not be read. An unplaced leg joined
    // to a placed one is a single row to correct, where before it was two rows
    // that showed the same money as both spent and earned.
    final resolvedAccount = account ?? await _getOrCreateUnknownAccount();
    if (await _pairWithOppositeLeg(
      leg: TransferLeg(
        amount: amount,
        type: type,
        accountId: resolvedAccount.id,
        timestamp: timestamp,
        reference: reference,
      ),
      source: '$rawTitle : $rawText',
    )) {
      return true;
    }

    // Failing that, see whether it undoes a charge already recorded on the
    // same account: a timed-out card reader or a cancelled ride is announced
    // twice, and counted twice unless the pair is recognised.
    final reversal = await _reversalOf(
      leg: ReversalLeg(
        amount: amount,
        type: type,
        accountId: resolvedAccount.id,
        timestamp: timestamp,
        reference: reference,
      ),
    );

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
      description: reversal == null ? null : kReversalNote,
      // A recognised reversal is settled business: both lines are real, and
      // together they move nothing. Sending it to the inbox would ask the user
      // to confirm money that never left.
      status: fullyResolved || reversal != null ? 'success' : 'needs_review',
      rawNotificationText: '$rawTitle : $rawText',
      isSelfTransfer: isSelfTransfer || reversal != null,
      categoryGuessed: suggestion.needsConfirming,
      screeningNote: c.note,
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
  /// Which captures belong together is decided by [findTransferPair], where the
  /// reasoning is set out and tested. All this does is write the result: one
  /// transfer row carrying both notifications, in place of the leg that was
  /// already there.
  Future<bool> _pairWithOppositeLeg({
    required TransferLeg leg,
    required String source,
  }) async {
    final pair = findTransferPair(
      leg: leg,
      ledger: await _repo.getAllTransactions(),
    );
    if (pair == null) return false;

    final other = pair.other;
    final from = leg.type == 'Expense' ? leg.accountId : other.accountId;
    final to = leg.type == 'Expense' ? other.accountId : leg.accountId;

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
      referenceNumber: _firstNonEmpty(other.referenceNumber, leg.reference),
      description: pair.evidence == PairEvidence.sharedReference
          ? 'Matched from two notifications sharing one reference number: '
              'money left one account and arrived in the other.'
          : 'Matched from two notifications: the same amount left one account '
              'and arrived in another, minutes apart.',
      // Both notifications are kept, so the review inbox can show the evidence
      // for each side of the movement rather than only the half it replaced.
      rawNotificationText:
          mergedSourceText(other.rawNotificationText, source),
      status: pair.canFileWithoutChecking ? 'success' : 'needs_review',
      isSelfTransfer: true,
    ));
    print('Paired ${leg.amount.toStringAsFixed(2)} into one transfer '
        '(${pair.evidence.name}).');
    return true;
  }

  /// Marks the charge this capture undoes, and returns it.
  ///
  /// Which rows belong together is decided by [findReversal], where the
  /// reasoning is set out and tested. All this does is write the result: the
  /// earlier row stops counting as a payment, and the caller stops the new one
  /// counting as income.
  ///
  /// Only an unambiguous match is acted on. A pair matched on the amount alone
  /// is also what a refund for something genuinely bought looks like, and
  /// silently hiding that would lose both a real payment and the real money
  /// coming back; those are left to the review inbox.
  ///
  /// Neither balance moves either way. The charge still takes the money off
  /// the account and the credit still puts it back, because a balance is
  /// derived from the amount and the direction alone and never reads this
  /// mark. Only spending and earnings change.
  Future<Reversal?> _reversalOf({required ReversalLeg leg}) async {
    final found = findReversal(
      leg: leg,
      ledger: await _repo.getAllTransactions(),
    );
    if (found == null || !found.canFileWithoutChecking) return null;

    final original = found.original;
    if (!original.isSelfTransfer) {
      await _repo.updateTransaction(original.copyWith(
        isSelfTransfer: true,
        description: kReversalNote,
      ));
    }
    print('Reversal: ${leg.amount.toStringAsFixed(2)} put back on '
        '${leg.accountId}; neither line now counts.');
    return found;
  }

  static String? _firstNonEmpty(String? a, String? b) {
    if (a != null && a.trim().isNotEmpty) return a;
    if (b != null && b.trim().isNotEmpty) return b;
    return null;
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
      if (existing != null &&
          referenceMeansDuplicate(existing: existing, type: type)) {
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
  /// matched one, else the account the text names. See
  /// [resolveAccountFor] for why the kind of instrument matters as much as
  /// the bank's name.
  AccountModel? _resolveAccount(
      String? aiAccountId, String text, List<AccountModel> accounts) {
    if (aiAccountId != null) {
      for (final a in accounts) {
        if (a.id == aiAccountId) return a;
      }
    }
    return resolveAccountFor(text, accounts);
  }

  Future<AccountModel> _getOrCreateUnknownAccount() async {
    final accounts = await _accountRepo.watchAccounts().first;
    for (final a in accounts) {
      if (a.id == kUnknownAccountId || a.name == 'Unknown Bank') return a;
    }
    // openingBalance stays 0: this is a parking place for captures whose
    // account could not be worked out, not somewhere the user holds money.
    final unknown = AccountModel(
      id: kUnknownAccountId,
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
      if (c.id == kUnknownCategoryId || c.name == 'Unknown Category') return c;
    }
    final unknown = CategoryModel(
      id: kUnknownCategoryId,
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

/// A notification that survived screening, paired with what that pass managed
/// to extract and with anything the on-device model said about it.
class _Candidate {
  final Map<String, String> data;
  final LocalScreenResult local;

  /// The model's reading, in the user's words, when it had one. Kept on the
  /// row so the review inbox can say why this is in front of them.
  final String? note;

  _Candidate({required this.data, required this.local, this.note});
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
