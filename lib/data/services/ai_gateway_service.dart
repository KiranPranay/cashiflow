/// Leaving the figures where something else can pick them up.
///
/// Two readers, one job each:
///
///  * `ai_gateway/answers.json` is what [FinanceProvider] serves to another app
///    on this phone. Every answer is worked out here, in Dart, because Kotlin
///    must never open a Hive box.
///  * `ai_gateway/summary.json` is the readable export. The daily backup copies
///    it into the chosen folder, so whatever syncs that folder — a Drive sync,
///    a card, anything — carries a current summary without the app being opened
///    to produce one.
///
/// Neither file holds a secret. Both go through the same masking as the manual
/// export, and `test/ai_gateway_test.dart` holds that to be true rather than
/// taking it on trust.
///
/// Nothing in here opens a socket. The app has no INTERNET permission and this
/// does not ask for one: it writes two files into the app's own storage and
/// stops there.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/ai_access.dart';
import '../../domain/ai_export.dart';
import '../../domain/ai_gateway.dart';
import '../../domain/ai_queries.dart';
import 'ai_export_service.dart';

const MethodChannel _channel = MethodChannel('com.weberq.cashiflow/access');

/// Where the two files live, under the app's own support directory.
const String kGatewayFolder = 'ai_gateway';
const String kAnswersFileName = 'answers.json';
const String kSummaryFileName = 'summary.json';

/// Whether other apps are told the names of people whose cards are rotated.
///
/// Off by default, and that default is the considered one: the debt is the
/// user's business, but the name on a borrowed card belongs to someone who
/// never agreed to be in another app's logs. The figures are reported either
/// way — only the name is withheld.
const String kShareHolderNamesKey = 'ai_gateway_share_holder_names';

/// What Settings shows about the file on disk.
class GatewayFreshness {
  const GatewayFreshness({this.generatedAt, this.bytes = 0});

  final DateTime? generatedAt;
  final int bytes;

  bool get exists => generatedAt != null;

  Duration? get age =>
      generatedAt == null ? null : DateTime.now().difference(generatedAt!);
}

class AiGatewayService {
  const AiGatewayService();

  Future<Directory> _folder() async {
    final support = await getApplicationSupportDirectory();
    final folder = Directory('${support.path}/$kGatewayFolder');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    return folder;
  }

  /// Whether names of other people may be handed to another app.
  Future<bool> shareHolderNames() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kShareHolderNamesKey) ?? false;
  }

  Future<void> setShareHolderNames(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kShareHolderNamesKey, value);
  }

  /// Works out every answer and leaves both files on disk.
  ///
  /// Written to a temporary name and then renamed, because the provider can be
  /// read from another app at any moment and a half-written file is worse than
  /// yesterday's complete one. Rename is atomic within a directory.
  Future<GatewayFreshness> publish(
    FinancialSnapshot snapshot, {
    bool? includeHolderNames,
    DateTime? generatedAt,
  }) async {
    final now = generatedAt ?? DateTime.now();
    final withNames = includeHolderNames ?? await shareHolderNames();
    final names = withNames ? AiNamePolicy.named : AiNamePolicy.anonymous;
    final folder = await _folder();

    final answers = buildGatewayAnswers(
      snapshot,
      names: names,
      generatedAt: now,
    );
    final summary = buildAiExport(
      snapshot,
      options: AiExportOptions(
        detail: AiExportDetail.full,
        includeHolderNames: withNames,
      ),
      generatedAt: now,
    );

    await _writeAtomically(folder, kAnswersFileName, answers);
    final bytes = await _writeAtomically(folder, kSummaryFileName, summary);
    return GatewayFreshness(generatedAt: now, bytes: bytes);
  }

  Future<int> _writeAtomically(
    Directory folder,
    String name,
    Map<String, dynamic> body,
  ) async {
    final text = const JsonEncoder.withIndent('  ').convert(body);
    final temp = File('${folder.path}/$name.writing');
    await temp.writeAsString(text, flush: true);
    await temp.rename('${folder.path}/$name');
    return text.length;
  }

  /// The masked summary, as the backup and the nightly copy both write it.
  ///
  /// Public so the Drive backup sends the same file the chosen folder gets.
  /// This is the one an assistant reads; it is not a backup and nothing can be
  /// restored from it.
  Future<Map<String, dynamic>> summaryFor(
    FinancialSnapshot snapshot, {
    DateTime? generatedAt,
  }) async {
    final withNames = await shareHolderNames();
    return buildAiExport(
      snapshot,
      options: AiExportOptions(
        detail: AiExportDetail.full,
        includeHolderNames: withNames,
      ),
      generatedAt: generatedAt ?? DateTime.now(),
    );
  }

  /// How old what is on disk is. Null fields mean nothing has been written yet.
  Future<GatewayFreshness> freshness() async {
    final folder = await _folder();
    final file = File('${folder.path}/$kAnswersFileName');
    if (!file.existsSync()) return const GatewayFreshness();
    try {
      final body = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return GatewayFreshness(
        generatedAt: DateTime.tryParse(body['generated_at'] as String? ?? ''),
        bytes: file.lengthSync(),
      );
    } catch (_) {
      // A file we cannot read is one the provider cannot serve either. Report it
      // as absent rather than as present and fine.
      return const GatewayFreshness();
    }
  }

  /// Takes both files away. Used when the user turns the gateway off.
  Future<void> withdraw() async {
    final folder = await _folder();
    for (final name in [kAnswersFileName, kSummaryFileName]) {
      final file = File('${folder.path}/$name');
      if (file.existsSync()) file.deleteSync();
    }
  }

  // ── Who may read, and who has asked ──

  Future<List<AppGrant>> grants() async {
    final raw = await _channel.invokeMethod<String>('grants') ?? '[]';
    return _decodeList(raw).map(AppGrant.fromJson).toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
  }

  Future<List<AccessRequest>> requests() async {
    final raw = await _channel.invokeMethod<String>('requests') ?? '[]';
    final list = _decodeList(raw).map(AccessRequest.fromJson).toList()
      ..sort((a, b) => b.askedAt.compareTo(a.askedAt));
    return list;
  }

  /// Writes the user's answer. [tools] is ignored unless [state] is allowed.
  Future<void> decide({
    required String package,
    required String label,
    required AccessState state,
    Set<String> tools = const <String>{},
  }) async {
    await _channel.invokeMethod<void>('decide', {
      'package': package,
      'label': label,
      'state': state.name,
      'tools': state == AccessState.allowed ? sortedTools(tools) : <String>[],
    });
  }

  Future<void> forget(String package) =>
      _channel.invokeMethod<void>('forget', {'package': package});

  List<Map<String, dynamic>> _decodeList(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map) Map<String, dynamic>.from(item)
    ];
  }
}

