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

/// "Save a copy of everything to a file" saved everything but the loans, and
/// said nothing. Written out and read back here through real files.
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
