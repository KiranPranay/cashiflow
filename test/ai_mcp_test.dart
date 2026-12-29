import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/ai_mcp.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// The protocol, tested without a socket.
///
/// Splitting the protocol from the transport is what makes this possible: a
/// message in, a message out, no process to start and no port to wait for.
void main() {
  final asOf = DateTime(2026, 12, 29);

  final snapshot = FinancialSnapshot(
    accounts: [
      AccountModel(
        id: 'hdfc',
        name: 'HDFC Savings',
        type: 'Bank',
        balance: 0,
        openingBalance: 50000,
      ),
      AccountModel(
        id: 'nithin',
        name: 'Amazon Pay ICICI',
        type: 'Credit',
        balance: 0,
        creditLimit: 32740,
        openingBalance: 0,
        heldBy: 'Nithin',
        dueDay: 30,
      ),
    ],
    transactions: [
      TransactionModel(
        id: 'groceries',
        amount: 2000,
        timestamp: DateTime(2026, 12, 5),
        title: 'SWIGGY 50100123456789',
        type: 'Expense',
        accountId: 'hdfc',
        categoryId: 'food',
        referenceNumber: 'UTRX987654321',
        rawNotificationText: 'Avl Bal Rs.48,000 OTP 884312',
      ),
      TransactionModel(
        id: 'november',
        amount: 3000,
        timestamp: DateTime(2026, 11, 15),
        title: 'Older',
        type: 'Expense',
        accountId: 'hdfc',
        categoryId: 'food',
      ),
    ],
    categories: [CategoryModel(id: 'food', name: 'Food', type: 'Expense')],
    loans: [
      LoanModel(
        id: 'car',
        name: 'Car loan',
        lender: 'Kotak',
        principal: 500000,
        annualInterestRate: 11,
        emiAmount: 10871,
        tenureMonths: 60,
        startDate: DateTime(2026, 1, 5),
      )
    ],
    asOf: asOf,
  );

  FinancialSnapshot read() => snapshot;

  Map<String, dynamic>? send(Map<String, dynamic> message) =>
      handleMcpMessage(message, snapshot: read);

  Map<String, dynamic> call(String tool, [Map<String, dynamic>? args]) {
    final reply = send({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': args ?? const <String, dynamic>{}},
    })!;
    return reply['result'] as Map<String, dynamic>;
  }

  Map<String, dynamic> structured(String tool, [Map<String, dynamic>? args]) =>
      call(tool, args)['structuredContent'] as Map<String, dynamic>;

  group('the handshake', () {
    test('it answers initialize with a version it actually speaks', () {
      final result = send({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-03-26'},
      })!['result'] as Map;
      expect(result['protocolVersion'], '2025-03-26');
      expect((result['serverInfo'] as Map)['name'], kMcpServerName);
    });

    test('an unknown version is answered with the newest, not refused', () {
      final result = send({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '1999-01-01'},
      })!['result'] as Map;
      expect(result['protocolVersion'], kMcpProtocolVersions.first);
    });

    test('it declares only what it has', () {
      final result = send({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'})!
          ['result'] as Map;
      final capabilities = result['capabilities'] as Map;
      expect(capabilities.keys, ['tools']);
      expect(capabilities.containsKey('resources'), isFalse);
      expect(capabilities.containsKey('prompts'), isFalse);
    });

    test('the instructions warn about the one thing a model misreads', () {
      final result = send({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize'})!
          ['result'] as Map;
      expect(result['instructions'], contains('not money held'));
      expect(result['instructions'], contains('INR'));
    });

    test('a notification is answered with silence, not an empty result', () {
      expect(send({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
          isNull);
      expect(send({'jsonrpc': '2.0', 'method': 'notifications/cancelled'}),
          isNull);
    });

    test('ping is answered', () {
      expect(send({'jsonrpc': '2.0', 'id': 9, 'method': 'ping'})!['result'],
          isEmpty);
    });

    test('an unknown method is a method-not-found, with the id echoed', () {
      final reply = send({'jsonrpc': '2.0', 'id': 7, 'method': 'resources/list'})!;
      expect(reply['id'], 7);
      expect((reply['error'] as Map)['code'], kMethodNotFound);
    });
  });

  group('the tool list', () {
    test('it offers the five queries and nothing more', () {
      final tools = (send({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'})!
              ['result'] as Map)['tools'] as List;
      expect(tools.map((t) => (t as Map)['name']).toList(), kAiQueryNames);
    });

    test('every tool says outright that it only reads', () {
      for (final tool in mcpTools()) {
        final annotations = tool.toJson()['annotations'] as Map;
        expect(annotations['readOnlyHint'], true, reason: tool.name);
        expect(annotations['destructiveHint'], false, reason: tool.name);
      }
    });

    test('every tool has a schema that refuses what it does not know', () {
      for (final tool in mcpTools()) {
        expect(tool.inputSchema['type'], 'object', reason: tool.name);
        expect(tool.inputSchema['additionalProperties'], false,
            reason: tool.name);
      }
    });

    test('the search tool states its ceiling in the schema, not only in code',
        () {
      final search = mcpTools().firstWhere((t) => t.name == 'search_transactions');
      final limit = (search.inputSchema['properties'] as Map)['limit'] as Map;
      expect(limit['maximum'], kRowCeiling);
    });

    test('descriptions explain the figures a model would otherwise misread',
        () {
      final byName = {for (final t in mcpTools()) t.name: t.description};
      expect(byName['get_account_balances'], contains('NOT money held'));
      expect(byName['get_monthly_expenses'], contains('excluded from the totals'));
      expect(byName['search_transactions'], contains('counts_as_spending'));
      expect(byName['get_credit_card_dues'], contains('not the user\'s limit'));
    });
  });

  group('calling a tool', () {
    test('the answer comes back as text and as data, saying the same thing',
        () {
      final result = call('get_account_balances');
      expect(result['isError'], false);
      final text = ((result['content'] as List).single as Map)['text'] as String;
      final data = result['structuredContent'] as Map;
      expect(text, contains('cash_and_bank'));
      expect((data['totals'] as Map)['cash_and_bank'], 45000);
      // 50000 - 2000 - 3000
    });

    test('a month can be asked for by name', () {
      expect(structured('get_monthly_expenses', {'month': '2026-11'})['spent'],
          3000);
      expect(structured('get_monthly_expenses', {'month': '2026-12'})['spent'],
          2000);
    });

    test('a month with no argument means the month of as_of', () {
      expect(structured('get_monthly_expenses')['month'], '2026-12');
    });

    test('a nonsense month is refused rather than guessed at', () {
      // Month 13 is nobody's December.
      final data = structured('get_monthly_expenses', {'month': '2026-13'});
      expect(data['month'], '2026-12');
    });

    test('the window argument is honoured', () {
      expect(structured('get_upcoming_emis', {'within_days': 1})['within_days'],
          1);
      final cards =
          structured('get_upcoming_emis', {'within_days': 1})['card_payments_due']
              as List;
      expect(cards, hasLength(1));
    });

    test('a limit above the ceiling is cut, not honoured', () {
      final data = structured('search_transactions', {'limit': 99999});
      expect(data['limit'], kRowCeiling);
    });

    test('paging reports what it left behind', () {
      final data = structured('search_transactions', {'limit': 1});
      expect(data['total_matching'], 2);
      expect(data['returned'], 1);
      expect(data['has_more'], true);
    });

    test('a date filter arrives as a date', () {
      final data = structured('search_transactions', {
        'from': '2026-12-01',
        'to': '2027-01-01',
      });
      expect(data['total_matching'], 1);
    });

    test('names of other people can be withheld through the protocol too', () {
      final data = structured(
          'get_credit_card_dues', {'include_holder_names': false});
      final card = (data['cards'] as List).single as Map;
      // Numbered, not bare: four debts all reading "someone else" cannot be
      // told apart, and telling them apart is the point of the figure.
      expect(card['held_by'], startsWith('someone else'));
      expect(card['held_by'], isNot('Nithin'));
      expect(card['owed'], 32740);
    });

    test('an unknown tool is an error, not an empty answer', () {
      final reply = send({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'erase_everything', 'arguments': {}},
      })!;
      expect((reply['error'] as Map)['code'], kMethodNotFound);
    });

    test('a call with no name is bad params, not a crash', () {
      final reply = send({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'arguments': {}},
      })!;
      expect((reply['error'] as Map)['code'], kInvalidParams);
    });

    test('a call with no params at all is bad params', () {
      final reply =
          send({'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call'})!;
      expect((reply['error'] as Map)['code'], kInvalidParams);
    });

    test('arguments of the wrong type fall back rather than throwing', () {
      // A model will send "30" for an integer sooner or later.
      expect(structured('get_upcoming_emis', {'within_days': '7'})['within_days'],
          7);
      expect(
          structured('get_upcoming_emis', {'within_days': 'soon'})['within_days'],
          30);
      expect(structured('search_transactions', {'from': 'whenever'})['filters'],
          containsPair('from', null));
    });
  });

  group('what the protocol must not carry', () {
    test('no answer holds a secret, a reference or notification text', () {
      for (final tool in kAiQueryNames) {
        final data = structured(tool, const {'limit': kRowCeiling});
        expect(keysIn(data).intersection(kNeverExported), isEmpty,
            reason: tool);
        final text = ((call(tool)['content'] as List).single as Map)['text']
            as String;
        expect(text, isNot(contains('UTRX987654321')), reason: tool);
        expect(text, isNot(contains('Avl Bal')), reason: tool);
        expect(text, isNot(contains('884312')), reason: tool);
      }
    });

    test('an account number in a payment title is masked here too', () {
      final rows = structured('search_transactions')['transactions'] as List;
      final row = (rows.first as Map);
      expect(row['title'], 'SWIGGY ••••6789');
      expect(row.containsKey('referenceNumber'), isFalse);
      expect(row.containsKey('rawNotificationText'), isFalse);
    });

    test('no free-text value anywhere holds a long digit run', () {
      for (final tool in kAiQueryNames) {
        for (final value in freeTextIn(structured(tool))) {
          expect(RegExp(r'\d{6,}').hasMatch(value), isFalse,
              reason: '$tool: $value');
        }
      }
    });
  });

  group('read-only, and provably so', () {
    test('asking everything changes nothing', () {
      final before = [
        for (final tx in snapshot.transactions) '${tx.id}:${tx.amount}'
      ];
      for (final tool in kAiQueryNames) {
        call(tool);
      }
      expect([
        for (final tx in snapshot.transactions) '${tx.id}:${tx.amount}'
      ], before);
    });

    test('the protocol library has nothing to write with', () {
      final source = File('lib/domain/ai_mcp.dart').readAsStringSync();
      // Imports, not mentions: the doc comments name dart:convert to explain
      // why the JSON here is hand-rolled, and a grep that cannot tell those
      // apart is a grep that fails for the wrong reason.
      final imports = source
          .split('\n')
          .where((line) => line.trimLeft().startsWith('import '))
          .toList();
      expect(imports, hasLength(1));
      expect(imports.single, contains('ai_queries.dart'));
      for (final forbidden in ['Hive', 'Repository', '.put(', '.delete(']) {
        expect(source, isNot(contains(forbidden)), reason: forbidden);
      }
    });

    test('the server never binds to anything but loopback by default', () {
      final source = File('tool/mcp_server.dart').readAsStringSync();
      expect(source, contains("_option(args, '--host') ?? '127.0.0.1'"));
      // And it says so out loud when told otherwise.
      expect(source, contains('WARNING: bound to'));
    });

    test('the http transport refuses a request without a token', () {
      final source = File('tool/mcp_server.dart').readAsStringSync();
      // The check must come before the body is read, so an unauthenticated
      // caller never gets its JSON parsed.
      final authAt = source.indexOf('_tokenMatches(auth, secret)');
      final bodyAt = source.indexOf('await utf8.decoder.bind(request).join()');
      expect(authAt, greaterThan(0));
      expect(bodyAt, greaterThan(authAt));
    });

    test('the token is compared without leaking where it stopped matching',
        () {
      final source = File('tool/mcp_server.dart').readAsStringSync();
      expect(source, contains('difference |='));
      expect(source, contains('Random.secure()'));
    });

    test('the app itself still listens on nothing', () {
      // The app reaches out to Drive now, so it holds INTERNET. That is a
      // different thing from accepting a connection, and this is the half that
      // has not changed: the MCP server is a program on this machine, never a
      // door in the app. A socket the app listens on would outlive the
      // afternoon it was opened for.
      final lib = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));
      for (final file in lib) {
        final source = file.readAsStringSync();
        expect(source, isNot(contains('HttpServer')), reason: file.path);
        expect(source, isNot(contains('ServerSocket')), reason: file.path);
      }
    });
  });
}
