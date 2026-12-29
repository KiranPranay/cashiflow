import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:hive/hive.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';

class BackupService {
  // BUGFIX(2): Robustly coerce a JSON value into an int regardless of whether
  // it arrives as an int, a double, or a numeric String. Older/newer backups
  // may encode colorHex either way; the previous `int.tryParse(x.toString())`
  // could silently yield 0 (an invisible/transparent color). [fallback] is
  // returned for null or unparseable values.
  int _asInt(dynamic value, {required int fallback}) {
    if (value is int) return value;
    if (value is double) return value.toInt();
    if (value is String) {
      return int.tryParse(value) ?? double.tryParse(value)?.toInt() ?? fallback;
    }
    return fallback;
  }

  // BUGFIX(2): Robustly coerce a JSON value into a double (int/double/String/
  // null all handled) so creditLimit/balance never throw on an unexpected type.
  double _asDouble(dynamic value, {double fallback = 0.0}) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  // BUGFIX(3): Convert a JSON value to a String while preserving genuine nulls
  // as null, so an absent/null field is never stored as the literal "null".
  String? _asStringOrNull(dynamic value) => value?.toString();

  /// The rows under [key]. Every backup the app has written has each section,
  /// empty or not, so a file without one is damaged or is something else.
  List<dynamic> _rows(dynamic payload, String key) {
    final rows = payload[key];
    if (rows is! List) throw FormatException('No $key in this file.');
    return rows;
  }

  UserSettingsModel _settingsFromJson(dynamic s) => UserSettingsModel(
        onboardingCompleted: s['onboardingCompleted'] ?? true,
        expectedIncomes: (s['expectedIncomes'] as Map?)?.map(
                (k, v) => MapEntry(k.toString(), (v as num).toDouble())) ??
            {},
        geminiApiKey: s['geminiApiKey'],
        baseBankAccountId: _asStringOrNull(s['baseBankAccountId']),
        accountHolderName: _asStringOrNull(s['accountHolderName']),
        lastNotificationCleanup:
            DateTime.tryParse(s['lastNotificationCleanup']?.toString() ?? ''),
        localAiBackend: _asStringOrNull(s['localAiBackend']),
        serviceChargeRate: (s['serviceChargeRate'] as num?)?.toDouble(),
        // Absent in a file written before conversations existed. Defaulting to
        // true matches the model and means an old backup does not quietly turn
        // the setting off.
        backupIncludesChat: s['backupIncludesChat'] as bool? ?? true,
      );

  CategoryModel _categoryFromJson(dynamic c) => CategoryModel(
        id: c['id'].toString(),
        name: c['name'].toString(),
        type: c['type'].toString(),
        iconName: c['iconName'].toString(),
        // BUGFIX(2): parse colorHex robustly; fall back to the model's
        // default grey (0xFFAAAAAA) rather than 0 (invisible) on failure.
        colorHex: _asInt(c['colorHex'], fallback: 0xFFAAAAAA),
        isPassThrough: c['isPassThrough'] == true,
        isServiceCharge: c['isServiceCharge'] == true,
        handlingGroup: _asStringOrNull(c['handlingGroup']),
        expectedRate: (c['expectedRate'] as num?)?.toDouble(),
      );

  AccountModel _accountFromJson(dynamic a) => AccountModel(
        id: a['id'].toString(),
        name: a['name'].toString(),
        type: a['type'].toString(),
        // BUGFIX(2): coerce numeric fields safely (int/double/String/null)
        // so an unexpected JSON type can't throw and abort the whole import.
        balance: _asDouble(a['balance']),
        // Older backups predate the derived-balance model and carry only
        // the stored total; treat that as the opening balance so the
        // restored ledger reconciles the same way it did before.
        openingBalance: a['openingBalance'] != null
            ? _asDouble(a['openingBalance'])
            : _asDouble(a['balance']),
        openingBalanceDate:
            DateTime.tryParse(a['openingBalanceDate']?.toString() ?? ''),
        creditLimit: _asDouble(a['creditLimit']),
        limitGroup: _asStringOrNull(a['limitGroup']),
        statementDay: (a['statementDay'] as num?)?.toInt(),
        heldBy: _asStringOrNull(a['heldBy']),
        dueDay: (a['dueDay'] as num?)?.toInt(),
        iconName: a['iconName'].toString(),
        colorHex: _asInt(a['colorHex'], fallback: 0xFFAAAAAA),
      );

