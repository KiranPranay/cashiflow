import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/ai_access.dart';
import 'package:cashi_flow/domain/ai_gateway.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// What another app on this phone is handed, and what it can never be handed.
///
/// The provider that serves these answers is Kotlin and cannot be unit-tested
/// here, so the tests at the bottom read its source instead. That is worth
/// doing rather than skipping: the guarantees this design rests on — never
/// opens Hive, never writes, never reaches the network — are all properties of
/// what the file does not contain.
void main() {
  final asOf = DateTime(2026, 12, 29, 10, 30);

  AccountModel bank() => AccountModel(
        id: 'hdfc',
        name: 'HDFC Savings',
        type: 'Bank',
        balance: 0,
        openingBalance: 50000,
      );

  AccountModel savings() => AccountModel(
        id: 'kotak',
        name: 'Kotak Savings',
        type: 'Bank',
        balance: 0,
        openingBalance: 20000,
      );

  AccountModel borrowed() => AccountModel(
        id: 'nithin-card',
        name: 'Amazon Pay ICICI',
        type: 'Credit',
        balance: 0,
        creditLimit: 50000,
        openingBalance: 10000,
        heldBy: 'Nithin',
        statementDay: 12,
        dueDay: 30,
      );

  final categories = [
    CategoryModel(id: 'food', name: 'Food', type: 'Expense'),
    CategoryModel(id: 'salary', name: 'Salary', type: 'Income'),
  ];

  TransactionModel tx(
    String id, {
    required String type,
    required double amount,
    required String account,
    String? to,
    String? category,
    DateTime? on,
    String title = 'Payment',
  }) =>
      TransactionModel(
        id: id,
        amount: amount,
        timestamp: on ?? DateTime(2026, 12, 5),
        title: title,
        type: type,
        accountId: account,
        categoryId: category,
        destinationAccountId: to,
        status: 'success',
      );

  final transactions = [
    tx('groceries',
        type: 'Expense',
        amount: 2000,
        account: 'hdfc',
        category: 'food',
        on: DateTime(2026, 12, 5)),
    tx('pay',
        type: 'Income',
        amount: 60000,
        account: 'hdfc',
        category: 'salary',
        on: DateTime(2026, 12, 1)),
    // The row that proves a transfer says both ends.
    tx('moved',
        type: 'Transfer',
        amount: 5000,
        account: 'hdfc',
        to: 'kotak',
        on: DateTime(2026, 12, 7)),
    // Last month, so the month buckets are not all one month.
    tx('older',
        type: 'Expense',
        amount: 900,
        account: 'hdfc',
        category: 'food',
        on: DateTime(2026, 11, 14)),
  ];

  final loan = LoanModel(
    id: 'car',
    name: 'Car loan',
    lender: 'Kotak',
    principal: 500000,
    annualInterestRate: 11,
    emiAmount: 10871,
    tenureMonths: 60,
    startDate: DateTime(2026, 1, 5),
  );

  FinancialSnapshot snapshot() => FinancialSnapshot(
        accounts: [bank(), savings(), borrowed()],
        transactions: transactions,
        categories: categories,
        loans: [loan],
        asOf: asOf,
      );

  Map<String, dynamic> bundle({AiNamePolicy names = AiNamePolicy.anonymous}) =>
      buildGatewayAnswers(snapshot(), names: names, generatedAt: asOf);

  group('the file says what it is', () {
    test('it carries a version, a currency and both timestamps', () {
      final file = bundle();
      expect(file['schema_version'], kGatewaySchemaVersion);
      expect(file['currency'], kCurrency);
      expect(file['as_of'], asOf.toIso8601String());
      expect(file['generated_at'], asOf.toIso8601String());
      expect(file['source'], contains('this phone'));
    });

    test('every query named in the catalogue has an answer behind it', () {
      final answers = bundle()['answers'] as Map<String, dynamic>;
      expect(answers.keys.toSet(), kAiQueryNames.toSet());
    });

    test('the catalogue it publishes is the one the tools declare', () {
      final tools = (bundle()['tools'] as List)
          .map((t) => (t as Map)['name'] as String)
          .toList();
      expect(tools, kAiQueryNames);
    });

    test('every answer inside says which query it answers', () {
      final answers = bundle()['answers'] as Map<String, dynamic>;
      expect((answers['get_account_balances'] as Map)['query'],
          'get_account_balances');
      expect((answers['get_credit_card_dues'] as Map)['query'],
          'get_credit_card_dues');
      final months = answers['get_monthly_expenses'] as Map<String, dynamic>;
      for (final month in months.values) {
        expect((month as Map)['query'], 'get_monthly_expenses');
        expect(month['as_of'], asOf.toIso8601String());
      }
    });
  });

  group('what is held, and how much', () {
    test('a year of months, newest first, keyed by year and month', () {
      final file = bundle();
      final held = (file['months_held'] as List).cast<String>();
      expect(held.length, kGatewayMonths);
      expect(held.first, '2026-12');
      expect(held[1], '2026-11');
      expect(held.last, '2026-01');
      expect((file['answers'] as Map)['get_monthly_expenses'],
          isA<Map<String, dynamic>>());
    });

    test('each month asked for is the month answered', () {
      final months = (bundle()['answers'] as Map)['get_monthly_expenses']
          as Map<String, dynamic>;
      // December holds the 2000 of groceries; November holds the 900.
      expect((months['2026-12'] as Map)['spent'], 2000);
      expect((months['2026-11'] as Map)['spent'], 900);
      expect((months['2026-10'] as Map)['spent'], 0);
    });

    test('one answer per published horizon, and no others', () {
      final emis =
          (bundle()['answers'] as Map)['get_upcoming_emis'] as Map<String, dynamic>;
      expect(emis.keys.toSet(), kEmiHorizons.map((d) => '$d').toSet());
      for (final days in kEmiHorizons) {
        expect((emis['$days'] as Map)['within_days'], days);
      }
    });

    test('a horizon between two published ones rounds outwards', () {
      // Never inwards: an answer that left out something due would be worse
      // than one that mentions something further off than was asked.
      expect(horizonFor(1), 7);
      expect(horizonFor(7), 7);
      expect(horizonFor(8), 30);
      expect(horizonFor(30), 30);
      expect(horizonFor(45), 90);
      expect(horizonFor(90), 90);
    });

    test('asking past the last horizon gets the last one, not nothing', () {
      expect(horizonFor(3650), kEmiHorizons.last);
    });

    test('the transactions held say how many, and whether they are all', () {
      final search =
          (bundle()['answers'] as Map)['search_transactions'] as Map<String, dynamic>;
      expect(search['rows_held'], 4);
      expect(search['source_total'], 4);
      expect(search['truncated'], isFalse);
      expect((search['transactions'] as List).length, 4);
    });

    test('a transfer row names both ends, so an account filter can be exact',
        () {
      final rows = ((bundle()['answers'] as Map)['search_transactions']
          as Map)['transactions'] as List;
      final moved = rows.firstWhere((r) => (r as Map)['id'] == 'moved') as Map;
      expect(moved['account_id'], 'hdfc');
      expect(moved['to_account_id'], 'kotak');
      // Without this the Kotlin filter would see money leave and never arrive.
      expect(moved['to_account'], 'Kotak Savings');
    });

    test('a row that is not a transfer has no other end', () {
      final rows = ((bundle()['answers'] as Map)['search_transactions']
          as Map)['transactions'] as List;
      final groceries =
          rows.firstWhere((r) => (r as Map)['id'] == 'groceries') as Map;
      expect(groceries['to_account_id'], isNull);
      expect(groceries['to_account'], isNull);
    });
  });

  group('a grant is what decides', () {
    const package = 'com.example.assistant';

    AppGrant allowed(Set<String> tools) => AppGrant(
          package: package,
          label: 'Assistant',
          state: AccessState.allowed,
          tools: tools,
        );

    test('nothing is readable without one', () {
      const pending = AppGrant(
          package: package, label: 'Assistant', state: AccessState.pending);
      for (final tool in kGrantableTools) {
        expect(pending.allows(tool), isFalse);
      }
    });

    test('a refusal is a refusal for every query', () {
      const denied = AppGrant(
          package: package, label: 'Assistant', state: AccessState.denied);
      for (final tool in kGrantableTools) {
        expect(denied.allows(tool), isFalse);
      }
    });

    test('allowing one query does not allow the rest', () {
      final grant = allowed({'get_account_balances'});
      expect(grant.allows('get_account_balances'), isTrue);
      expect(grant.allows('search_transactions'), isFalse);
      expect(grant.allows('get_credit_card_dues'), isFalse);
    });

    test('an allowed app with nothing chosen reads nothing', () {
      // Taking away the last query has to mean the same as refusing, or the
      // screen would be lying about what it just did.
      expect(allowed(const <String>{}).allows('get_account_balances'), isFalse);
    });

    test('a query that does not exist cannot be granted', () {
      // Everything arriving from Android has been through a string map. This
      // is the one place a tool name becomes trustworthy.
      expect(toolsFrom(['get_account_balances', 'drop_everything']),
          {'get_account_balances'});
      expect(toolsFrom('get_account_balances'), isEmpty);
      expect(toolsFrom(null), isEmpty);
      expect(toolsFrom([1, true, null]), isEmpty);
      expect(allowed({'drop_everything'}).allows('drop_everything'), isFalse);
    });

    test('a grant written and read back is the same grant', () {
      final grant = AppGrant(
        package: package,
        label: 'Assistant',
        state: AccessState.allowed,
        tools: {'get_account_balances', 'get_credit_card_dues'},
        decidedAt: asOf,
        lastReadAt: asOf,
        reads: 4,
      );
      final back = AppGrant.fromJson(grant.toJson());
      expect(back.package, grant.package);
      expect(back.state, grant.state);
      expect(back.tools, grant.tools);
      expect(back.reads, 4);
      expect(back.allows('get_account_balances'), isTrue);
    });

    test('a grant with a state nobody recognises reads nothing', () {
      final back = AppGrant.fromJson({
        'package': package,
        'label': 'Assistant',
        'state': 'allowed_probably',
        'tools': kGrantableTools,
      });
      expect(back.state, AccessState.pending);
      expect(back.allows('get_account_balances'), isFalse);
    });

    test('tools are listed in one order, so a grant reads the same twice', () {
      expect(sortedTools({'search_transactions', 'get_account_balances'}),
          ['get_account_balances', 'search_transactions']);
    });

    test('what a refused app is told holds no figure and no account', () {
      final refusal = refusalFor('com.example.nosy', 'get_account_balances');
      expect(refusal, contains('com.example.nosy'));
      expect(refusal, contains('App access'));
      // It says what to do. It does not say what exists.
      expect(refusal, isNot(contains('HDFC')));
      expect(RegExp(r'\d').hasMatch(refusal), isFalse);
    });
  });

  group('what the gateway must never carry', () {
    test('no answer holds a key the export has banned', () {
      final keys = keysIn(bundle(names: AiNamePolicy.named));
      for (final banned in kNeverExported) {
        expect(keys, isNot(contains(banned)),
            reason: 'the gateway carried $banned');
      }
    });

    test('no free-text value holds a long run of digits', () {
      final texts = freeTextIn(bundle(names: AiNamePolicy.named));
      for (final text in texts) {
        expect(RegExp(r'\d{6,}').hasMatch(text), isFalse,
            reason: 'a free-text value carried a digit run: $text');
      }
    });

    test('a card number in a payment title is masked here too', () {
      final noisy = FinancialSnapshot(
        accounts: [bank()],
        transactions: [
          tx('noisy',
              type: 'Expense',
              amount: 100,
              account: 'hdfc',
              category: 'food',
              title: 'Sent to 4532015112830366 ref 9988776655'),
        ],
        categories: categories,
        loans: const [],
        asOf: asOf,
      );
      final rows = ((buildGatewayAnswers(noisy,
                  names: AiNamePolicy.named, generatedAt: asOf)['answers']
              as Map)['search_transactions'] as Map)['transactions'] as List;
      final title = (rows.single as Map)['title'] as String;
      expect(title, isNot(contains('4532015112830366')));
      expect(title, isNot(contains('9988776655')));
      expect(RegExp(r'\d{6,}').hasMatch(title), isFalse);
    });

    test('a name can be withheld from other apps without losing the debt', () {
      final named = bundle(names: AiNamePolicy.named);
      final hidden = bundle(names: AiNamePolicy.anonymous);
      expect(stringsIn(named).any((s) => s.contains('Nithin')), isTrue);
      expect(stringsIn(hidden).any((s) => s.contains('Nithin')), isFalse);
      // The figure is reported either way. Only the name was in question.
      final owed = (tool) =>
          ((tool['answers'] as Map)['get_credit_card_dues'] as Map)['owed_total'];
      expect(owed(hidden), owed(named));
    });
  });

  group('the door opens inwards only', () {
    final provider = File(
        'android/app/src/main/kotlin/com/weberq/cashiflow/FinanceProvider.kt');
    final store = File(
        'android/app/src/main/kotlin/com/weberq/cashiflow/AccessStore.kt');
    final manifest = File('android/app/src/main/AndroidManifest.xml');

    test('the provider never opens a box', () {
      // The Dart isolate already holds the lock on these files. A second reader
      // on a binder thread is how a ledger gets corrupted, so the provider
      // reads a file the app wrote and nothing else.
      //
      // Checked against what the file imports and calls, not what it mentions:
      // the class comment says "Hive" several times, explaining why none of
      // this touches it, and a test that failed on the explanation would be
      // read as noise and turned off.
      final source = provider.readAsStringSync();
      for (final line in source.split('\n')) {
        if (!line.trimLeft().startsWith('import ')) continue;
        expect(line.toLowerCase(), isNot(contains('hive')),
            reason: 'the provider imports Hive: $line');
      }
      expect(source, isNot(contains('Hive.')));
      expect(source, isNot(contains('openBox')));
      expect(source, isNot(contains('app_flutter')));
      // It reads one file, and that file is the one the app writes.
      expect(source, contains('ai_gateway/answers.json'));
    });

    test('the provider refuses to write, rather than choosing not to', () {
      final source = provider.readAsStringSync();
      for (final method in ['insert', 'update', 'delete']) {
        final at = source.indexOf('override fun $method');
        expect(at, greaterThan(-1), reason: '$method was not found at all');
        final body =
            source.substring(at, (at + 400).clamp(at, source.length));
        expect(body, contains('UnsupportedOperationException'),
            reason: '$method does something other than throw');
      }
    });

    test('nothing in the provider or the store reaches the network', () {
      for (final file in [provider, store]) {
        final source = file.readAsStringSync();
        for (final forbidden in [
          'HttpURLConnection',
          'java.net',
          'OkHttp',
          'Socket',
          'URL(',
        ]) {
          expect(source, isNot(contains(forbidden)),
              reason: '${file.path} mentions $forbidden');
        }
      }
    });

    test('an app must hold our permission before it can even ask', () {
      final xml = manifest.readAsStringSync();
      expect(xml, contains('com.weberq.cashiflow.permission.READ_FINANCES'));
      expect(xml, contains('android:readPermission='));
      // A per-URI grant would let an allowed app pass its access to one the
      // user never saw.
      expect(xml, contains('android:grantUriPermissions="false"'));
    });

    test('the provider checks the store, not only the permission', () {
      final source = provider.readAsStringSync();
      expect(source, contains('AccessStore.allows'));
      expect(source, contains('SecurityException'));
      // Identity comes from Android, never from anything the caller sent.
      expect(source, contains('callingPackage'));
    });

    test('a refused app cannot nag its way back in front of the user', () {
      expect(store.readAsStringSync(), contains('"denied"'));
    });

    test('the app asks for exactly two permissions, and no more', () {
      // The app reaches the network now, for one thing: backing up to the
      // user's own Drive. This test is what stops that one exception becoming
      // a habit — a third permission has to be argued for here before it can
      // ship, which is the point of pinning the whole list rather than
      // checking for the absence of a particular name.
      final xml = manifest.readAsStringSync();
      final permissions = RegExp(r'<uses-permission[^>]*android:name="([^"]+)"')
          .allMatches(xml)
          .map((m) => m.group(1))
          .toList();
      expect(permissions, [
        'dev.taracore.permission.BIND_INFERENCE',
        'android.permission.INTERNET',
      ]);
    });

    test('only the backup reaches the network, and only to Drive', () {
      // Where the one network permission may be used. Everything else — the
      // queries, the masking, the gateway, the provider — is local, and a
      // second thing quietly learning to phone home is exactly what this
      // catches.
      final allowed = {
        'lib/data/services/drive_backup_service.dart',
      };
      final offenders = <String>[];
      for (final file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (allowed.contains(file.path)) continue;
        final source = file.readAsStringSync();
        for (final network in [
          'package:http/',
          'HttpClient(',
          'googleapis/',
          'google_sign_in',
        ]) {
          if (source.contains(network)) {
            offenders.add('${file.path} uses $network');
          }
        }
      }
      expect(offenders, isEmpty);
    });

    test('the Drive scope is the narrow one', () {
      // driveFileScope: only files this app created. Full 'drive' would let it
      // read everything the user owns, and would put publishing behind a
      // Google security assessment.
      final source =
          File('lib/data/services/drive_backup_service.dart').readAsStringSync();
      expect(source, contains('DriveApi.driveFileScope'));
      expect(source, isNot(contains('DriveApi.driveScope')));
      expect(source, isNot(contains('driveReadonlyScope')));
    });

    test('no account, client id or key is written into the app', () {
      // It ships to whoever installs it: the account is whichever the user
      // picks, and the client id arrives at build time.
      final source =
          File('lib/data/services/drive_backup_service.dart').readAsStringSync();
      expect(source, contains('String.fromEnvironment'));
      // A real client id, not the word: the comment above the constant shows
      // the build flag, and a test that failed on its own documentation would
      // be turned off rather than fixed.
      expect(RegExp(r'[0-9]{6,}-[a-z0-9]+\.apps\.googleusercontent\.com')
          .hasMatch(source), isFalse,
          reason: 'a client id is written into the source');
      expect(RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')
          .hasMatch(source), isFalse,
          reason: 'an account is written into the source');
    });
  });
}
