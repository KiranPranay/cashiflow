/// Cashi Flow as an MCP server.
///
/// Serves the five bounded queries to any Model Context Protocol client, so an
/// assistant can ask "what do I owe" and get this app's own answer rather than
/// a figure retyped from a screenshot.
///
/// It runs HERE, on this machine, against the working copy `cashi.dart pull`
/// leaves in `.devicedata`. It is not a door in the app, for the reason
/// `cashi.dart` already gives: a debug receiver or a deeplink is a way into a
/// live financial app that outlives the afternoon it was needed for. The phone
/// holds no INTERNET permission, listens on nothing, and does not learn to.
///
/// Two transports, because clients differ:
///
///   stdio    The default. The client starts this process and talks over its
///            pipes. Nothing is listening anywhere; there is no port and no
///            token to leak. Claude Desktop and most local clients use this.
///
///   http     A JSON-RPC endpoint, bound to 127.0.0.1 unless told otherwise,
///            bearer token always required. ChatGPT's custom connectors only
///            accept a remote HTTPS URL, so this is the half they need — the
///            other half being a tunnel, which is yours to run and yours to
///            decide about. See the warning that --host prints.
///
/// Usage:
///   dart run tool/mcp_server.dart                      stdio
///   dart run tool/mcp_server.dart --http               127.0.0.1:7777
///   dart run tool/mcp_server.dart --http --port 8080
///   dart run tool/mcp_server.dart --http --token s3cret
///   dart run tool/mcp_server.dart --probe              check it answers
///
/// The data is whatever the last pull left. Run `cashi.dart pull
/// --keep-running` first, and again whenever you want it current; this server
/// re-reads the boxes on every call, so a fresh pull is picked up without a
/// restart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:hive/hive.dart';

import 'package:cashi_flow/domain/ai_mcp.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';

/// Where `cashi.dart pull` leaves the working copy.
Directory get _work => Directory('.devicedata');

const int _defaultPort = 7777;

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_usage);
    return;
  }
  if (!_work.existsSync()) {
    stderr.writeln(
      'No working copy in ${_work.path}. Run:\n'
      '  dart run tool/cashi.dart pull --keep-running',
    );
    exit(69);
  }

  final reader = _Ledger();
  await reader.load();

  if (args.contains('--probe')) {
    await _probe(reader);
    return;
  }
  if (args.contains('--http')) {
    await _serveHttp(
      reader,
      port: int.tryParse(_option(args, '--port') ?? '') ?? _defaultPort,
      host: _option(args, '--host') ?? '127.0.0.1',
      token: _option(args, '--token'),
    );
    return;
  }
  await _serveStdio(reader);
}

// ------------------------------------------------------------------ reading

/// The boxes, read fresh for each request.
///
/// Re-read rather than cached because the point of this is to answer about the
/// money as it is, and a server holding December's figures into January is
/// worse than one that is briefly slow. A pull between two questions is picked
/// up by the second of them.
class _Ledger {
  bool _ready = false;

  Future<void> load() async {
    if (_ready) return;
    Hive.init(_work.path);
    if (!Hive.isAdapterRegistered(0)) {
      Hive
        ..registerAdapter(TransactionModelAdapter())
        ..registerAdapter(AccountModelAdapter())
        ..registerAdapter(CategoryModelAdapter())
        ..registerAdapter(UserSettingsModelAdapter())
        ..registerAdapter(LoanModelAdapter());
    }
    _ready = true;
  }

  /// Everything, as at now.
  ///
  /// Opened read-only-by-convention: nothing in this file writes, and the
  /// query layer has nothing to write with.
  Future<FinancialSnapshot> snapshot() async {
    await load();
    final transactions = await Hive.openBox<TransactionModel>('transactions_v2');
    final accounts = await Hive.openBox<AccountModel>('accounts');
    final categories = await Hive.openBox<CategoryModel>('categories');
    final loans = await Hive.openBox<LoanModel>('loans');
    return FinancialSnapshot(
      accounts: accounts.values.toList(),
      transactions: transactions.values.toList(),
      categories: categories.values.toList(),
      loans: loans.values.toList(),
      asOf: DateTime.now(),
    );
  }
}

// ------------------------------------------------------------------- stdio

