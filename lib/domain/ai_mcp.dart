/// The Model Context Protocol, spoken over the bounded queries.
///
/// This is the protocol only: which tools exist, what they take, and how one
/// JSON-RPC message becomes one answer. There is no socket here and no file.
/// That split is the point — a transport is a thing you have to run to test,
/// and a protocol is a thing you can test with a map.
///
/// Every tool is one of the five queries in [ai_queries], unchanged. Nothing
/// new is reachable through MCP that was not already reachable, and nothing
/// here can write: the dispatch takes a snapshot, not a repository.
///
/// On where this runs. The server built on this is a program on the user's own
/// machine reading a copy of the boxes pulled over a cable. It is deliberately
/// NOT a door in the app, for the reason `tool/cashi.dart` already gives about
/// debug receivers and deeplinks: a way into a live financial app outlives the
/// afternoon it was needed for. The phone still holds no INTERNET permission
/// and still listens on nothing.
library;

import 'package:cashi_flow/domain/ai_queries.dart';

/// What the server calls itself when a client asks.
const String kMcpServerName = 'cashi-flow';
const String kMcpServerVersion = '1.0.0';

/// Protocol revisions this speaks, newest first.
///
/// A client names the one it wants in `initialize`. If it asks for one of
/// these it gets it back; if it asks for anything else it is told the newest
/// here and may decide for itself whether to go on, which is what the spec
/// asks of a server rather than hanging up.
const List<String> kMcpProtocolVersions = [
  '2025-06-18',
  '2025-03-26',
  '2024-11-05',
];

/// One tool, as `tools/list` describes it.
class McpTool {
  const McpTool({
    required this.name,
    required this.title,
    required this.description,
    required this.inputSchema,
  });

  final String name;
  final String title;
  final String description;
  final Map<String, dynamic> inputSchema;

  Map<String, dynamic> toJson() => {
        'name': name,
        'title': title,
        'description': description,
        'inputSchema': inputSchema,
        // Every one of these only reads, and says so in the one field a
        // client is likely to check before letting a model call it unattended.
        'annotations': const {
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
      };
}

Map<String, dynamic> _object(
  Map<String, Map<String, dynamic>> properties, {
  List<String> required = const [],
}) =>
    {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': false,
    };

/// The tools this server offers: the five bounded queries, and nothing else.
///
/// The descriptions are written for a model that has never seen this app.
/// They say what the figure means, not only what the field is called, because
/// a card balance that reads as money held is the single most expensive
/// misreading available here.
List<McpTool> mcpTools() => [
      McpTool(
        name: 'get_account_balances',
        title: 'Account balances',
        description:
            'Every account with what it currently holds, plus totals for cash '
            'and bank, what is owed on cards, the sanctioned limit the user '
            'actually owns, and net worth. A credit card balance is the credit '
            'still available to spend, NOT money held, and card headroom is '
            'deliberately excluded from cash_and_bank.',
        inputSchema: _object({
          'include_holder_names': {
            'type': 'boolean',
            'description':
                'Whether to name the people whose cards the user rotates. '
                    'Defaults to true. When false the debt is still reported, '
                    'attributed to "someone else".',
          },
        }),
      ),
      McpTool(
        name: 'get_monthly_expenses',
        title: "One month's spending",
        description:
            'Spending, earning, the category breakdown, the biggest payees and '
            'any money-handling arrangements for one calendar month. Self '
            'transfers, credit card bill payments, money that only passed '
            'through and reconciliation entries are excluded from the totals, '
            'because none of them is money spent or earned.',
        inputSchema: _object({
          'month': {
            'type': 'string',
            'pattern': r'^\d{4}-\d{2}$',
            'description':
                'The month as YYYY-MM. Defaults to the month of as_of.',
          },
        }),
      ),
      McpTool(
        name: 'get_upcoming_emis',
        title: 'What is due next',
        description:
            'Loan instalments and credit card payment dates falling within the '
            'next so many days. Loan instalments are committed and are '
            'totalled; card figures are derived from the payments this app '
            'recorded, not read off a bank statement, and are reported '
            'separately for that reason.',
        inputSchema: _object({
          'within_days': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 365,
            'description': 'How far ahead to look. Defaults to 30.',
          },
          'include_holder_names': {
            'type': 'boolean',
            'description': 'See get_account_balances. Defaults to true.',
          },
        }),
      ),
      McpTool(
        name: 'get_credit_card_dues',
        title: 'What the cards owe',
        description:
            'Every credit card with its limit, what is owed, the credit left '
            'and the share of the limit in use, plus one entry per sanctioned '
            'limit that more than one card draws on, and what each person is '
            'owed in total. A card held by somebody else carries the user\'s '
            'debt but not the user\'s limit.',
        inputSchema: _object({
          'include_holder_names': {
            'type': 'boolean',
            'description': 'See get_account_balances. Defaults to true.',
          },
        }),
      ),
      McpTool(
        name: 'search_transactions',
        title: 'Find transactions',
        description:
            'Transactions matching a narrow filter, newest first, a page at a '
            'time. Always returns total_matching and has_more, so a partial '
            'page is never mistaken for the whole ledger. Each row carries '
            'counts_as_spending: adding up the amount column without it will '
            'double-count card payments and self transfers.',
        inputSchema: _object({
          'from': {
            'type': 'string',
            'description': 'ISO date or date-time. Inclusive.',
          },
          'to': {
            'type': 'string',
            'description': 'ISO date or date-time. Exclusive.',
          },
          'category_id': {'type': 'string'},
          'account_id': {'type': 'string'},
          'type': {
            'type': 'string',
            'enum': ['Expense', 'Income', 'Transfer', 'Adjustment'],
          },
          'limit': {
            'type': 'integer',
            'minimum': 1,
            'maximum': kRowCeiling,
            'description':
                'Rows to return, at most $kRowCeiling. Defaults to '
                    '$kDefaultRowLimit.',
          },
          'offset': {
            'type': 'integer',
            'minimum': 0,
            'description': 'Rows to skip, for the next page.',
          },
        }),
      ),
    ];

