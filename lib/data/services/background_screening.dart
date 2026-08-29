/// Screening that runs with the app closed.
///
/// The notification listener keeps capturing while the app is shut, but nothing
/// used to screen those captures until the user next opened it. A headless Dart
/// isolate (started from [BackgroundScreener] on the native side) runs this
/// entrypoint and works through whatever is queued.
///
/// This isolate MUST NOT open Hive. Two isolates holding the same box fight over
/// its lock file, and the app can be launched at any moment. Instead it writes
/// what it worked out back onto the queued item, and the app turns those into
/// transactions the next time it runs — which is then immediate, because the
/// thinking is already done.
library;

import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/core/secrets.dart';
import 'package:cashi_flow/data/services/transaction_screener.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';


const MethodChannel backgroundChannel =
    MethodChannel('com.weberq.cashiflow/background');

/// Keys the background pass adds to a queued notification.
class ScreenedKeys {
  static const marker = 's_screened';
  static const amount = 's_amount';
  static const direction = 's_direction';
  static const merchant = 's_merchant';
  static const accountId = 's_accountId';
  static const categoryId = 's_categoryId';
  static const reference = 's_reference';
  static const selfTransfer = 's_selfTransfer';
  static const reason = 's_reason';
}

/// The entrypoint the native side launches. Must be top-level and annotated so
/// it survives tree-shaking in a release build.
@pragma('vm:entry-point')
void backgroundScreeningEntrypoint() {
  WidgetsFlutterBinding.ensureInitialized();

  backgroundChannel.setMethodCallHandler((call) async {
    if (call.method != 'screenQueue') return null;
    try {
      await screenQueuedNotifications();
    } catch (e) {
      debugPrint('Background screening failed: $e');
    } finally {
      try {
        await backgroundChannel.invokeMethod('screeningFinished');
      } catch (_) {}
    }
    return true;
  });

  // Tell the native side the isolate is listening.
  backgroundChannel.invokeMethod('backgroundReady');
}

/// What the app mirrors out of Hive so this isolate can enrich a capture
/// without opening the database.
class ScreeningContext {
  final List<AccountModel> accounts;
  final List<CategoryModel> categories;
  final String accountHolderName;
  final String? apiKey;

  const ScreeningContext({
    this.accounts = const [],
    this.categories = const [],
    this.accountHolderName = '',
    this.apiKey,
  });

  static ScreeningContext parse(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return const ScreeningContext();
      return ScreeningContext(
        accounts: [
          for (final a in (map['accounts'] as List? ?? const []))
            AccountModel(
              id: '${a['id']}',
              name: '${a['name']}',
              type: '${a['type'] ?? 'Bank'}',
              balance: 0,
            )
        ],
        categories: [
          for (final c in (map['categories'] as List? ?? const []))
            CategoryModel(
              id: '${c['id']}',
              name: '${c['name']}',
              type: '${c['type'] ?? 'Expense'}',
              iconName: 'help_outline',
              colorHex: 0xFF9E9E9E,
            )
        ],
        accountHolderName: (map['holder'] ?? '').toString(),
        apiKey: (map['apiKey'] as String?)?.isNotEmpty == true
            ? map['apiKey'] as String
            : null,
      );
    } catch (_) {
      return const ScreeningContext();
    }
  }
}