/// Newline-delimited JSON-RPC over stdin and stdout.
///
/// Nothing is written to stdout but replies: a stray print on this stream is a
/// parse error at the other end, which is why every message in this file goes
/// to stderr instead.
Future<void> _serveStdio(_Ledger ledger) async {
  stderr.writeln('$kMcpServerName $kMcpServerVersion on stdio, '
      'reading ${_work.path}');

  final snapshot = await ledger.snapshot();
  var cached = snapshot;
  var cachedAt = DateTime.now();

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final text = line.trim();
    if (text.isEmpty) continue;

    Map<String, dynamic> message;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) throw const FormatException('not an object');
      message = decoded.cast<String, dynamic>();
    } catch (e) {
      stdout.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': kParseError, 'message': 'Could not parse: $e'},
      }));
      continue;
    }

    // Re-read when the copy has had time to change under us.
    if (DateTime.now().difference(cachedAt) > const Duration(seconds: 5)) {
      cached = await ledger.snapshot();
      cachedAt = DateTime.now();
    }

    final reply = handleMcpMessage(message, snapshot: () => cached);
    if (reply != null) stdout.writeln(jsonEncode(reply));
  }
}

// -------------------------------------------------------------------- http

Future<void> _serveHttp(
  _Ledger ledger, {
  required int port,
  required String host,
  String? token,
}) async {
  final secret = token ?? _newToken();
  final loopback = host == '127.0.0.1' || host == 'localhost' || host == '::1';

  final server = await HttpServer.bind(host, port);
  stderr
    ..writeln('$kMcpServerName $kMcpServerVersion on http://$host:$port')
    ..writeln('Authorization: Bearer $secret')
    ..writeln('Reading ${_work.path}');

  if (!loopback) {
    stderr.writeln(
      '\nWARNING: bound to $host, not loopback. Anything that can reach this '
      'port and has the token above can read the whole ledger. There is no '
      'TLS here, so the token crosses the network in clear unless something '
      'in front of it provides HTTPS.\n',
    );
  } else {
    stderr.writeln(
      '\nBound to loopback, so only this machine can reach it. A client that '
      'needs a public HTTPS URL — ChatGPT\'s custom connectors do — needs a '
      'tunnel in front of this. Run that yourself and read what it exposes '
      'before you do.\n',
    );
  }

  await for (final request in server) {
    try {
      await _handleHttp(request, ledger, secret);
    } catch (e) {
      stderr.writeln('Request failed: $e');
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {
        // The client went away mid-reply. Nothing to do and nothing to log.
      }
    }
  }
}

Future<void> _handleHttp(
  HttpRequest request,
  _Ledger ledger,
  String secret,
) async {
  final response = request.response;
  response.headers.set('Access-Control-Allow-Origin', '*');
  response.headers.set('Access-Control-Allow-Headers',
      'Content-Type, Authorization, Mcp-Session-Id, Mcp-Protocol-Version');
  response.headers.set('Access-Control-Allow-Methods', 'POST, OPTIONS');

  if (request.method == 'OPTIONS') {
    response.statusCode = HttpStatus.noContent;
    await response.close();
    return;
  }

  // The token is checked before the body is read, so an unauthenticated
  // caller never gets as far as having its JSON parsed.
  final auth = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
  if (!_tokenMatches(auth, secret)) {
    response.statusCode = HttpStatus.unauthorized;
    response.headers.set(
        HttpHeaders.wwwAuthenticateHeader, 'Bearer realm="$kMcpServerName"');
    response.write(jsonEncode({
      'jsonrpc': '2.0',
      'id': null,
      'error': {'code': kInvalidRequest, 'message': 'Bearer token required.'},
    }));
    await response.close();
    return;
  }

  if (request.method != 'POST') {
    response.statusCode = HttpStatus.methodNotAllowed;
    await response.close();
    return;
  }

  final body = await utf8.decoder.bind(request).join();
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (e) {
    response
      ..statusCode = HttpStatus.badRequest
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': kParseError, 'message': 'Could not parse: $e'},
      }));
    await response.close();
    return;
  }

  final snapshot = await ledger.snapshot();
  FinancialSnapshot read() => snapshot;

  // A batch is a list; a single call is an object. Both are legal JSON-RPC.
  final replies = <Map<String, dynamic>>[];
  if (decoded is List) {
    for (final item in decoded) {
      if (item is! Map) continue;
      final reply =
          handleMcpMessage(item.cast<String, dynamic>(), snapshot: read);
      if (reply != null) replies.add(reply);
    }
  } else if (decoded is Map) {
    final reply =
        handleMcpMessage(decoded.cast<String, dynamic>(), snapshot: read);
    if (reply != null) replies.add(reply);
  }

  // Every message was a notification: the spec wants 202 and no body.
  if (replies.isEmpty) {
    response.statusCode = HttpStatus.accepted;
    await response.close();
    return;
  }

  response
    ..statusCode = HttpStatus.ok
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(decoded is List ? replies : replies.single));
  await response.close();
}

