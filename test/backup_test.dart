import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:cashi_flow/data/services/backup_service.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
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

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cashi_backup');
    FilePicker.platform = picker = _Picker(dir.path);
    final empty = Uint8List(0);
    await Hive.openBox<TransactionModel>('transactions_v2', bytes: empty);
    await Hive.openBox<AccountModel>('accounts', bytes: empty);
    await Hive.openBox<CategoryModel>('categories', bytes: empty);
    await Hive.openBox<UserSettingsModel>('user_settings', bytes: empty);
    loans = await Hive.openBox<LoanModel>('loans', bytes: empty);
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
}