final aiGatewayServiceProvider =
    Provider<AiGatewayService>((ref) => const AiGatewayService());

/// How long the ledger must sit still before the files are rewritten.
///
/// Importing a statement moves the ledger a few hundred times in a second. The
/// files are a quarter of a megabyte; writing one per transaction would be
/// pointless work on the phone's flash. Nothing reads these often enough for a
/// few seconds of lag to matter.
const Duration kGatewaySettleDelay = Duration(seconds: 6);

/// Keeps the files current without anybody remembering to refresh them.
class GatewayPublisher {
  GatewayPublisher(this._service);

  final AiGatewayService _service;
  Timer? _settling;
  FinancialSnapshot? _waiting;
  bool _writing = false;

  /// The last write that finished, for Settings to show.
  GatewayFreshness get lastWrite => _lastWrite;
  GatewayFreshness _lastWrite = const GatewayFreshness();

  /// Notes that the ledger moved. Writes once it stops moving.
  void schedule(FinancialSnapshot snapshot) {
    if (snapshot.accounts.isEmpty && snapshot.transactions.isEmpty) return;
    _waiting = snapshot;
    _settling?.cancel();
    _settling = Timer(kGatewaySettleDelay, _flush);
  }

  /// Writes now, ignoring the delay. What the refresh button calls.
  Future<GatewayFreshness> publishNow(FinancialSnapshot snapshot) async {
    _settling?.cancel();
    _waiting = null;
    _lastWrite = await _service.publish(snapshot);
    return _lastWrite;
  }

  Future<void> _flush() async {
    final snapshot = _waiting;
    if (snapshot == null || _writing) return;
    _waiting = null;
    _writing = true;
    try {
      _lastWrite = await _service.publish(snapshot);
    } catch (error, stack) {
      // A file that could not be written is yesterday's answer still on disk,
      // which carries its own as_of. Worth a log, not worth a dead screen.
      debugPrint('Could not publish the figures for other apps: $error\n$stack');
    } finally {
      _writing = false;
      // Something arrived while we were writing; it has not been written yet.
      if (_waiting != null) _settling = Timer(kGatewaySettleDelay, _flush);
    }
  }

  void dispose() {
    _settling?.cancel();
    _settling = null;
  }
}

final gatewayPublisherProvider = Provider<GatewayPublisher>((ref) {
  final publisher = GatewayPublisher(ref.read(aiGatewayServiceProvider));
  ref.onDispose(publisher.dispose);
  return publisher;
});

/// Watched at the app root, so the files follow the ledger.
///
/// Separate from [gatewayPublisherProvider] so that reading the publisher — to
/// refresh on demand, say — does not itself subscribe a screen to every change
/// in the ledger.
final gatewayPublishingProvider = Provider<void>((ref) {
  ref.read(gatewayPublisherProvider).schedule(ref.watch(financialSnapshotProvider));
});