/// Works through the queue: drops what is plainly not a payment, screens the
/// rest with AI, and writes the verdict back onto each item.
Future<void> screenQueuedNotifications() async {
  final raw = await backgroundChannel.invokeMethod<List<dynamic>>('getQueue');
  if (raw == null || raw.isEmpty) return;

  final queue = <Map<String, String>>[
    for (final item in raw)
      if (item is Map) item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''))
  ];

  // Anything a previous run already judged is left alone.
  final todo = queue.where((i) => i[ScreenedKeys.marker] != '1').toList();
  if (todo.isEmpty) return;

  final context = ScreeningContext.parse(
      await backgroundChannel.invokeMethod<String>('getContext') ?? '{}');

  // ── Deterministic pass: free, and kills obvious promos outright. ──
  final survivors = <Map<String, String>>[];
  for (final item in todo) {
    final local = screenNotification(item['rawTitle'] ?? '', item['rawText'] ?? '');
    if (local.verdict == ScreenVerdict.rejected) {
      await _drop(item['messageId']);
      continue;
    }
    survivors.add(item);
  }
  if (survivors.isEmpty) return;

  // ── AI pass. Without a key the items stay queued, unmarked, so the app
  //    screens them itself later rather than guessing here. ──
  final key = isEmbeddedGeminiKeyConfigured ? kEmbeddedGeminiApiKey : context.apiKey;
  if (key == null || key.isEmpty) return;

  final screener =
      TransactionScreener(apiKey: key, userName: context.accountHolderName);

  for (var i = 0; i < survivors.length; i += kScreenBatchSize) {
    final chunk =
        survivors.sublist(i, (i + kScreenBatchSize).clamp(0, survivors.length));
    final verdicts = await screener.screen(
      [for (final c in chunk) ScreenRequest(c['rawTitle'] ?? '', c['rawText'] ?? '')],
      context.accounts,
      context.categories,
    );
    // A failed call leaves the batch unmarked for the app to retry.
    if (verdicts == null) continue;

    for (var j = 0; j < chunk.length; j++) {
      final id = chunk[j]['messageId'];
      if (id == null) continue;
      final verdict = verdicts[j];

      if (!verdict.isTransaction) {
        await _drop(id);
        continue;
      }
      await backgroundChannel.invokeMethod('updateQueueItem', {
        'id': id,
        'fields': <String, String>{
          ScreenedKeys.marker: '1',
          ScreenedKeys.amount: verdict.amount?.toString() ?? '',
          ScreenedKeys.direction: verdict.direction ?? '',
          ScreenedKeys.merchant: verdict.merchant ?? '',
          ScreenedKeys.accountId: verdict.accountId ?? '',
          ScreenedKeys.categoryId: verdict.categoryId ?? '',
          ScreenedKeys.reference: verdict.reference ?? '',
          ScreenedKeys.selfTransfer: verdict.selfTransfer ? '1' : '0',
          ScreenedKeys.reason: verdict.reason,
        },
      });
    }
  }
}

Future<void> _drop(String? messageId) async {
  if (messageId == null) return;
  try {
    await backgroundChannel.invokeMethod('removeQueueItem', {'id': messageId});
  } catch (_) {}
}

/// Rebuilds a [ScreenedItem] from what a background pass wrote onto a queued
/// item, so the app can use it without calling the AI again.
ScreenedItem? screenedItemFrom(Map<String, String> queued) {
  if (queued[ScreenedKeys.marker] != '1') return null;
  String? text(String key) {
    final v = queued[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  return ScreenedItem(
    isTransaction: true,
    reason: queued[ScreenedKeys.reason] ?? '',
    amount: double.tryParse(queued[ScreenedKeys.amount] ?? ''),
    direction: text(ScreenedKeys.direction),
    merchant: text(ScreenedKeys.merchant),
    accountId: text(ScreenedKeys.accountId),
    categoryId: text(ScreenedKeys.categoryId),
    reference: text(ScreenedKeys.reference),
    selfTransfer: queued[ScreenedKeys.selfTransfer] == '1',
  );
}

/// Hands the native side the entrypoint above so it can start this isolate with
/// no Activity around, and mirrors out what the isolate needs from Hive.
Future<void> registerBackgroundScreening({
  required List<AccountModel> accounts,
  required List<CategoryModel> categories,
  required String accountHolderName,
  String? apiKey,
}) async {
  const channel = MethodChannel('com.weberq.cashiflow/upi');
  try {
    final handle = PluginUtilities.getCallbackHandle(backgroundScreeningEntrypoint);
    if (handle != null) {
      await channel.invokeMethod(
          'registerBackgroundEntrypoint', {'handle': handle.toRawHandle()});
    }
    await channel.invokeMethod('setScreeningContext', {
      'json': jsonEncode({
        'accounts': [
          for (final a in accounts)
            {'id': a.id, 'name': a.name.trim(), 'type': a.type}
        ],
        'categories': [
          for (final c in categories) {'id': c.id, 'name': c.name, 'type': c.type}
        ],
        'holder': accountHolderName,
        'apiKey': apiKey ?? '',
      }),
    });
  } catch (e) {
    debugPrint('Could not set up background screening: $e');
  }
}

/// Tells the native side whether the app is on screen. The background isolate
/// stands down while it is, so the two never work the same queue at once.
Future<void> setAppForeground(bool value) async {
  const channel = MethodChannel('com.weberq.cashiflow/upi');
  try {
    await channel.invokeMethod('setAppForeground', {'value': value});
  } catch (_) {}
}
