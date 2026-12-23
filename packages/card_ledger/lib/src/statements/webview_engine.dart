import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/json_util.dart';
import 'statement_engine.dart';

/// Runs the web app's statement parsers and pdf.js (bundled, offline) in a
/// hidden WebView. One request at a time is plenty: statements are read one
/// after another anyway.
class WebViewStatementEngine implements StatementEngine {
  WebViewStatementEngine({this.assetKey = 'packages/card_ledger/assets/statement/engine.html'});

  final String assetKey;

  /// The live engine's controller, so the UI can keep its (invisible) view in
  /// the widget tree while it works — iOS can throttle off-screen web views.
  static final ValueNotifier<WebViewController?> active = ValueNotifier(null);

  WebViewController? _controller;
  Completer<int>? _ready;
  final Map<int, Completer<JsonMap>> _pending = {};
  int _next = 1;

  Future<int> _start() {
    final existing = _ready;
    if (existing != null) return existing.future;
    final ready = _ready = Completer<int>();
    final c = WebViewController();
    _controller = c;
    () async {
      try {
        await c.setJavaScriptMode(JavaScriptMode.unrestricted);
        await c.addJavaScriptChannel('CardLedgerEngine', onMessageReceived: (m) => _onMessage(m.message));
        active.value = c;
        await c.loadFlutterAsset(assetKey);
      } catch (e) {
        if (!ready.isCompleted) ready.completeError(StatementEngineException('the statement reader could not start: $e'));
      }
    }();
    return ready.future.timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        _ready = null;
        throw const StatementEngineException('the statement reader did not start (timed out)');
      },
    );
  }

  void _onMessage(String raw) {
    JsonMap msg;
    try {
      msg = asMap(jsonDecode(raw));
    } catch (_) {
      return;
    }
    if (msg['ready'] == true) {
      final r = _ready;
      if (r == null || r.isCompleted) return;
      if (msg['ok'] == true) {
        r.complete(asInt(msg['version']) ?? 0);
      } else {
        r.completeError(StatementEngineException('the statement reader did not load: ${msg['error']}'));
      }
      return;
    }
    final id = asInt(msg['id']);
    final p = id == null ? null : _pending.remove(id);
    if (p == null) return;
    if (msg['ok'] == true) {
      p.complete(asMap(msg['result']));
    } else {
      p.completeError(StatementEngineException('${msg['error'] ?? 'the statement could not be read'}'));
    }
  }

  Future<JsonMap> _call(JsonMap req) async {
    await _start();
    final id = _next++;
    final done = Completer<JsonMap>();
    _pending[id] = done;
    try {
      // JSON is valid JavaScript, so the request goes in as a literal.
      await _controller!.runJavaScript('__cardLedgerRun($id, ${jsonEncode(req)});');
    } catch (e) {
      _pending.remove(id);
      throw StatementEngineException('the statement reader failed: $e');
    }
    return done.future.timeout(
      const Duration(minutes: 3),
      onTimeout: () {
        _pending.remove(id);
        throw const StatementEngineException('reading the statement took too long');
      },
    );
  }

  @override
  Future<int> parserVersion() => _start();

  @override
  Future<StatementRead> readGmail({
    String? b64,
    String? html,
    String? text,
    required List<String> passwords,
    required String bank,
    required String subject,
    required String date,
    required List<JsonMap> categories,
  }) async => StatementRead.fromJson(
    await _call({
      'kind': 'gmail',
      'b64': ?b64,
      'html': ?html,
      'text': ?text,
      'passwords': passwords,
      'bank': bank,
      'subject': subject,
      'date': date,
      'categories': categories,
    }),
  );

  @override
  Future<StatementRead> readUpload({
    required String b64,
    required String fileName,
    required List<String> passwords,
    required List<JsonMap> categories,
  }) async => StatementRead.fromJson(
    await _call({'kind': 'upload', 'b64': b64, 'fileName': fileName, 'passwords': passwords, 'categories': categories}),
  );

  @override
  void dispose() {
    for (final p in _pending.values) {
      if (!p.isCompleted) p.completeError(const StatementEngineException('the statement reader was closed'));
    }
    _pending.clear();
    if (active.value == _controller) active.value = null;
    _controller = null;
    _ready = null;
  }
}