  TransactionModel _transactionFromJson(dynamic t) => TransactionModel(
        id: t['id'].toString(),
        amount: (t['amount'] as num).toDouble(),
        timestamp: DateTime.parse(t['timestamp'].toString()),
        title: t['title'].toString(),
        type: t['type'].toString(),
        accountId: t['accountId'].toString(),
        categoryId: _asStringOrNull(t['categoryId']),
        // BUGFIX(3): preserve genuine nulls so optional fields are never
        // stored as the literal string "null".
        destinationAccountId: _asStringOrNull(t['destinationAccountId']),
        referenceNumber: _asStringOrNull(t['referenceNumber']),
        description: _asStringOrNull(t['description']),
        status: t['status'].toString(),
        rawNotificationText: _asStringOrNull(t['rawNotificationText']),
        isSelfTransfer: t['isSelfTransfer'] == true,
        categoryGuessed: t['categoryGuessed'] == true,
        screeningNote: _asStringOrNull(t['screeningNote']),
      );

  Map<String, dynamic> _loanToJson(LoanModel l) => {
        'id': l.id,
        'name': l.name,
        'lender': l.lender,
        'principal': l.principal,
        'annualInterestRate': l.annualInterestRate,
        'emiAmount': l.emiAmount,
        'tenureMonths': l.tenureMonths,
        'startDate': l.startDate.toIso8601String(),
        'accountId': l.accountId,
        'outstandingOverride': l.outstandingOverride,
        'outstandingAsOf': l.outstandingAsOf?.toIso8601String(),
        'closed': l.closed,
        'notes': l.notes,
      };

  LoanModel _loanFromJson(dynamic l) => LoanModel(
        id: l['id'].toString(),
        name: l['name'].toString(),
        lender: l['lender'].toString(),
        principal: _asDouble(l['principal']),
        annualInterestRate: _asDouble(l['annualInterestRate']),
        emiAmount: _asDouble(l['emiAmount']),
        tenureMonths: _asInt(l['tenureMonths'], fallback: 0),
        startDate: DateTime.parse(l['startDate'].toString()),
        accountId: _asStringOrNull(l['accountId']),
        // Null means "work it out from the schedule", which is not the same
        // as owing nothing, so it must not come back as zero.
        outstandingOverride: l['outstandingOverride'] == null
            ? null
            : _asDouble(l['outstandingOverride']),
        outstandingAsOf:
            DateTime.tryParse(l['outstandingAsOf']?.toString() ?? ''),
        closed: l['closed'] == true,
        notes: _asStringOrNull(l['notes']),
      );