/// JSON-RPC error codes this uses.
const int kParseError = -32700;
const int kInvalidRequest = -32600;
const int kMethodNotFound = -32601;
const int kInvalidParams = -32602;

/// Handles one incoming JSON-RPC message.
///
/// Returns the reply, or null when the message was a notification — which has
/// no id and must be answered with silence, not with an empty result.
Map<String, dynamic>? handleMcpMessage(
  Map<String, dynamic> message, {
  required FinancialSnapshot Function() snapshot,
}) {
  final id = message['id'];
  final method = message['method'];
  final isNotification = id == null;

  if (method is! String) {
    return isNotification
        ? null
        : _error(id, kInvalidRequest, 'A request must name a method.');
  }

  // Notifications are one-way by definition. 'notifications/initialized'
  // arrives on every connection and an answer to it is a protocol error.
  if (isNotification) return null;

  switch (method) {
    case 'initialize':
      return _result(id, _initialize(message['params']));
    case 'ping':
      return _result(id, const <String, dynamic>{});
    case 'tools/list':
      return _result(id, {
        'tools': [for (final tool in mcpTools()) tool.toJson()],
      });
    case 'tools/call':
      return _callTool(id, message['params'], snapshot);
    default:
      return _error(id, kMethodNotFound, 'Unknown method: $method');
  }
}

Map<String, dynamic> _initialize(Object? params) {
  final asked = params is Map ? params['protocolVersion'] : null;
  final version = kMcpProtocolVersions.contains(asked)
      ? asked as String
      : kMcpProtocolVersions.first;
  return {
    'protocolVersion': version,
    'capabilities': {
      // Tools only. No resources, no prompts, no sampling: nothing here needs
      // the client to hand anything back, and a capability advertised but not
      // meant is a bug waiting on somebody else's roadmap.
      'tools': {'listChanged': false},
    },
    'serverInfo': {
      'name': kMcpServerName,
      'title': 'Cashi Flow',
      'version': kMcpServerVersion,
    },
    'instructions':
        'Read-only access to one person\'s personal finances. All amounts are '
            'in INR. Figures are derived from the payments the app recorded, '
            'not from bank statements. A credit card balance is credit still '
            'available, not money held. Self transfers, card bill payments and '
            'money that only passed through are excluded from spending totals '
            'but still move balances.',
  };
}

Map<String, dynamic> _callTool(
  Object? id,
  Object? params,
  FinancialSnapshot Function() snapshot,
) {
  if (params is! Map) {
    return _error(id, kInvalidParams, 'tools/call needs params.');
  }
  final name = params['name'];
  if (name is! String) {
    return _error(id, kInvalidParams, 'tools/call needs a tool name.');
  }
  final args = params['arguments'] is Map
      ? (params['arguments'] as Map).cast<String, dynamic>()
      : const <String, dynamic>{};

  try {
    final answer = runMcpTool(name, args, snapshot());
    if (answer == null) {
      return _error(id, kMethodNotFound, 'Unknown tool: $name');
    }
    return _result(id, _toolResult(answer));
  } catch (e) {
    // A tool that fails reports it in the result, not as a protocol error:
    // the model is meant to see what went wrong and try something else.
    return _result(id, {
      'content': [
        {'type': 'text', 'text': 'That query could not be answered: $e'}
      ],
      'isError': true,
    });
  }
}

