/// On-device inference, replacing the Gemini API.
///
/// Two backends, chosen in Settings and both optional:
///  - **Google AICore** (Gemini Nano) where the device has it.
///  - **Tara Core**, a separate app that lends one local model to the whole phone.
///
/// What these models are asked to do is deliberately narrow. Measured on a Pixel
/// 9a against 67 real notifications, the small models available locally are worse
/// than the deterministic rules in [notification_rules] at deciding whether a
/// notification is a payment at all — a 0.5B model answered "yes" to every item
/// put to it, including adverts. So the rules keep that job, and the model is
/// asked only to pick a category for a merchant the keyword map does not know:
/// a short multiple-choice question, which is the shape small models handle best.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One message in a conversation, as the engine wants it.
///
/// Deliberately not the stored [ChatMessageModel]: the system turn is built
/// fresh from the ledger every time and never stored, and a stored turn
/// carries a vector the engine has no use for.
class ChatTurn {
  const ChatTurn(this.role, this.content);

  final String role;
  final String content;
}

/// Which on-device engine to use. Absent means "rules only, no model".
///
/// Android-only by design: both entries are device services. A platform with no
/// on-device engine would add its own case here and read its key from
/// [UserSettingsModel.geminiApiKey], which is kept for exactly that. The
/// screening pipeline above this enum does not care which it is — it asks for a
/// category and gets a label back.
enum LocalAiBackend {
  aicore,
  taracore;

  String get id => name;

  static LocalAiBackend? fromId(String? id) {
    for (final b in LocalAiBackend.values) {
      if (b.id == id) return b;
    }
    return null;
  }

  String get label => switch (this) {
        LocalAiBackend.aicore => "Google's built-in AI",
        LocalAiBackend.taracore => 'Tara Core',
      };
}

/// Whether a backend can actually run here, and why not when it cannot.
class LocalAiStatus {
  final bool available;

  /// Raw reason from the native side, e.g. `not_installed`, `no_permission`,
  /// `unavailable:NeedsAndroid12`.
  final String raw;

  const LocalAiStatus(this.available, this.raw);

  /// Something a non-technical reader can act on.
  String get explanation {
    if (available) return 'Ready to use.';
    if (raw == 'not_installed') return 'Tara Core is not installed on this phone.';
    if (raw == 'no_permission') return 'Cashi Flow cannot reach Tara Core. Reinstall to fix.';
    if (raw.contains('NeedsAndroid12')) return 'Needs Android 12 or newer.';
    if (raw.startsWith('unavailable')) {
      return 'This phone cannot run it. Your payments are still sorted by the '
          'built-in rules.';
    }
    return 'Not available on this phone.';
  }
}

const MethodChannel _channel = MethodChannel('com.weberq.cashiflow/localai');

/// Where a streamed reply arrives, a piece at a time.
const EventChannel _streamChannel =
    EventChannel('com.weberq.cashiflow/localai_stream');

/// What a first answer costs, including loading the model.
///
/// Tara Core unloads a model once it has been idle, so in practice almost every
/// batch starts cold — a 2B model takes fifteen to twenty seconds to become
/// ready. An earlier six-second budget meant the call always timed out before
/// the engine had loaded, and the model was effectively never consulted at all
/// while appearing to be switched on.
const Duration kColdStartBudget = Duration(seconds: 75);

/// What an answer costs once the model is resident, so this is mostly a guard
/// against a wedged engine stalling a long queue. Only the first item in a
/// batch pays [kColdStartBudget].
///
/// Measured on a Pixel 9a with Qwen 3.5 resident: a screening question is
/// around 145 prompt tokens and comes back in nine seconds, which left the old
/// fifteen-second budget with almost nothing in hand — a slightly longer
/// notification timed out, and a timeout here means no opinion at all.
const Duration kWarmBudget = Duration(seconds: 30);

/// With the app closed there is nobody waiting, so a slow answer still beats no
/// answer.
const Duration kBackgroundTimeout = Duration(seconds: 180);

/// How long an answer keeps the engine "warm" for budgeting purposes. Tara
/// Core's own idle unload is the thing being tracked, so this is deliberately
/// shorter than any reasonable setting for it.
const Duration _kWarmFor = Duration(minutes: 2);

/// Talks to the native bridge. Safe to call from the UI isolate and from the
/// headless background isolate — the channel is registered on both engines.
class LocalAi {
  /// When a generation last succeeded, used to tell a cold call from a warm one.
  static DateTime? _lastAnswer;

