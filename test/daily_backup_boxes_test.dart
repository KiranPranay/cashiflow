import 'dart:io';

import 'package:cashi_flow/data/services/daily_backup.dart';
import 'package:flutter_test/flutter_test.dart';

/// The nightly backup copies Hive's files by name, from a list in Kotlin that
/// nothing ties to the boxes the app opens. Loans were added to one and not
/// the other, and every copy since left them out without a word. So the two
/// are compared here.
void main() {
  test('the nightly backup copies every box the app opens', () {
    final main = File('lib/main.dart').readAsStringSync();
    // A box name may be written out, or named by a constant so that the
    // service and main() cannot drift apart. Both have to be understood here,
    // or this check silently stops covering the boxes that use a constant —
    // which is the opposite of what it is for.
    final constants = <String, String>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      for (final m in RegExp(r"const String (k\w+) = '([\w]+)';")
          .allMatches(file.readAsStringSync())) {
        constants[m.group(1)!] = m.group(2)!;
      }
    }
    final opened = <String>{};
    for (final m in RegExp(r"Hive\.openBox<\w+>\(\s*(?:'(\w+)'|(\w+))\s*\)")
        .allMatches(main)) {
      final literal = m.group(1);
      final named = m.group(2);
      final name = literal ?? constants[named];
      expect(name, isNotNull,
          reason: 'could not work out which box $named names');
      opened.add('$name.hive');
    }
    final kotlin = File('android/app/src/main/kotlin/com/weberq/cashiflow/'
            'DailyBackup.kt')
        .readAsStringSync();
    final list = RegExp(r'val BOXES = listOf\(([^)]*)\)').firstMatch(kotlin);
    expect(opened, isNotEmpty);
    expect(list, isNotNull, reason: 'BOXES not found in DailyBackup.kt');
    final copied = RegExp(r'"([^"]+)"')
        .allMatches(list!.group(1)!)
        .map((m) => m.group(1)!)
        .toSet();
    expect(copied, opened);
  });

  group('a folder on record is not the same as a folder it can write to', () {
    // The app stored the folder's address and assumed the right to write there
    // came with it. It does not: the system holds that grant and can withdraw
    // it. For three weeks the dialog said copies were "also copied to
    // Download/Cashi flow, which stays even if the app is uninstalled" while
    // the provider was refusing every write.
    test('a folder it cannot write to is not reported as a durable copy', () {
      const status = BackupStatus(
        folderName: 'Download/Cashi flow',
        folderChosen: true,
        folderWritable: false,
      );
      expect(status.hasDurableFolder, isFalse);
      expect(status.folderUnreachable, isTrue);
    });

    test('a folder it can write to is reported as one', () {
      const status = BackupStatus(
        folderName: 'Download/Cashi flow',
        folderChosen: true,
        folderWritable: true,
      );
      expect(status.hasDurableFolder, isTrue);
      expect(status.folderUnreachable, isFalse);
    });

    test('never having chosen a folder is not a fault to report', () {
      const status = BackupStatus();
      expect(status.hasDurableFolder, isFalse);
      // Nothing is wrong here, so nothing should be said. Warning somebody
      // about a folder they never picked teaches them to ignore the warning.
      expect(status.folderUnreachable, isFalse);
    });

    test('Settings asks the platform whether the folder is writable', () {
      // The Dart side can only report what Kotlin sends. These two keys are
      // the whole mechanism, so a rename on either side is a silent return to
      // the old behaviour.
      final kotlin = File('android/app/src/main/kotlin/com/weberq/cashiflow/'
              'DailyBackup.kt')
          .readAsStringSync();
      final dart =
          File('lib/data/services/daily_backup.dart').readAsStringSync();
      for (final key in ['folderWritable', 'folderChosen']) {
        expect(kotlin, contains('"$key" to'),
            reason: 'DailyBackup.kt stopped reporting $key');
        expect(dart, contains("raw['$key']"),
            reason: 'daily_backup.dart stopped reading $key');
      }
    });

    test('asking whether the folder is writable creates nothing', () {
      // Same trap as the canWrite line in status(), which once called mkdirs()
      // and repaired the folder as a side effect of being looked at — and so
      // could never report the fault it existed to reveal.
      final kotlin = File('android/app/src/main/kotlin/com/weberq/cashiflow/'
              'DailyBackup.kt')
          .readAsStringSync();
      final at = kotlin.indexOf('fun chosenFolderWritable');
      expect(at, greaterThan(-1));
      final body = kotlin.substring(at, (at + 600).clamp(at, kotlin.length));
      for (final mutation in ['mkdir', 'createDirectory', 'createFile']) {
        expect(body, isNot(contains(mutation)),
            reason: 'reporting status must not change the filesystem');
      }
    });
  });
}
