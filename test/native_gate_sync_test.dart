import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/core/notification_rules.dart';

/// The Kotlin listener screens notifications before Dart ever sees them, using
/// its own copy of the same two pattern lists. A pattern added on one side only
/// fails silently and in the worst direction: a veto the native side still
/// holds drops a real payment before it reaches the app, and the ledger just
/// quietly misses money.
///
/// So the lists are compared here rather than trusted to a comment.
const _kotlinPath =
    'android/app/src/main/kotlin/com/weberq/cashiflow/'
    'UpiNotificationListenerService.kt';

const _cur = r'(?:₹|rs\.?|inr)';
const _amt = r'[0-9][0-9,]*(?:\.[0-9]{1,2})?';

/// Pulls the raw pattern strings out of one `listOf(...)` block, resolving the
/// CUR and AMT placeholders so they can be compared with the Dart originals.
Set<String> _nativePatterns(String source, String listName) {
  final start = source.indexOf('val $listName = listOf(');
  expect(start, isNot(-1), reason: '$listName not found in the Kotlin listener');
  final end = source.indexOf(').map', start);
  expect(end, isNot(-1), reason: '$listName is not closed as expected');

  final block = source.substring(start, end);
  return RegExp('"""(.*?)"""')
      .allMatches(block)
      .map((m) => m.group(1)!.replaceAll(r'$CUR', _cur).replaceAll(r'$AMT', _amt))
      .toSet();
}

void main() {
  late String kotlin;

  setUpAll(() {
    final file = File(_kotlinPath);
    expect(file.existsSync(), isTrue,
        reason: 'the native listener moved; update _kotlinPath');
    kotlin = file.readAsStringSync();
  });

  test('the Dart and Kotlin currency and amount tokens agree', () {
    expect(kotlin, contains('const val CUR = """$_cur"""'));
    expect(kotlin, contains('const val AMT = """$_amt"""'));
  });

  test('the veto list is identical on both sides', () {
    final dart = kVetoPatterns.map((r) => r.pattern).toSet();
    final native = _nativePatterns(kotlin, 'VETO_PATTERNS');

    expect(native.difference(dart), isEmpty,
        reason: 'the native gate vetoes patterns Dart does not, so it drops '
            'notifications the app would have kept');
    expect(dart.difference(native), isEmpty,
        reason: 'Dart vetoes patterns the native gate does not, so promos '
            'reach the app that could have been dropped for free');
  });

  test('the accept list is identical on both sides', () {
    final dart = kTransactionPatterns.map((r) => r.pattern).toSet();
    final native = _nativePatterns(kotlin, 'TXN_PATTERNS');

    expect(dart.difference(native), isEmpty,
        reason: 'Dart accepts payments the native gate has no pattern for, so '
            'a veto on the same text drops them before Dart runs');
    expect(native.difference(dart), isEmpty,
        reason: 'the native gate accepts patterns Dart does not recognise');
  });
}