/// Compares the bearer token without giving away where it stopped matching.
///
/// A plain `==` on a secret leaks its prefix to anyone who can time the
/// answer. The ledger behind this is somebody's whole financial life, so the
/// few lines are worth it.
bool _tokenMatches(String header, String secret) {
  const prefix = 'Bearer ';
  if (!header.startsWith(prefix)) return false;
  final given = header.substring(prefix.length).trim();
  if (given.length != secret.length) return false;
  var difference = 0;
  for (var i = 0; i < secret.length; i++) {
    difference |= given.codeUnitAt(i) ^ secret.codeUnitAt(i);
  }
  return difference == 0;
}

/// A token worth having: 160 bits from the platform's secure generator.
String _newToken() {
  final random = Random.secure();
  const alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  return List.generate(32, (_) => alphabet[random.nextInt(alphabet.length)])
      .join();
}

// ------------------------------------------------------------------- probe

/// Asks the server everything, over the protocol, and prints what came back.
///
/// Here because "is it working" should not require wiring up a client first,
/// and because the answer to it is the thing worth checking: the figures.
Future<void> _probe(_Ledger ledger) async {
  final snapshot = await ledger.snapshot();
  FinancialSnapshot read() => snapshot;

  void ask(String label, Map<String, dynamic> message) {
    final reply = handleMcpMessage(message, snapshot: read);
    stdout.writeln('--- $label');
    if (reply == null) {
      stdout.writeln('(notification, no reply — correct)');
      return;
    }
    final error = reply['error'];
    if (error != null) {
      stdout.writeln('ERROR $error');
      return;
    }
    final result = reply['result'] as Map<String, dynamic>;
    final structured = result['structuredContent'];
    stdout.writeln(_summarise(structured ?? result));
  }

  stdout.writeln('Ledger: ${snapshot.transactions.length} transactions, '
      '${snapshot.accounts.length} accounts, ${snapshot.loans.length} loans\n');

  ask('initialize', {
    'jsonrpc': '2.0',
    'id': 1,
    'method': 'initialize',
    'params': {'protocolVersion': kMcpProtocolVersions.first},
  });
  ask('tools/list', {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'});
  for (final name in kAiQueryNames) {
    ask('tools/call $name', {
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {'name': name, 'arguments': const <String, dynamic>{}},
    });
  }
  ask('tools/call nonsense', {
    'jsonrpc': '2.0',
    'id': 4,
    'method': 'tools/call',
    'params': {'name': 'drop_everything', 'arguments': const <String, dynamic>{}},
  });
}

/// One line per interesting figure, rather than pages of JSON.
String _summarise(Object? value) {
  if (value is! Map) return '$value';
  final out = <String>[];
  for (final entry in value.entries) {
    final v = entry.value;
    if (v is List) {
      out.add('  ${entry.key}: ${v.length} rows');
    } else if (v is Map) {
      if (entry.key == 'totals') {
        for (final total in v.entries) {
          out.add('  ${total.key} = ${total.value}');
        }
      } else {
        out.add('  ${entry.key}: {${v.keys.length} fields}');
      }
    } else if (v is num || v is bool) {
      out.add('  ${entry.key} = $v');
    }
  }
  return out.isEmpty ? '  (nothing to summarise)' : out.join('\n');
}

String? _option(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i < 0 || i + 1 >= args.length) return null;
  return args[i + 1];
}

const String _usage = '''
Cashi Flow as an MCP server. Reads the working copy in .devicedata.

  dart run tool/mcp_server.dart                  stdio (no port, no token)
  dart run tool/mcp_server.dart --http           127.0.0.1:$_defaultPort
  dart run tool/mcp_server.dart --probe          ask it everything, print it

  --port N        port for --http
  --host H        interface for --http; anything but loopback prints a warning
  --token T       bearer token for --http; one is generated if omitted

Get the data first, and again whenever you want it current:
  dart run tool/cashi.dart pull --keep-running
''';
