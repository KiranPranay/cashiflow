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
/// slow part is already done.
library;

import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/local_categoriser.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';

const MethodChannel backgroundChannel =
    MethodChannel('com.weberq.cashiflow/background');

/// How many queued notifications to work through in one pass. On-device
/// inference is slow enough that a long backlog is done in chunks, leaving the
/// rest for the next trigger rather than holding the engine open for minutes.
const int kScreenBatchSize = 20;

/// Keys the background pass adds to a queued notification.
class ScreenedKeys {
  static const marker = 's_screened';
  static const merchant = 's_merchant';
  static const categoryId = 's_categoryId';

  /// '1' when a model chose the category rather than the keyword list, so the
  /// app knows to offer it for confirmation instead of filing it silently.
  static const categoryFromModel = 's_categoryGuessed';
}

/// What a background pass worked out about a capture. Deliberately small: the
/// decision of whether something is a payment at all belongs to the rules, not
/// to a model, so only the enrichment travels.
class ScreenedItem {
  final String? merchant;
  final String? categoryId;

  /// True when [categoryId] is a model's guess rather than a keyword match.
  final bool categoryFromModel;

  const ScreenedItem({
    this.merchant,
    this.categoryId,
    this.categoryFromModel = false,
  });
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
        await LocalAi.release();
        await backgroundChannel.invokeMethod('screeningFinished');
      } catch (_) {}
    }
    return true;
  });

  backgroundChannel.invokeMethod('backgroundReady');
}

/// What the app mirrors out of Hive so this isolate can enrich a capture
/// without opening the database.
class ScreeningContext {
  final List<AccountModel> accounts;
  final List<CategoryModel> categories;
  final String accountHolderName;
  final LocalAiBackend? backend;

  const ScreeningContext({
    this.accounts = const [],
    this.categories = const [],
    this.accountHolderName = '',
    this.backend,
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
        backend: LocalAiBackend.fromId(map['backend'] as String?),
      );
    } catch (_) {
      return const ScreeningContext();
    }
  }
}

/// Works through the queue: drops what is plainly not a payment, and settles a
/// category for the rest so the app has nothing slow left to do.
Future<void> screenQueuedNotifications() async {
  final raw = await backgroundChannel.invokeMethod<List<dynamic>>('getQueue');
  if (raw == null || raw.isEmpty) return;

  final queue = <Map<String, String>>[
    for (final item in raw)
      if (item is Map) item.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''))
  ];

  final todo = queue.where((i) => i[ScreenedKeys.marker] != '1').toList();
  if (todo.isEmpty) return;

  final context = ScreeningContext.parse(
      await backgroundChannel.invokeMethod<String>('getContext') ?? '{}');

  var done = 0;
  for (final item in todo) {
    if (done >= kScreenBatchSize) break;
    final id = item['messageId'];

    // The rules decide whether this is a payment. Local models were measurably
    // worse at that call than these patterns, so they are not consulted for it.
    final local = screenNotification(item['rawTitle'] ?? '', item['rawText'] ?? '');
    if (local.verdict == ScreenVerdict.rejected) {
      await _drop(id);
      continue;
    }
    if (id == null) continue;

    final merchant = local.merchant.trim();
    final category = await categoriseMerchant(
      merchant: merchant,
      categories: context.categories,
      backend: context.backend,
      timeout: kBackgroundTimeout,
    );

    await backgroundChannel.invokeMethod('updateQueueItem', {
      'id': id,
      'fields': <String, String>{
        ScreenedKeys.marker: '1',
        ScreenedKeys.merchant: merchant,
        ScreenedKeys.categoryId: category.category?.id ?? '',
        ScreenedKeys.categoryFromModel: category.fromModel ? '1' : '0',
      },
    });
    done++;
  }
}

Future<void> _drop(String? messageId) async {
  if (messageId == null) return;
  try {
    await backgroundChannel.invokeMethod('removeQueueItem', {'id': messageId});
  } catch (_) {}
}

/// Rebuilds what a background pass wrote onto a queued item, so the app does not
/// redo the slow part.
ScreenedItem? screenedItemFrom(Map<String, String> queued) {
  if (queued[ScreenedKeys.marker] != '1') return null;
  String? text(String key) {
    final v = queued[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  return ScreenedItem(
    merchant: text(ScreenedKeys.merchant),
    categoryId: text(ScreenedKeys.categoryId),
    categoryFromModel: queued[ScreenedKeys.categoryFromModel] == '1',
  );
}

/// Hands the native side the entrypoint above so it can start this isolate with
/// no Activity around, and mirrors out what the isolate needs from Hive.
Future<void> registerBackgroundScreening({
  required List<AccountModel> accounts,
  required List<CategoryModel> categories,
  required String accountHolderName,
  LocalAiBackend? backend,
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
        'backend': backend?.id,
      }),
    });
  } catch (e) {
    debugPrint('Could not set up background screening: $e');
  }
}

/// Publishes the current accounts, categories, holder name and chosen engine
/// for the background isolate.
///
/// Must run whenever any of those change, not only at startup: picking an
/// engine in Settings and never republishing left the background pass running
/// rules-only while the UI said otherwise.
Future<void> publishBackgroundContext({
  required List<AccountModel> accounts,
  required List<CategoryModel> categories,
  required String accountHolderName,
  LocalAiBackend? backend,
}) =>
    registerBackgroundScreening(
      accounts: accounts,
      categories: categories,
      accountHolderName: accountHolderName,
      backend: backend,
    );

/// Tells the native side whether the app is on screen. The background isolate
/// stands down while it is, so the two never work the same queue at once.
Future<void> setAppForeground(bool value) async {
  const channel = MethodChannel('com.weberq.cashiflow/upi');
  try {
    await channel.invokeMethod('setAppForeground', {'value': value});
  } catch (_) {}
}