/// The answer, in the two shapes a client may want it.
///
/// `content` is the text every client understands; `structuredContent` is the
/// same data as JSON for the ones that parse it. They are generated from one
/// object so they cannot disagree.
Map<String, dynamic> _toolResult(Map<String, dynamic> answer) => {
      'content': [
        {'type': 'text', 'text': _pretty(answer)}
      ],
      'structuredContent': answer,
      'isError': false,
    };

/// Runs one tool by name, or returns null when there is no such tool.
///
/// Public so the transport can be tested without the protocol, and the
/// protocol without the transport.
Map<String, dynamic>? runMcpTool(
  String name,
  Map<String, dynamic> args,
  FinancialSnapshot snapshot,
) {
  final names = AiNamePolicy(
    includeHolderNames: _bool(args['include_holder_names'], or: true),
  );

  switch (name) {
    case 'get_account_balances':
      return getAccountBalances(snapshot, names: names).toJson();
    case 'get_monthly_expenses':
      return getMonthlyExpenses(
        snapshot,
        _month(args['month']) ?? snapshot.asOf,
      ).toJson();
    case 'get_upcoming_emis':
      return getUpcomingEmis(
        snapshot,
        withinDays: _int(args['within_days'], or: 30),
        names: names,
      ).toJson();
    case 'get_credit_card_dues':
      return getCreditCardDues(snapshot, names: names).toJson();
    case 'search_transactions':
      return searchTransactions(
        snapshot,
        from: _date(args['from']),
        to: _date(args['to']),
        categoryId: _string(args['category_id']),
        accountId: _string(args['account_id']),
        type: _string(args['type']),
        limit: _int(args['limit'], or: 0),
        offset: _int(args['offset'], or: 0),
      ).toJson();
    default:
      return null;
  }
}

Map<String, dynamic> _result(Object? id, Map<String, dynamic> result) =>
    {'jsonrpc': '2.0', 'id': id, 'result': result};

Map<String, dynamic> _error(Object? id, int code, String message) => {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': message},
    };

String _pretty(Object? value) {
  final buffer = StringBuffer();
  _write(buffer, value, 0);
  return buffer.toString();
}

/// Writes JSON with two-space indents.
///
/// Hand-rolled rather than reaching for JsonEncoder so this library stays free
/// of dart:convert and therefore free of anything that could read a file.
void _write(StringBuffer out, Object? value, int depth) {
  final pad = '  ' * depth;
  final inner = '  ' * (depth + 1);
  if (value is Map) {
    if (value.isEmpty) {
      out.write('{}');
      return;
    }
    out.write('{\n');
    var first = true;
    for (final entry in value.entries) {
      if (!first) out.write(',\n');
      first = false;
      out.write('$inner${_string0(entry.key.toString())}: ');
      _write(out, entry.value, depth + 1);
    }
    out.write('\n$pad}');
  } else if (value is List) {
    if (value.isEmpty) {
      out.write('[]');
      return;
    }
    out.write('[\n');
    var first = true;
    for (final item in value) {
      if (!first) out.write(',\n');
      first = false;
      out.write(inner);
      _write(out, item, depth + 1);
    }
    out.write('\n$pad]');
  } else if (value is String) {
    out.write(_string0(value));
  } else if (value == null) {
    out.write('null');
  } else {
    out.write('$value');
  }
}

String _string0(String value) {
  final escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t');
  return '"$escaped"';
}

bool _bool(Object? value, {required bool or}) =>
    value is bool ? value : or;

int _int(Object? value, {required int or}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? or;
  return or;
}

String? _string(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

DateTime? _date(Object? value) {
  final text = _string(value);
  if (text == null) return null;
  return DateTime.tryParse(text);
}

/// "2026-12" as the first instant of that month.
DateTime? _month(Object? value) {
  final text = _string(value);
  if (text == null) return null;
  final match = RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(text);
  if (match == null) return DateTime.tryParse(text);
  final month = int.parse(match[2]!);
  if (month < 1 || month > 12) return null;
  return DateTime(int.parse(match[1]!), month);
}
