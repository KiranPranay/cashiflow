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
          bridge.substring(at, (at + 3600).clamp(at, bridge.length));
      expect(body, contains('for (attempt in 0 until 2)'));
    });

    test('the retry does not sit and wait first', () {
      // It waited 800ms before asking again, on the theory that the engine was
      // busy. The phone says otherwise: the decode fails in the same
      // millisecond the engine reports what it had cached, and the second
      // attempt goes out 18ms later and works. The wait bought nothing and was
      // the whole of what the fault cost.
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 3600).clamp(at, bridge.length));
      expect(body, isNot(contains('delay(')));
    });

    test('a loaded model is waited for before the first long prompt', () {
      // warmUpQuietly() reports success when the request is accepted, not when
      // the model is resident, so the screen's warm-up could return while the
      // model was still coming off disk.
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 3600).clamp(at, bridge.length));
      expect(body, contains('engineSettled'));
      expect(body, contains('warmUp().collect'));
    });

    test('the warm-up waits for the model, not for the request', () {
      final at = bridge.indexOf('private fun warmUp(');
      expect(at, greaterThan(-1), reason: 'the warm-up is gone');
      final body =
          bridge.substring(at, (at + 900).clamp(at, bridge.length));
      expect(body, contains('warmUp().collect'));
      // The name still appears just above, in the note saying why it is not
      // called any more; it is the call that must be gone.
      expect(body, isNot(contains('.warmUpQuietly()')));
    });

    test('it does not retry once something has been said', () {
      // Appending a second answer to the first is worse than failing: the user
      // cannot tell which half is which, and both go into the next prompt.
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 3600).clamp(at, bridge.length));
      expect(body, contains('emitted = true'));
      expect(body, contains('if (emitted || attempt == 1) break'));
    });

    test('a deliberate stop is not treated as a failure to retry', () {
      final at = bridge.indexOf('private suspend fun streamFromTaraCore');
      final body =
          bridge.substring(at, (at + 3600).clamp(at, bridge.length));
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
