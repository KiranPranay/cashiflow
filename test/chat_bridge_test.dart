import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Checks on the native side of the conversation, which no Dart test can
/// exercise: there is no engine in a test run, so what is pinned here is that
/// the code which talks to one still says what it is supposed to say.
void main() {
  final bridge = File('android/app/src/main/kotlin/com/weberq/cashiflow/'
          'LocalAiBridge.kt')
      .readAsStringSync();

  group('a reply that fails before it starts is asked for again', () {
    // The first real conversation on the phone died with "llama_decode failed
    // on prompt with code -1". That fault was already known and already
    // retried in the non-streaming path; the streaming path was written
    // without the retry and so failed on something screening had been
    // shrugging off for weeks.
    test('the streaming path retries', () {
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      expect(at, greaterThan(-1), reason: 'the streaming function is gone');
      final body =
          bridge.substring(at, (at + 2200).clamp(at, bridge.length));
      expect(body, contains('for (attempt in 0 until 2)'));
      expect(body, contains('delay('));
    });

    test('it does not retry once something has been said', () {
      // Appending a second answer to the first is worse than failing: the user
      // cannot tell which half is which, and both go into the next prompt.
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 2200).clamp(at, bridge.length));
      expect(body, contains('emitted = true'));
      expect(body, contains('if (emitted || attempt == 1) break'));
    });

    test('a deliberate stop is not treated as a failure to retry', () {
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 2200).clamp(at, bridge.length));
      // Rethrown, not caught as an error: the user pressed stop.
      expect(body, contains('catch (e: CancellationException)'));
      expect(body, contains('throw e'));
    });
  });

  group('what the conversation is allowed to do', () {
    test('a conversation gets longer than a screening question', () {
      // Screening asks for one word and gives up at two minutes. A reply of a
      // few sentences on a cold engine is model load plus a couple of hundred
      // tokens, and cutting that short abandons answers nearly finished.
      final chat = RegExp(r'CHAT_TIMEOUT_MS = (\d[\d_]*)L').firstMatch(bridge);
      final one = RegExp(r'GENERATE_TIMEOUT_MS = (\d[\d_]*)L').firstMatch(bridge);
      expect(chat, isNotNull);
      expect(one, isNotNull);
      int ms(RegExpMatch m) => int.parse(m.group(1)!.replaceAll('_', ''));
      expect(ms(chat!), greaterThan(ms(one!)));
    });

    test('stopping is wired to cancelling, not to a flag nobody reads', () {
      expect(bridge, contains('override fun onCancel'));
      final at = bridge.indexOf('override fun onCancel');
      final body = bridge.substring(at, (at + 400).clamp(at, bridge.length));
      expect(body, contains('liveStream?.cancel()'));
    });

    test('releasing the engine also stops a reply in progress', () {
      // Otherwise a stream outlives the binding it is speaking through.
      final at = bridge.indexOf('fun release()');
      final body = bridge.substring(at, (at + 300).clamp(at, bridge.length));
      expect(body, contains('liveStream?.cancel()'));
    });

    test('the engine is asked to load when a screen opens', () {
      // Fifteen to twenty seconds of model loading, paid while somebody types
      // rather than after they have finished.
      expect(bridge, contains('"warmUp" ->'));
      expect(
        File('lib/presentation/chat/chat_screen.dart').readAsStringSync(),
        contains('.warm()'),
      );
    });
  });
}