  /// Everything the app holds, as the one shape a backup is written in.
  ///
  /// Public and separate from any file so that a copy written to storage and a
  /// copy sent to Drive are the same bytes. Two code paths building a backup
  /// differently is how one of them ends up missing the loans.
  ///
  /// This is NOT the export an assistant is given: it holds the Gemini API key,
  /// reference numbers and raw notification text, because a backup that left
  /// those out would not restore. See ai_export.dart for the other one.
  Map<String, dynamic> buildBackupPayload() {
    {
      final txBox = Hive.box<TransactionModel>('transactions_v2');
      final accBox = Hive.box<AccountModel>('accounts');
      final catBox = Hive.box<CategoryModel>('categories');
      final setBox = Hive.box<UserSettingsModel>('user_settings');

      final txList = txBox.values.map((t) => {
        'id': t.id,
        'amount': t.amount,
        'timestamp': t.timestamp.toIso8601String(),
        'title': t.title,
        'type': t.type,
        'accountId': t.accountId,
        'categoryId': t.categoryId,
        'destinationAccountId': t.destinationAccountId,
        'referenceNumber': t.referenceNumber,
        'description': t.description,
        'status': t.status,
        'rawNotificationText': t.rawNotificationText,
        'isSelfTransfer': t.isSelfTransfer,
        'categoryGuessed': t.categoryGuessed,
        'screeningNote': t.screeningNote,
      }).toList();

      final accList = accBox.values.map((a) => {
        'id': a.id,
        'name': a.name,
        'type': a.type,
        'balance': a.balance,
        'openingBalance': a.openingBalance,
        'openingBalanceDate': a.openingBalanceDate?.toIso8601String(),
        'creditLimit': a.creditLimit,
        'limitGroup': a.limitGroup,
        'statementDay': a.statementDay,
        'heldBy': a.heldBy,
        'dueDay': a.dueDay,
        'iconName': a.iconName,
        // BUGFIX(2): emit colorHex as a raw int so it round-trips via _asInt().
        'colorHex': a.colorHex,
      }).toList();

      final catList = catBox.values.map((c) => {
        'id': c.id,
        'name': c.name,
        'type': c.type,
        'iconName': c.iconName,
        // BUGFIX(2): emit colorHex as a raw int so it round-trips via _asInt().
        'colorHex': c.colorHex,
        'isPassThrough': c.isPassThrough,
        'isServiceCharge': c.isServiceCharge,
        'handlingGroup': c.handlingGroup,
        'expectedRate': c.expectedRate,
      }).toList();

      final loanList =
          Hive.box<LoanModel>('loans').values.map(_loanToJson).toList();

      final setObj = setBox.get('settings');
      // Every settings field must round-trip: dropping baseBankAccountId or
      // accountHolderName here silently lost the accounts and identity the
      // user entered during onboarding.
      final settingsMap = setObj != null ? {
        'onboardingCompleted': setObj.onboardingCompleted,
        'expectedIncomes': setObj.expectedIncomes,
        'geminiApiKey': setObj.geminiApiKey,
        'baseBankAccountId': setObj.baseBankAccountId,
        'accountHolderName': setObj.accountHolderName,
        'lastNotificationCleanup': setObj.lastNotificationCleanup?.toIso8601String(),
        'localAiBackend': setObj.localAiBackend,
        'serviceChargeRate': setObj.serviceChargeRate,
        'backupIncludesChat': setObj.backupIncludesChat,
      } : null;

      // Conversations, when the user has left that switched on.
      //
      // This governs the file — the manual export, and the copy sent to Drive.
      // It deliberately does not govern the nightly copy of the boxes on this
      // phone: that is a copy of the app's own storage, made so this phone can
      // be put back as it was, and a copy with a box missing is one you cannot
      // restore from. The setting is about what travels.
      final chatList = (setObj?.backupIncludesChat ?? true)
          ? Hive.box<ChatMessageModel>(kChatBoxName)
              .values
              .map(_chatToJson)
              .toList()
          : null;

      final backupData = {
        'version': 1,
        'exportDate': DateTime.now().toIso8601String(),
        'transactions': txList,
        'accounts': accList,
        'categories': catList,
        'loans': loanList,
        'settings': settingsMap,
        // Null, not an empty list: "the user asked us not to carry these" and
        // "there were none" are different, and only the second should let a
        // restore wipe what is already on the phone.
        'chat': chatList,
      };

      return backupData;
    }
  }