  /// The budget for the next call: generous if the model probably has to load,
  /// tight if it answered a moment ago.
  static Duration get _budget {
    final last = _lastAnswer;
    if (last == null) return kColdStartBudget;
    return DateTime.now().difference(last) < _kWarmFor
        ? kWarmBudget
        : kColdStartBudget;
  }

  /// What this device can run right now. Never throws.
  static Future<Map<LocalAiBackend, LocalAiStatus>> probe() async {
    try {
      final raw = await _channel.invokeMapMethod<String, String>('probe') ?? {};
      return {
        for (final b in LocalAiBackend.values)
          b: LocalAiStatus((raw[b.id] ?? '') == 'available', raw[b.id] ?? 'unknown')
      };
    } catch (e) {
      return {
        for (final b in LocalAiBackend.values) b: LocalAiStatus(false, 'error:$e')
      };
    }
  }

  /// One completion. Returns null when the backend could not answer in time,
  /// which the caller must treat as "no opinion" rather than as a verdict.
  ///
  /// The timeout is not a formality. Measured on a Pixel 9a, a warm engine
  /// answers this kind of question in 0.5-1.5s, but a cold one — no model
  /// resident, or a different model resident — spends 30-120s loading first.
  /// Nobody should watch a spinner for that, so a slow answer is treated as no
  /// answer and the payment goes to the review inbox instead.
  static Future<String?> generate({
    required LocalAiBackend backend,
    required String prompt,
    int maxTokens = 24,
    double temperature = 0,
    Duration? timeout,
    List<String>? choices,
  }) async {
    final budget = timeout ?? _budget;
    // Twice, because asking again is nearly free and losing the answer is not.
    //
    // Observed on the device: a question sent straight after a successful one
    // came back in seventy milliseconds with "llama_decode failed on prompt",
    // and the same question asked a moment later was answered normally. The
    // engine needs a breath between generations, and a capture that goes
    // unread because of that is an advert left sitting in the inbox.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final reply = await _channel.invokeMethod<String>('generate', {
          'backend': backend.id,
          'prompt': prompt,
          'maxTokens': maxTokens,
          'temperature': temperature,
          // Tara Core turns this into a grammar, so the reply is exactly one of
          // these strings and there is nothing to parse.
          'choices': choices,
        }).timeout(budget);
        _lastAnswer = DateTime.now();
        return reply;
      } on TimeoutException catch (e) {
        // Out of time is out of time; asking again only spends more of it.
        debugPrint('On-device model did not answer in time: $e');
        return null;
      } catch (e) {
        debugPrint('On-device model did not answer '
            '(attempt ${attempt + 1}): $e');
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    }
    return null;
  }

  /// Asks the engine to load without generating anything.
  ///
  /// Worth doing when a screen opens that is about to ask a question. The
  /// answer is whether it succeeded, which is only worth acting on to the
  /// extent of not promising a fast first reply — a failed warm-up is not a
  /// failure, it just means the first question pays the loading time.
  static Future<bool> warmUp(LocalAiBackend backend) async {
    try {
      return await _channel
              .invokeMethod<bool>('warmUp', {'backend': backend.id}) ??
          false;
    } catch (e) {
      debugPrint('Warm-up did not finish: $e');
      return false;
    }
  }

  /// A reply to a whole conversation, arriving a piece at a time.
  ///
  /// Streaming is the difference between a usable assistant and an unusable
  /// one here. A cold engine takes fifteen to twenty seconds to load and then
  /// produces a few sentences over several more; watching that arrive is
  /// tolerable, and watching a spinner for the same wall-clock time is not.
  ///
  /// Cancelling the subscription stops the generation. Whatever arrived before
  /// that is the caller's to keep — half an answer is still worth reading.
  static Stream<String> chatStream({
    required LocalAiBackend backend,
    required List<ChatTurn> messages,
    int maxTokens = 320,
    double temperature = 0.2,
  }) {
    return _streamChannel.receiveBroadcastStream({
      'backend': backend.id,
      'messages': [
        for (final m in messages) {'role': m.role, 'content': m.content}
      ],
      'maxTokens': maxTokens,
      'temperature': temperature,
    }).map((event) => event is String ? event : '$event');
  }

  /// Stops a streamed reply from the other end, for when the subscription
  /// itself is not the thing being torn down.
  static Future<void> stopStream() async {
    try {
      await _channel.invokeMethod('stopStream');
    } catch (_) {}
  }

  /// Frees the model and any binding.
  static Future<void> release() async {
    try {
      await _channel.invokeMethod('release');
    } catch (_) {}
  }
}
