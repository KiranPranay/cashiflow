import '../core/json_util.dart';

/// What reading one statement produced. The engine only reads; deciding which
/// card it belongs to and what to replace is the sync's job.
class StatementRead {
  StatementRead({
    this.needPassword = false,
    this.noPdf = false,
    this.dues = const {},
    this.txns = const [],
    this.key = '',
    this.name = '',
    this.network = '',
    this.reader = '',
    this.lines = const [],
    this.bank = '',
    this.stmtDate,
    this.readSpends,
  });

  factory StatementRead.fromJson(JsonMap j) => StatementRead(
    needPassword: j['needPassword'] == true,
    noPdf: j['noPdf'] == true,
    dues: asMap(j['dues']),
    txns: (j['txns'] is List ? j['txns'] as List : const []).whereType<Map>().map(asMap).toList(),
    key: asStr(j['key']) ?? '',
    name: asStr(j['name']) ?? '',
    network: asStr(j['network']) ?? '',
    reader: asStr(j['reader']) ?? '',
    lines: (j['lines'] is List ? j['lines'] as List : const []).map((e) => '$e').toList(),
    bank: asStr(j['bank']) ?? '',
    stmtDate: asStr(j['stmtDate']),
    readSpends: j['readSpends'],
  );

  /// The PDF is locked and none of the saved passwords opened it.
  final bool needPassword;

  /// Read from the email body (no PDF attached, OneCard-style).
  final bool noPdf;

  /// The parser's dues: totalDue, minDue, dueDate, from, to, summary,
  /// creditLimit, cashbackCap, cashbackEarned, points, pointsTotal, spends,
  /// spendsSrc, fees (any may be null).
  final JsonMap dues;

  /// Rows: date, amount, desc, cashback, kind (and categoryId from some readers).
  final List<JsonMap> txns;

  /// Card-number key: usually the last four digits, else `bank:<Bank>`.
  final String key;

  /// Card product name from the email subject (or the PDF), when it has one.
  final String name;

  /// Card network read from the statement, '' when not known.
  final String network;

  /// Which reader handled the rows (diagnostics).
  final String reader;

  /// The statement's text, row by row (diagnostics).
  final List<String> lines;

  /// Uploads only: the bank and statement date found in the PDF.
  final String bank;
  final String? stmtDate;
  final Object? readSpends;
}

/// Reads statements. The app's implementation runs the web app's own parsers
/// and pdf.js in a hidden WebView ([WebViewStatementEngine]); tests use a fake.
abstract class StatementEngine {
  /// The parser version the engine carries (the web app's PARSER_VERSION).
  Future<int> parserVersion();

  /// A statement fetched from Gmail: a PDF ([b64]) or an email body ([html]/[text]).
  Future<StatementRead> readGmail({
    String? b64,
    String? html,
    String? text,
    required List<String> passwords,
    required String bank,
    required String subject,
    required String date,
    required List<JsonMap> categories,
  });

  /// A PDF picked from Files.
  Future<StatementRead> readUpload({
    required String b64,
    required String fileName,
    required List<String> passwords,
    required List<JsonMap> categories,
  });

  void dispose();
}

class StatementEngineException implements Exception {
  const StatementEngineException(this.message);
  final String message;
  @override
  String toString() => message;
}
