/// Driving one conversation: asking, streaming the reply back, and storing it.
///
/// The screen draws what is here and nothing more. Keeping the sequencing out
/// of the widget matters because the hard part is not the layout — it is that
/// a reply arrives over tens of seconds, can be stopped halfway, and must end
/// up stored exactly once whichever way it finishes.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/data/services/ai_export_service.dart';
import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/chat_reply.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';

class ChatController extends StateNotifier<ChatProgress> {
  ChatController(this._ref) : super(const ChatProgress());

  final Ref _ref;
  StreamSubscription<String>? _listening;

  /// Which engine answers, or null when none is switched on.
  LocalAiBackend? get backend {
    final settings = _ref.read(userSettingsStreamProvider).valueOrNull;
    return LocalAiBackend.fromId(settings?.localAiBackend);
  }

  /// Starts the engine loading so the first question does not have to.
  Future<void> warm() async {
    final engine = backend;
    if (engine == null) return;
    await LocalAi.warmUp(engine);
  }

  Future<void> ask(String question) async {
    final text = question.trim();
    if (text.isEmpty || state.streaming) return;

    final engine = backend;
    if (engine == null) {
      state = state.copyWith(
        error: 'No on-device engine is switched on. Choose one under '
            'Settings, and nothing will leave your phone.',
      );
      return;
    }

    final service = await _ref.read(chatServiceProvider.future);
    final threadId = service.currentThread();
    final history = service.turns(threadId);
    final snapshot = _ref.read(financialSnapshotProvider);

    await service.record(
      threadId: threadId,
      role: kChatRoleUser,
      text: text,
    );

    final prompt = ChatService.promptFor(
      snapshot: snapshot,
      history: history,
      question: text,
    );
    final sources = ChatService.sourcesFor(snapshot, text);

    state = const ChatProgress(streaming: true, waitingToStart: true);

    final buffer = StringBuffer();
    // Saved exactly once, whichever way this ends: finished, stopped, or
    // failed. An answer stored twice is worse than one stored late, because
    // the duplicate goes into the next prompt as well.
    var saved = false;
    Future<void> finish({bool incomplete = false, String? error}) async {
      if (saved) return;
      saved = true;
      // Stored as the reader sees it. Keeping the raw text would put the
      // model's own working back into the next prompt, where it reads as
      // something the assistant said out loud.
      final raw = buffer.toString();
      final written = visibleAnswer(raw);
      if (written.isNotEmpty) {
        await service.record(
          threadId: threadId,
          role: kChatRoleAssistant,
          text: written,
          groundedOn: sources,
          incomplete: incomplete,
        );
      } else if (raw.trim().isNotEmpty) {
        // It talked for its whole allowance without finishing a thought. Asked
        // what was owed on the cards it used all 320 tokens inside one
        // reasoning block and never reached an answer, and because there was
        // nothing fit to show, the screen showed nothing at all: the question
        // sitting there and silence under it. Say what happened instead.
        await service.record(
          threadId: threadId,
          role: kChatRoleAssistant,
          text: 'It thought about this for as long as it is allowed and never '
              'reached an answer. Ask again, or ask for one thing at a time.',
          groundedOn: sources,
          incomplete: true,
        );
      }
      if (mounted) state = ChatProgress(error: error);
    }

    _listening = LocalAi.chatStream(
      backend: engine,
      messages: prompt,
      maxTokens: kChatReplyTokens,
      temperature: kChatTemperature,
    ).listen(
      (piece) {
        buffer.write(piece);
        if (mounted) {
          final shown = visibleAnswer(buffer.toString());
          state = state.copyWith(
            text: shown,
            // A reasoning model opens a think block first, so there can be
            // plenty arriving and nothing yet to read. Still thinking, and the
            // screen should keep saying so.
            waitingToStart: shown.isEmpty,
          );
        }
      },
      onError: (Object e) {
        debugPrint('CashiChat: reply failed: $e');
        finish(
          incomplete: true,
          error: buffer.isEmpty
              ? 'The on-device model could not answer. It may still be '
                  'loading — try again in a moment.'
              : 'The answer stopped early.',
        );
      },
      onDone: () => finish(),
      cancelOnError: true,
    );
  }

  /// Stops a reply in progress. What arrived is kept and marked unfinished.
  Future<void> stop() async {
    await _listening?.cancel();
    _listening = null;
    await LocalAi.stopStream();
  }

  Future<void> startNewConversation() async {
    await stop();
    final service = await _ref.read(chatServiceProvider.future);
    await service.startNewThread();
    if (mounted) state = const ChatProgress();
  }

  void dismissError() {
    if (mounted) state = state.copyWith(clearError: true);
  }

  @override
  void dispose() {
    _listening?.cancel();
    super.dispose();
  }
}

final chatControllerProvider =
    StateNotifierProvider<ChatController, ChatProgress>(
  (ref) => ChatController(ref),
);

/// The conversation on screen.
final currentThreadProvider = FutureProvider<String>((ref) async {
  final service = await ref.watch(chatServiceProvider.future);
  return service.currentThread();
});
