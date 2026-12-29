import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:cashi_flow/data/services/backup_service.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/chat_memory.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';

/// Picks [folder] to save in and [file] to restore from, without asking.
class _Picker extends FilePicker {
  _Picker(this.folder);
  final String folder;
  String? file;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async =>
      folder;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      FilePickerResult([PlatformFile(name: 'b.json', size: 0, path: file)]);
}

/// The exported backup, written out and read back through real files. It is
/// what someone has left when a phone is gone, so what matters is that
/// everything comes back, and that a file which can't be read costs nothing.
void main() {
  late Directory dir;
  late _Picker picker;
  late Box<LoanModel> loans;
  late Box<ChatMessageModel> chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cashi_backup');
    FilePicker.platform = picker = _Picker(dir.path);
    final empty = Uint8List(0);
    await Hive.openBox<TransactionModel>('transactions_v2', bytes: empty);
    await Hive.openBox<AccountModel>('accounts', bytes: empty);
    await Hive.openBox<CategoryModel>('categories', bytes: empty);
    await Hive.openBox<UserSettingsModel>('user_settings', bytes: empty);
    loans = await Hive.openBox<LoanModel>('loans', bytes: empty);
    chat = await Hive.openBox<ChatMessageModel>(kChatBoxName, bytes: empty);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  LoanModel full() => LoanModel(
        id: 'car',
        name: 'Car loan',
        lender: 'Kotak',
        principal: 400000,
        annualInterestRate: 9.25,
        emiAmount: 8352.5,
        tenureMonths: 60,
        startDate: DateTime(2025, 3, 5),
        accountId: 'hdfc',
        outstandingOverride: 310250.75,
        outstandingAsOf: DateTime(2026, 6, 1),
        closed: true,
        notes: 'Foreclosed in June',
      );

  // Only what must be known about a loan: the rest has to stay unknown.
  LoanModel bare() => LoanModel(
        id: 'flat',
        name: 'Flat',
        lender: '',
        principal: 2500000,
        annualInterestRate: 8.4,
        startDate: DateTime(2026, 1, 10),
      );

  List<Object?> fields(LoanModel l) => [
        l.id, l.name, l.lender, l.principal, l.annualInterestRate, //
        l.emiAmount, l.tenureMonths, l.startDate, l.accountId,
        l.outstandingOverride, l.outstandingAsOf, l.closed, l.notes,
      ];

  Future<File> export() async {
    expect(await BackupService().exportBackup(), isTrue);
    return Directory('${dir.path}/Cashi flow').listSync().single as File;
  }

  test('loans come back from a backup exactly as they were', () async {
    await loans.putAll({'car': full(), 'flat': bare()});
    picker.file = (await export()).path;

    await loans.clear();
    await loans.put('other', bare().copyWith(id: 'other'));
    expect(await BackupService().importBackup(), isTrue);

    expect(loans.keys, unorderedEquals(['car', 'flat']));
    expect(fields(loans.get('car')!), fields(full()));
    expect(fields(loans.get('flat')!), fields(bare()));
  });

  test('a backup from before loans were saved leaves the loans alone', () async {
    await loans.put('car', full());
    final file = await export();
    final old = jsonDecode(await file.readAsString()) as Map<String, dynamic>
      ..remove('loans');
    await file.writeAsString(jsonEncode(old));
    picker.file = file.path;
    expect(await BackupService().importBackup(), isTrue);
    expect(loans.keys, ['car']);
  });

  /// One of each record, with every field added since backups began.
  Future<void> fill() async {
    await Hive.box<CategoryModel>('categories').put(
        'rent',
        CategoryModel(
            id: 'rent',
            name: 'Rent handling',
            type: 'Expense',
            isPassThrough: true,
            isServiceCharge: true,
            handlingGroup: 'flat',
            expectedRate: 1.5));
    await Hive.box<AccountModel>('accounts').put(
        'axis',
        AccountModel(
            id: 'axis',
            name: 'Axis Card',
            type: 'Credit',
            balance: 0,
            creditLimit: 100000,
            limitGroup: 'axis-pool',
            statementDay: 17));
    await Hive.box<TransactionModel>('transactions_v2').put(
        'tea',
        TransactionModel(
            id: 'tea',
            amount: 20,
            timestamp: DateTime(2026, 12, 1),
            title: 'Tea',
            type: 'Expense',
            accountId: 'axis',
            categoryGuessed: true,
            screeningNote: 'Read from a card alert'));
    await Hive.box<UserSettingsModel>('user_settings').put(
        'settings',
        UserSettingsModel(
            onboardingCompleted: true,
            localAiBackend: 'aicore',
            serviceChargeRate: 2.25));
    await loans.put('car', full());
  }

  List<Object?> newerFields() {
    final c = Hive.box<CategoryModel>('categories').get('rent')!;
    final a = Hive.box<AccountModel>('accounts').get('axis')!;
    final t = Hive.box<TransactionModel>('transactions_v2').get('tea')!;
    final s = Hive.box<UserSettingsModel>('user_settings').get('settings')!;
    return [
      c.isPassThrough, c.isServiceCharge, c.handlingGroup, c.expectedRate, //
      a.limitGroup, a.statementDay, t.categoryGuessed, t.screeningNote,
      s.localAiBackend, s.serviceChargeRate,
    ];
  }

  test('the fields added since backups began come back too', () async {
    await fill();
    final before = newerFields();
    picker.file = (await export()).path;
    expect(await BackupService().importBackup(), isTrue);
    expect(newerFields(), before);
    expect(before, isNot(contains(anyOf(isNull, isFalse))));
  });

  test('a file from before those fields restores with them unset', () async {
    await fill();
    final file = await export();
    final old = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    for (final record in [
      (old['categories'] as List).first,
      (old['accounts'] as List).first,
      (old['transactions'] as List).first,
      old['settings'],
    ]) {
      (record as Map).removeWhere((key, _) => const {
            'isPassThrough', 'isServiceCharge', 'handlingGroup', //
            'expectedRate', 'limitGroup', 'statementDay', 'categoryGuessed',
            'screeningNote', 'localAiBackend', 'serviceChargeRate',
          }.contains(key));
    }
    await file.writeAsString(jsonEncode(old));
    picker.file = file.path;
    expect(await BackupService().importBackup(), isTrue);
    expect(newerFields(),
        [false, false, null, null, null, null, false, null, null, null]);
  });

  // A field added to a model and not to the backup is lost without a word, so
  // the two are compared here rather than left to be remembered.
  test('the file has every field the app stores', () async {
    await fill();
    final saved = jsonDecode(await (await export()).readAsString());
    final records = {
      'transaction': (saved['transactions'] as List).first,
      'account': (saved['accounts'] as List).first,
      'category': (saved['categories'] as List).first,
      'loan': (saved['loans'] as List).first,
      // There is only ever one settings record, so its id is not written.
      'user_settings': {...saved['settings'] as Map, 'id': 'settings'},
    };
    records.forEach((model, record) {
      final source =
          File('lib/domain/models/${model}_model.dart').readAsStringSync();
      final stored = source.split('@HiveField(').skip(1).map(
          (s) => RegExp(r'final\s[^;=]*?(\w+)\s*;').firstMatch(s)!.group(1)!);
      expect(stored, isNotEmpty);
      expect((record as Map).keys, containsAll(stored), reason: model);
    });
  });

  group('a damaged file is refused with the data here untouched:', () {
    final damage = <String, void Function(Map<String, dynamic>)>{
      'a transaction without an amount': (b) =>
          (b['transactions'] as List).first.remove('amount'),
      'a transaction with an unreadable date': (b) =>
          (b['transactions'] as List).first['timestamp'] = 'sometime',
      'an income that is not a number': (b) =>
          b['settings']['expectedIncomes'] = {'Salary': 'lots'},
      'accounts that are not a list': (b) => b['accounts'] = 'hdfc',
      'no transactions at all in it': (b) => b.remove('transactions'),
      'nothing in it but a version': (b) =>
          b.removeWhere((key, _) => key != 'version'),
    };
    damage.forEach((what, spoil) {
      test(what, () async {
        final txs = Hive.box<TransactionModel>('transactions_v2');
        final accounts = Hive.box<AccountModel>('accounts');
        final categories = Hive.box<CategoryModel>('categories');
        final settings = Hive.box<UserSettingsModel>('user_settings');
        await txs.put(
            'tea',
            TransactionModel(
                id: 'tea',
                amount: 20,
                timestamp: DateTime(2026, 12, 1),
                title: 'Tea',
                type: 'Expense',
                accountId: 'hdfc'));
        await accounts.put('hdfc',
            AccountModel(id: 'hdfc', name: 'HDFC', type: 'Bank', balance: 10));
        await categories.put(
            'food', CategoryModel(id: 'food', name: 'Food', type: 'Expense'));
        await settings.put(
            'settings', UserSettingsModel(onboardingCompleted: true));
        await loans.put('car', full());

        final file = await export();
        final bad = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        spoil(bad);
        await file.writeAsString(jsonEncode(bad));
        picker.file = file.path;

        expect(await BackupService().importBackup(), isFalse);
        expect({
          'transactions': txs.keys.toList(),
          'accounts': accounts.keys.toList(),
          'categories': categories.keys.toList(),
          'settings': settings.keys.toList(),
          'loans': loans.keys.toList(),
        }, {
          'transactions': ['tea'],
          'accounts': ['hdfc'],
          'categories': ['food'],
          'settings': ['settings'],
          'loans': ['car'],
        });
      });
    });
  });

  test('a loan that cannot be read stops the restore before anything is lost',
      () async {
    final accounts = Hive.box<AccountModel>('accounts');
    await accounts.put('hdfc',
        AccountModel(id: 'hdfc', name: 'HDFC', type: 'Bank', balance: 10));
    await loans.put('car', full());
    final file = await export();
    final bad = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    (bad['loans'] as List).first['startDate'] = 'sometime';
    await file.writeAsString(jsonEncode(bad));
    picker.file = file.path;
    expect(await BackupService().importBackup(), isFalse);
    expect(loans.keys, ['car']);
    expect(accounts.keys, ['hdfc']);
  });

  group('conversations travel with the backup, or deliberately do not', () {
    Future<void> saySomething() async {
      await chat.put(
        'q',
        ChatMessageModel.of(
          id: 'q',
          threadId: 'thread-1',
          role: kChatRoleUser,
          text: 'how much did I spend on groceries',
          at: DateTime(2026, 12, 20, 10),
        ),
      );
      await chat.put(
        'a',
        ChatMessageModel.of(
          id: 'a',
          threadId: 'thread-1',
          role: kChatRoleAssistant,
          text: 'You spent 4200 on groceries in November.',
          at: DateTime(2026, 12, 20, 10, 1),
          groundedOn: 'get_monthly_expenses',
        ),
      );
    }

    Future<void> settings({required bool includeChat}) async {
      await Hive.box<UserSettingsModel>('user_settings').put(
        'settings',
        UserSettingsModel(backupIncludesChat: includeChat),
      );
    }

    test('a conversation comes back word for word', () async {
      await settings(includeChat: true);
      await saySomething();
      picker.file = (await export()).path;
      await chat.clear();
      expect(await BackupService().importBackup(), isTrue);

      expect(chat.length, 2);
      final answer = chat.get('a')!;
      expect(answer.text, 'You spent 4200 on groceries in November.');
      expect(answer.role, kChatRoleAssistant);
      expect(answer.threadId, 'thread-1');
      expect(answer.groundedOn, 'get_monthly_expenses');
      expect(answer.at, DateTime(2026, 12, 20, 10, 1));
    });

    test('the vector is rebuilt on restore, not carried', () async {
      // Storing it would be storing the same thing twice, and it would be
      // wrong the moment embed() changes — which it will if an embedding model
      // ever arrives. What matters is that it is there and usable afterwards.
      await settings(includeChat: true);
      await saySomething();
      final file = await export();
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      expect(jsonEncode(json['chat']), isNot(contains('vector')));

      picker.file = file.path;
      await chat.clear();
      expect(await BackupService().importBackup(), isTrue);
      expect(chat.get('a')!.vector, embed(chat.get('a')!.text));
    });

    test('switched off, the file carries no conversation at all', () async {
      await settings(includeChat: false);
      await saySomething();
      final file = await export();
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      expect(json['chat'], isNull);
      // And nothing of what was said leaks in by another route.
      expect(await file.readAsString(), isNot(contains('groceries')));
    });

    test('a file with no conversation leaves the one here alone', () async {
      // Excluded, or simply older than the feature. Neither is the same as
      // "there are none", and a restore must not take it as permission to wipe.
      await settings(includeChat: false);
      await saySomething();
      picker.file = (await export()).path;
      expect(await BackupService().importBackup(), isTrue);
      expect(chat.length, 2);
    });

    test('an empty conversation list does clear what is here', () async {
      await settings(includeChat: true);
      final file = await export();
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      expect(json['chat'], isEmpty);
      await saySomething();
      picker.file = file.path;
      expect(await BackupService().importBackup(), isTrue);
      expect(chat.length, 0);
    });
  });
}
