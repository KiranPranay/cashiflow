import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/json_util.dart';

/// A statement email the Apps Script endpoint knows about (metadata only).
class StatementEmail {
  const StatementEmail({required this.gid, required this.date, this.subject = '', this.bank = '', this.name = '', this.hasPdf = false});
  factory StatementEmail.fromJson(JsonMap j) => StatementEmail(
    gid: asStr(j['gid']) ?? '',
    date: asStr(j['date']) ?? '',
    subject: asStr(j['subject']) ?? '',
    bank: asStr(j['bank']) ?? '',
    name: asStr(j['name']) ?? '',
    hasPdf: j['hasPdf'] == true,
  );

  /// Gmail message id.
  final String gid;

  /// Email date, `yyyy-mm-dd`.
  final String date;
  final String subject;
  final String bank;
  final String name;
  final bool hasPdf;
}

/// One statement's content: a PDF as base64, or (no PDF) the email body.
class StatementPayload {
  const StatementPayload({this.b64, this.html, this.text, this.noPdf = false});
  final String? b64;
  final String? html;
  final String? text;
  final bool noPdf;
}

/// The user's Gmail Apps Script web app (gmail-sync/Code.gs in the web app):
///   `?token=…&statements=1&days=N` → `{ok, statements:[…]}`
///   `?token=…&pdf=<gid>`           → `{ok, b64}` or `{ok, noPdf, html, text}`
abstract class StatementEndpoint {
  Future<List<StatementEmail>> listStatements({required String url, required String token, required int days});
  Future<StatementPayload> fetchStatement({required String url, required String token, required String gid});
}

class StatementEndpointException implements Exception {
  const StatementEndpointException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Over HTTPS with dart:io (Apps Script answers with a redirect to
/// googleusercontent.com, which is followed).
class HttpStatementEndpoint implements StatementEndpoint {
  HttpStatementEndpoint({HttpClient? client, this.timeout = const Duration(seconds: 120)})
    : _client = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 30));

  final HttpClient _client;
  final Duration timeout;

  Uri _uri(String url, Map<String, String> params) {
    final base = Uri.parse(url.trim());
    return base.replace(queryParameters: {...base.queryParameters, ...params});
  }

  @override
  Future<List<StatementEmail>> listStatements({required String url, required String token, required int days}) async {
    final data = await _json(_uri(url, {'token': token, 'statements': '1', 'days': '$days'}), what: 'list');
    if (data['ok'] != true) throw StatementEndpointException('${data['error'] ?? 'endpoint returned an error'}');
    final list = data['statements'];
    return (list is List ? list : const []).whereType<Map>().map((m) => StatementEmail.fromJson(asMap(m))).toList();
  }

  @override
  Future<StatementPayload> fetchStatement({required String url, required String token, required String gid}) async {
    final data = await _json(_uri(url, {'token': token, 'pdf': gid}), what: 'statement');
    if (data['ok'] != true) throw StatementEndpointException('${data['error'] ?? 'could not fetch the statement'}');
    final b64 = asStr(data['b64']);
    if (b64 != null && b64.isNotEmpty) return StatementPayload(b64: b64);
    return StatementPayload(noPdf: true, html: asStr(data['html']) ?? '', text: asStr(data['text']) ?? '');
  }

  /// GET and parse JSON; one retry after a short pause (Apps Script has
  /// occasional cold-start failures).
  Future<JsonMap> _json(Uri u, {required String what, int tries = 2}) async {
    Object? lastErr;
    for (var attempt = 1; attempt <= tries; attempt++) {
      int status = 0;
      String text;
      try {
        final req = await _client.getUrl(u).timeout(timeout);
        req.followRedirects = true;
        req.maxRedirects = 8;
        final res = await req.close().timeout(timeout);
        status = res.statusCode;
        text = await res.transform(utf8.decoder).join().timeout(timeout);
      } catch (e) {
        lastErr = StatementEndpointException(
          e is TimeoutException ? 'the endpoint did not answer in time' : 'could not reach the endpoint ($e)',
        );
        if (attempt < tries) await Future<void>.delayed(const Duration(milliseconds: 800));
        continue;
      }
      final t = text.trim();
      if (t.isNotEmpty && (t.startsWith('{') || t.startsWith('['))) {
        try {
          final v = jsonDecode(t);
          if (v is Map) return asMap(v);
          lastErr = const StatementEndpointException('the endpoint replied with JSON that is not an object');
        } catch (e) {
          lastErr = StatementEndpointException('the endpoint replied with broken JSON ($e)');
        }
      } else {
        lastErr = StatementEndpointException(describeBadReply(status, t, what));
      }
      if (attempt < tries) await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    throw lastErr ?? const StatementEndpointException('request failed');
  }
}

/// Says what a non-JSON reply means and what to do (the web app's wording).
String describeBadReply(int status, String text, String what) {
  final t = text.trim();
  final forPdf = what == 'statement';
  if (t.isEmpty) return 'the endpoint replied with nothing (HTTP $status)';
  final head = t.length > 2000 ? t.substring(0, 2000) : t;
  final isHtml =
      RegExp(r'^\s*<(?:!doctype|html|\?xml)', caseSensitive: false).hasMatch(t) ||
      RegExp(r'<html[\s>]', caseSensitive: false).hasMatch(head);
  if (!isHtml) {
    final snippet = t.replaceAll(RegExp(r'\s+'), ' ');
    return "the endpoint replied with something that isn't JSON (HTTP $status) — ${snippet.length > 90 ? snippet.substring(0, 90) : snippet}";
  }
  if (RegExp(r'accounts\.google\.com|ServiceLogin|sign in to continue', caseSensitive: false).hasMatch(head)) {
    return 'Google asked for a sign-in instead of returning data — re-deploy the Apps Script with “Who has access: Anyone”';
  }
  final advice = forPdf
      ? 'The PDF is probably too large for the endpoint to send, or the script timed out — sync again, and if it keeps failing download that statement from Gmail and read it from Files instead.'
      : 'The web app may need re-deploying, or its URL may be out of date.';
  return 'Google returned an error page instead of ${forPdf ? 'the statement PDF' : 'the statement list'} (HTTP $status). $advice';
}
