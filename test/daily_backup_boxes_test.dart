import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The nightly backup copies Hive's files by name, from a list in Kotlin that
/// nothing ties to the boxes the app opens. Loans were added to one and not
/// the other, and every copy since left them out without a word. So the two
/// are compared here.
void main() {
  test('the nightly backup copies every box the app opens', () {
    final opened = RegExp(r"Hive\.openBox<\w+>\('(\w+)'\)")
        .allMatches(File('lib/main.dart').readAsStringSync())
        .map((m) => '${m.group(1)}.hive')
        .toSet();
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
}