  /// Puts a backup back, whatever it arrived on.
  ///
  /// Throws rather than returning false: the caller knows where the payload
  /// came from and can say so. The whole payload is parsed before a single box
  /// is cleared, so one that turns out to be damaged is refused with the old
  /// data still in place.
  Future<void> applyBackupPayload(Map<String, dynamic> payload) async {
    if (payload['version'] == null) {
      throw const FormatException('That file is not a Cashi Flow backup.');
    }

    final transactions =
        _rows(payload, 'transactions').map(_transactionFromJson).toList();
    final accounts = _rows(payload, 'accounts').map(_accountFromJson).toList();
    final categories =
        _rows(payload, 'categories').map(_categoryFromJson).toList();
    final settings = payload['settings'] == null
        ? null
        : _settingsFromJson(payload['settings']);
    // A backup taken before loans were saved says nothing about them, which
    // is not the same as saying there are none: the loans here are then
    // left alone.
    final loans = payload['loans'] == null
        ? null
        : _rows(payload, 'loans').map(_loanFromJson).toList();
    // Same reasoning as loans: a file that says nothing about conversations —
    // because it predates them, or because the user excluded them — is not a
    // file saying there are none.
    final chat = payload['chat'] == null
        ? null
        : _rows(payload, 'chat').map(_chatFromJson).toList();

    final txBox = Hive.box<TransactionModel>('transactions_v2');
    final accBox = Hive.box<AccountModel>('accounts');
    final catBox = Hive.box<CategoryModel>('categories');
    final setBox = Hive.box<UserSettingsModel>('user_settings');
    await txBox.clear();
    await accBox.clear();
    await catBox.clear();
    await setBox.clear();
    if (settings != null) await setBox.put('settings', settings);
    await catBox.putAll({for (final c in categories) c.id: c});
    await accBox.putAll({for (final a in accounts) a.id: a});
    await txBox.putAll({for (final t in transactions) t.id: t});
    if (loans != null) {
      final loanBox = Hive.box<LoanModel>('loans');
      await loanBox.clear();
      await loanBox.putAll({for (final l in loans) l.id: l});
    }
    if (chat != null) {
      final chatBox = Hive.box<ChatMessageModel>(kChatBoxName);
      await chatBox.clear();
      await chatBox.putAll({for (final c in chat) c.id: c});
    }
  }

  Map<String, dynamic> _chatToJson(ChatMessageModel m) => {
        'id': m.id,
        'threadId': m.threadId,
        'role': m.role,
        'text': m.text,
        'at': m.at.toIso8601String(),
        'groundedOn': m.groundedOn,
        'incomplete': m.incomplete,
        // The vector is not written. It is derived from the text by embed(),
        // so carrying it would be carrying the same thing twice and would go
        // stale the moment that function changes — which it will, if an
        // embedding model ever arrives.
      };

  ChatMessageModel _chatFromJson(dynamic m) => ChatMessageModel.of(
        id: _asStringOrNull(m['id']) ?? '',
        threadId: _asStringOrNull(m['threadId']) ?? '',
        role: _asStringOrNull(m['role']) ?? kChatRoleUser,
        text: _asStringOrNull(m['text']) ?? '',
        at: DateTime.tryParse(_asStringOrNull(m['at']) ?? '') ?? DateTime.now(),
        groundedOn: _asStringOrNull(m['groundedOn']),
        incomplete: m['incomplete'] as bool? ?? false,
      );

  Future<bool> exportBackup() async {
    try {
      final jsonString = jsonEncode(buildBackupPayload());
      String? outputDir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Select Backup Folder',
      );

      if (outputDir != null) {
        // Ensure backups go into a separate folder ('Cashi flow') instead of
        // directly into Downloads or any other parent directory.
        final cleanPath = outputDir.endsWith(Platform.pathSeparator)
            ? outputDir.substring(0, outputDir.length - 1)
            : outputDir;
        final dirName = cleanPath.split(Platform.pathSeparator).last.trim();
        final targetDir = (dirName.toLowerCase() == 'cashi flow' ||
                dirName.toLowerCase() == 'cashiflow')
            ? Directory(cleanPath)
            : Directory('$cleanPath/Cashi flow');

        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }

        final path =
            '${targetDir.path}/cashi_flow_backup_${DateTime.now().millisecondsSinceEpoch}.json';
        final file = File(path);
        await file.writeAsString(jsonString);
        return true;
      }
      return false; // User canceled
    } catch (e) {
      print("Export Error: $e");
      return false;
    }
  }

  Future<bool> importBackup() async {
    try {
      FilePickerResult? result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Select Backup File',
        type: FileType.custom,
        allowedExtensions: ['json'],
      );

      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final jsonString = await file.readAsString();
        final payload = jsonDecode(jsonString) as Map<String, dynamic>;
        await applyBackupPayload(payload);
        return true;
      }
      return false; // User canceled
    } catch (e) {
      print("Import Error: $e");
      return false;
    }
  }
}

final backupServiceProvider = Provider<BackupService>((ref) => BackupService());
