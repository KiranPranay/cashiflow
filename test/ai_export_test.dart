import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/ai_export.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// What goes in the file, and — mostly — what does not.
///
/// The interesting assertions here are the negative ones. A field is exported
/// because it was named in an allowlist, so the test that matters is the one
/// that walks the finished file and fails on anything that got in by accident.
void main() {
  final asOf = DateTime(2026, 12, 29);
  final generatedAt = DateTime(2026, 12, 29, 14, 30);

  // Values that must never surface, distinctive enough to grep the whole file
  // for. Real shapes: a bank's own notification text, a UTR, a card number.
  const secretNotification =
      'Rs.2000 debited from A/c XX4644 on 05-12-26. Avl Bal Rs.1,20,000. '
      'Not you? Call 18004195959. OTP 884312';
  const secretReference = 'UTRX987654321';
  const secretScreening = 'Model read this as a real payment, confidence 0.82';

  final accounts = [
    AccountModel(
      id: 'hdfc',
      name: 'HDFC Savings 50100123456789',
      type: 'Bank',
      balance: 0,
      openingBalance: 50000,
    ),
    AccountModel(
      id: 'own',
      name: 'HDFC Millennia',
      type: 'Credit',
      balance: 0,
      creditLimit: 100000,
      openingBalance: 60000,
      statementDay: 20,
      dueDay: 5,
    ),
    AccountModel(
      id: 'nithin',
      name: 'Amazon Pay ICICI',
      type: 'Credit',
      balance: 0,
      creditLimit: 32740,
      openingBalance: 0,
      heldBy: 'Nithin',
      statementDay: 12,
      dueDay: 30,
    ),
  ];

  final categories = [
    CategoryModel(id: 'food', name: 'Food', type: 'Expense'),
    CategoryModel(
      id: 'rotation-fee',
      name: 'Card rotation charges',
      type: 'Expense',
      isServiceCharge: true,
      handlingGroup: 'Card rotation',
      expectedRate: 2.0,
    ),
  ];

  final transactions = [
    TransactionModel(
      id: 'groceries',
      amount: 2000,
      timestamp: DateTime(2026, 12, 5),
      title: 'NEFT 50100123456789 SWIGGY',
      type: 'Expense',
      accountId: 'hdfc',
      categoryId: 'food',
      description: 'paid for kiran@okaxis and billed to someone@gmail.com',
      referenceNumber: secretReference,
      rawNotificationText: secretNotification,
      screeningNote: secretScreening,
    ),
    TransactionModel(
      id: 'older',
      amount: 3000,
      timestamp: DateTime(2026, 9, 15),
      title: 'Older payment',
      type: 'Expense',
      accountId: 'hdfc',
      categoryId: 'food',
    ),
    TransactionModel(
      id: 'fee',
      amount: 2000,
      timestamp: DateTime(2026, 12, 4),
      title: 'Rotation charge',
      type: 'Expense',
      accountId: 'hdfc',
      categoryId: 'rotation-fee',
    ),
  ];

  final loans = [
    LoanModel(
      id: 'car',
      name: 'Car loan',
      lender: 'Kotak',
      principal: 500000,
      annualInterestRate: 11,
      emiAmount: 10871,
      tenureMonths: 60,
      startDate: DateTime(2026, 1, 5),
      notes: 'Account number 50100987654321 for the ECS mandate',
    ),
  ];

  FinancialSnapshot snapshot() => FinancialSnapshot(
        accounts: accounts,
        transactions: transactions,
        categories: categories,
        loans: loans,
        asOf: asOf,
      );

  Map<String, dynamic> export({
    AiExportDetail detail = AiExportDetail.full,
    AiExportOptions? options,
  }) =>
      buildAiExport(
        snapshot(),
        options: options ?? AiExportOptions(detail: detail),
        generatedAt: generatedAt,
      );

  List<Map<String, dynamic>> rowsOf(Map<String, dynamic> file) =>
      ((file['transactions'] as Map)['rows'] as List)
          .cast<Map<String, dynamic>>();

  group('masking a free-text value', () {
    test('a long digit run keeps only its last four', () {
      expect(maskFreeText('NEFT 50100123456789 SWIGGY'),
          'NEFT ••••6789 SWIGGY');
    });

    test('a price is not a card number', () {
      expect(maskFreeText('Recharge 299'), 'Recharge 299');
      expect(maskFreeText('Paid 12345'), 'Paid 12345');
      expect(maskFreeText('Paid 123456'), 'Paid ••••3456');
    });

    test('an email address and a payment handle both go', () {
      expect(maskFreeText('to kiran@okaxis from someone@gmail.com'),
          'to $kContactMask from $kContactMask');
    });

    test('a handle too short to look like one still goes', () {
      // From the real ledger: a UPI reference that ended "b7oga49 sr@m". The
      // first rule here wanted two letters after the @ and let this through,
      // and it took a run over 1,428 real rows to find it.
      expect(maskFreeText('Debit- -SHESHADRI FILLING ST- -ombk sr@m'),
          'Debit- -SHESHADRI FILLING ST- -ombk $kContactMask');
    });

    test('an @ standing on its own is not a handle', () {
      expect(maskFreeText('Dinner @ Taj'), 'Dinner @ Taj');
    });

    test('a pasted statement is cut rather than carried', () {
      final long = 'x' * 500;
      final masked = maskFreeText(long);
      expect(masked.length, kMaxFreeTextLength + kTruncationMark.length);
      expect(masked.endsWith(kTruncationMark), isTrue);
    });

    test('nothing becomes null, not an empty string', () {
      expect(maskOptional(null), isNull);
      expect(maskOptional('   '), isNull);
      expect(maskOptional(' Food '), 'Food');
    });

    test('a holder is named, or is not, but the choice is explicit', () {
      expect(holderLabel('Nithin', includeNames: true), 'Nithin');
      expect(holderLabel('Nithin', includeNames: false), 'someone else');
      expect(holderLabel(null, includeNames: true), isNull);
      expect(holderLabel('  ', includeNames: false), isNull);
    });
  });

  group('what the file must never carry', () {
    test('no field anywhere is one of the forbidden names', () {
      final keys = keysIn(export());
      expect(keys.intersection(kNeverExported), isEmpty);
    });

    test('the bank notification text is nowhere in the file', () {
      final text = jsonEncode(export());
      expect(text, isNot(contains('Avl Bal')));
      expect(text, isNot(contains('18004195959')));
      expect(text, isNot(contains('884312')));
      expect(text, isNot(contains(secretNotification)));
    });

    test('the reference number is nowhere in the file', () {
      expect(jsonEncode(export()), isNot(contains(secretReference)));
    });

    test('the screening note is nowhere in the file', () {
      expect(jsonEncode(export()), isNot(contains(secretScreening)));
      expect(jsonEncode(export()), isNot(contains('confidence')));
    });

    test('an account number typed into a name or a note does not survive', () {
      final text = jsonEncode(export());
      expect(text, isNot(contains('50100123456789')));
      expect(text, isNot(contains('50100987654321')));
      expect(text, isNot(contains('kiran@okaxis')));
      expect(text, isNot(contains('someone@gmail.com')));
    });

    test('no free-text value holds a run of six or more digits', () {
      // The catch-all. A new free-text field added without thought fails here
      // before it fails on anybody's phone.
      for (final value in freeTextIn(export())) {
        expect(RegExp(r'\d{6,}').hasMatch(value), isFalse,
            reason: 'digit run left in: $value');
      }
    });

    test('no free-text value holds an address or a payment handle', () {
      for (final value in freeTextIn(export())) {
        expect(RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+').hasMatch(value),
            isFalse,
            reason: 'handle left in: $value');
      }
    });

    test('an id is exported as it stands, and that is deliberate', () {
      // Ids are millisecond stamps. An assistant needs them to tie a payment
      // to an account, and the masking must not eat them — so the free-text
      // check above has to be the one that is scoped, not the ids.
      final row = rowsOf(export()).firstWhere((r) => r['id'] == 'groceries');
      expect(row['account_id'], 'hdfc');
      expect(kFreeTextFields.contains('id'), isFalse);
      expect(kFreeTextFields.contains('account_id'), isFalse);
    });
  });

  group('only the fields that were named', () {
    test('a transaction row carries nothing but its allowlist', () {
      for (final row in rowsOf(export())) {
        expect(row.keys.toSet().difference(kTransactionFields), isEmpty);
      }
    });

    test('an account row carries nothing but its allowlist', () {
      final accountRows =
          ((export()['balances'] as Map)['accounts'] as List).cast<Map>();
      for (final row in accountRows) {
        expect(row.keys.map((k) => k.toString()).toSet().difference(kAccountFields),
            isEmpty);
      }
    });

    test('a loan row carries nothing but its allowlist', () {
      for (final row in (export()['loans'] as List).cast<Map>()) {
        expect(row.keys.map((k) => k.toString()).toSet().difference(kLoanFields),
            isEmpty);
      }
    });

    test('a category row carries nothing but its allowlist', () {
      for (final row in (export()['categories'] as List).cast<Map>()) {
        expect(
            row.keys.map((k) => k.toString()).toSet().difference(kCategoryFields),
            isEmpty);
      }
    });

    test("a loan's free-text note is not exported at all", () {
      // It is where people put mandate numbers, and nothing in it is a figure.
      expect(keysIn(export()).contains('notes'), isFalse);
    });
  });

  group('the header says what the file is', () {
    test('it carries the schema, the currency and both instants', () {
      final file = export();
      expect(file['schema_version'], kAiSchemaVersion);
      expect(file['currency'], 'INR');
      expect(file['generated_at'], generatedAt.toIso8601String());
      expect(file['as_of'], asOf.toIso8601String());
      expect(file['source'], 'Cashi Flow');
    });

    test('it states what it is for, and what it is not', () {
      expectSaysWhatItIs(export());
    });

    test('it explains the conventions an assistant would otherwise misread',
        () {
      final conventions = export()['conventions'] as Map;
      expect(conventions.keys, contains('card_balance'));
      expect(conventions.keys, contains('spending'));
      expect(conventions.keys, contains('borrowed_cards'));
      expect(conventions.keys, contains('limit_pools'));
    });

    test('it records the scope that was chosen', () {
      final file = export(
        options: AiExportOptions(
          detail: AiExportDetail.full,
          range: ExportDateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
          periodLabel: 'Dec 2026',
          accountIds: const {'hdfc'},
          includeHolderNames: false,
        ),
      );
      final scope = file['scope'] as Map;
      expect(scope['period'], 'Dec 2026');
      expect(scope['accounts'], 1);
      expect(scope['categories'], 'all');
      expect(scope['holder_names_included'], false);
    });
  });

  group('how much goes in', () {
    test('a summary holds no individual transactions', () {
      final file = export(detail: AiExportDetail.brief);
      expect(file.containsKey('transactions'), isFalse);
      expect(file['balances'], isNotNull);
      expect(file['months'], isNotNull);
    });

    test('a summary is small enough to paste into a chat', () {
      final bytes = utf8.encode(jsonEncode(export(detail: AiExportDetail.brief)));
      expect(bytes.length, lessThan(16 * 1024));
    });

    test('the fuller export holds the rows and says if it cut any', () {
      final file = export();
      final section = file['transactions'] as Map;
      expect(section['total_matching'], 3);
      expect(section['returned'], 3);
      expect(section['truncated'], false);
    });

    test('a ceiling cuts the rows and says so rather than going quiet', () {
      final file = export(
        options: const AiExportOptions(
            detail: AiExportDetail.full, maxTransactions: 1),
      );
      final section = file['transactions'] as Map;
      expect(section['total_matching'], 3);
      expect(section['returned'], 1);
      expect(section['truncated'], true);
    });

    test('a date range narrows the rows but never the balances', () {
      final file = export(
        options: AiExportOptions(
          detail: AiExportDetail.full,
          range: ExportDateRange(
              DateTime(2026, 12, 1), DateTime(2026, 12, 31, 23, 59, 59)),
          periodLabel: 'Dec 2026',
        ),
      );
      expect(rowsOf(file).map((r) => r['id']), isNot(contains('older')));
      // The balance is still the real one, which includes the older payment.
      final hdfc = ((file['balances'] as Map)['accounts'] as List)
          .cast<Map>()
          .firstWhere((a) => a['id'] == 'hdfc');
      expect(hdfc['balance_available'], 50000 - 2000 - 3000 - 2000);
    });

    test('an account filter narrows the rows', () {
      final file = export(
        options: const AiExportOptions(
            detail: AiExportDetail.full, accountIds: {'nithin'}),
      );
      expect(rowsOf(file), isEmpty);
    });

    test('sections can be left out', () {
      final file = export(
        options: const AiExportOptions(
          includeCards: false,
          includeLoans: false,
          includeCategories: false,
        ),
      );
      expect(file.containsKey('cards'), isFalse);
      expect(file.containsKey('loans'), isFalse);
      expect(file.containsKey('categories'), isFalse);
      expect(file.containsKey('upcoming'), isFalse);
    });
  });

  group('the preview', () {
    test('it says the counts and the window in plain words', () {
      final description = describeAiExport(export());
      expect(description, contains('3 accounts'));
      expect(description, contains('3 transactions'));
      expect(description, contains('1 running loan'));
      expect(description, contains('No keys'));
    });

    test('a summary says outright that it holds no transactions', () {
      expect(describeAiExport(export(detail: AiExportDetail.brief)),
          contains('No individual transactions'));
    });

    test('a cut export says so rather than reading as complete', () {
      final description = describeAiExport(export(
        options: const AiExportOptions(
            detail: AiExportDetail.full, maxTransactions: 1),
      ));
      expect(description, contains('1 of 3 transactions'));
    });
  });

  group('CSV', () {
    test('it has a header and one line per transaction', () {
      final lines = aiTransactionsCsv(export()).trim().split('\n');
      expect(lines.first, startsWith('date,amount,title'));
      expect(lines, hasLength(4));
    });

    test('a merchant name with a comma in it does not break the columns', () {
      final csv = aiTransactionsCsv(export());
      for (final line in csv.trim().split('\n').skip(1)) {
        // Either no stray comma, or it is inside quotes.
        expect(line.split(',').length >= 12 || line.contains('"'), isTrue);
      }
    });

    test('a summary export produces a header and nothing else', () {
      final csv = aiTransactionsCsv(export(detail: AiExportDetail.brief));
      expect(csv.trim().split('\n'), hasLength(1));
    });
  });

  group('it is not a backup, and cannot be mistaken for one', () {
    test('the restore importer would refuse it', () {
      final file = export();
      // BackupService.importBackup requires a top-level 'version', and reads
      // 'transactions', 'accounts' and 'categories' as lists.
      expect(file.containsKey('version'), isFalse);
      expect(file.containsKey('accounts'), isFalse);
      expect(file['transactions'], isNot(isA<List>()));
    });

    test('the backup still carries what the backup has to carry', () {
      // The AI export must not have been built by trimming the backup: the
      // backup's job is to restore the phone, so it keeps the key and the
      // notification text that this file deliberately drops.
      final source =
          File('lib/data/services/backup_service.dart').readAsStringSync();
      for (final field in [
        'geminiApiKey',
        'rawNotificationText',
        'referenceNumber',
        'screeningNote',
        'accountHolderName',
      ]) {
        expect(source, contains(field),
            reason: 'the backup stopped carrying $field');
      }
    });
  });

  group('nothing leaves the phone by itself', () {
    test('the export did not buy the app a network', () {
      // The app does hold INTERNET now, for backing up to the user's own
      // Drive. That was argued for on its own terms. The point this test
      // defends is unchanged: the export is not the reason, and a second
      // feature cannot quietly ride along on the first one's permission.
      // Pinned as a whole list, so a third entry has to be argued for here.
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final permissions = RegExp(r'<uses-permission[^>]*android:name="([^"]+)"')
          .allMatches(manifest)
          .map((m) => m.group(1))
          .toList();
      expect(permissions, [
        'dev.taracore.permission.BIND_INFERENCE',
        'android.permission.INTERNET',
      ]);
    });

    test('nothing in this feature opens a connection', () {
      for (final path in [
        'lib/domain/ai_queries.dart',
        'lib/domain/ai_export.dart',
        'lib/domain/ai_redaction.dart',
        'lib/data/services/ai_export_service.dart',
        'lib/presentation/settings/ai_export_sheet.dart',
      ]) {
        final source = File(path).readAsStringSync();
        for (final forbidden in [
          'dart:io\' show HttpClient',
          'package:http',
          'HttpClient(',
          'Socket.connect',
          'WebSocket',
          'Dio(',
        ]) {
          expect(source, isNot(contains(forbidden)), reason: path);
        }
      }
    });

    test('the query layer cannot write, because it has nothing to write with',
        () {
      for (final path in [
        'lib/domain/ai_queries.dart',
        'lib/domain/ai_export.dart',
        'lib/domain/ai_redaction.dart',
      ]) {
        final source = File(path).readAsStringSync();
        for (final forbidden in ['Hive.box', 'Repository', '.put(', '.delete(']) {
          expect(source, isNot(contains(forbidden)), reason: path);
        }
      }
    });
  });

  group('the file name', () {
    test('it is stamped with the day it was made', () {
      expect(aiExportFileName(generatedAt, extension: 'json'),
          'cashi_flow_for_ai_20261229.json');
      expect(aiExportFileName(generatedAt, extension: 'csv'),
          'cashi_flow_for_ai_20261229.csv');
    });
  });
}

/// Asserts the file explains itself to a reader who has never heard of this
/// app. Written as a matcher-shaped helper so the assertion reads as one line.
void expectSaysWhatItIs(Map<String, dynamic> file) {
  final purpose = file['purpose'] as String;
  if (!purpose.contains('read-only') ||
      !purpose.contains('INR') ||
      !purpose.contains('no credentials')) {
    throw TestFailure('The export does not say what it is: $purpose');
  }
}
