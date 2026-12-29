/// Storing a conversation, and deciding what the model gets to see of it.
///
/// The assembly of a prompt lives here rather than in the screen because it is
/// the part that can be wrong in a way nobody notices: a turn quietly dropped,
/// or the briefing left off, produces an answer that still reads fine and is
/// about nothing. [promptFor] is pure so it can be tested on its own.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/chat_grounding.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';

/// The box holding every turn of every conversation.
const String kChatBoxName = 'chat_messages';

/// Which conversation is on screen. Kept outside the box so that starting a
/// new chat survives a restart without writing an empty record to stand for it.
const String kChatThreadKey = 'chat_current_thread';

/// How many turns go back to the model whole, before [recall] takes over.
const int kChatRecentTurns = 10;

/// What one reply may run to.
///
/// Long enough for three or four sentences and a short list. A larger budget
/// on a 2B model mostly buys repetition, and every token is time the person
/// spends watching.
const int kChatReplyTokens = 320;

/// Not zero. Screening wants the single likeliest label and nothing else;
/// prose generated at zero reads like a form letter and gets stuck repeating
/// itself. Low enough that figures are still copied rather than improvised.
const double kChatTemperature = 0.2;

class ChatService {
  ChatService(this._box, this._prefs);

  final Box<ChatMessageModel> _box;
  final SharedPreferences _prefs;

  /// Every turn of one conversation, oldest first.
  List<ChatMessageModel> turns(String threadId) {
    final all = _box.values.where((m) => m.threadId == threadId).toList();
    all.sort((a, b) => a.at.compareTo(b.at));
    return all;
  }

  /// Conversations that have something in them, newest first.
  List<String> threads() {
    final latest = <String, DateTime>{};
    for (final m in _box.values) {
      final seen = latest[m.threadId];
      if (seen == null || m.at.isAfter(seen)) latest[m.threadId] = m.at;
    }
    final ids = latest.keys.toList()
      ..sort((a, b) => latest[b]!.compareTo(latest[a]!));
    return ids;
  }

  /// The conversation on screen, started if there is not one yet.
  String currentThread() {
    final held = _prefs.getString(kChatThreadKey);
    if (held != null && held.isNotEmpty) return held;
    final started = _newId();
    _prefs.setString(kChatThreadKey, started);
    return started;
  }

  /// Begins a fresh conversation. The old one is kept and still searchable;
  /// it simply stops being in front of the model.
  Future<String> startNewThread() async {
    final id = _newId();
    await _prefs.setString(kChatThreadKey, id);
    return id;
  }

  Future<void> switchTo(String threadId) =>
      _prefs.setString(kChatThreadKey, threadId);

  Future<ChatMessageModel> record({
    required String threadId,
    required String role,
    required String text,
    String? groundedOn,
    bool incomplete = false,
  }) async {
    final message = ChatMessageModel.of(
      id: _newId(),
      threadId: threadId,
      role: role,
      text: text,
      at: DateTime.now(),
      groundedOn: groundedOn,
      incomplete: incomplete,
    );
    await _box.put(message.id, message);
    return message;
  }

  Future<void> replace(ChatMessageModel message) =>
      _box.put(message.id, message);

  Future<void> deleteThread(String threadId) async {
    final ids = [
      for (final m in _box.values)
        if (m.threadId == threadId) m.id
    ];
    await _box.deleteAll(ids);
  }

  Future<void> clearEverything() async {
    await _box.clear();
    await _prefs.remove(kChatThreadKey);
  }

  int get storedTurns => _box.length;

  /// Builds the conversation handed to the engine.
  ///
  /// Order matters and is deliberate: the figures first as a system turn, then
  /// anything worth recalling from earlier, then the recent exchange, then the
  /// question. A model that meets the question before the figures tends to
  /// answer from whatever it already believes about money in general.
  ///
  /// [history] is the thread as stored, oldest first, NOT including the
  /// question being asked.
  static List<ChatTurn> promptFor({
    required FinancialSnapshot snapshot,
    required List<ChatMessageModel> history,
    required String question,
    AiNamePolicy names = AiNamePolicy.named,
    int recentTurns = kChatRecentTurns,
  }) {
    final facts = factsFor(snapshot, question, names: names);
    final turns = <ChatTurn>[ChatTurn(kChatRoleSystem, systemPromptFor(facts))];

    final recent = history.length <= recentTurns
        ? history
        : history.sublist(history.length - recentTurns);
    final older = history.length <= recentTurns
        ? const <ChatMessageModel>[]
        : history.sublist(0, history.length - recentTurns);

    final note = recalledNote(older, question);
    if (note.isNotEmpty) {
      turns.add(ChatTurn(kChatRoleSystem, note));
    }

    for (final turn in recentForPrompt(recent)) {
      turns.add(ChatTurn(turn.role, turn.text));
    }
    // Payments matching this question ride with the question, not with the
    // figures, so that the system turn is byte-identical on every turn of a
    // conversation and the engine can reuse the prefill it already did for it.
    turns.add(ChatTurn(
      kChatRoleUser,
      facts.matched.isEmpty ? question : '$question\n\n${facts.matched}',
    ));
    return turns;
  }

  /// Which queries the next answer will be built from, for showing alongside it.
  static String sourcesFor(FinancialSnapshot snapshot, String question) =>
      factsFor(snapshot, question).source;

  static int _counter = 0;
  String _newId() =>
      '${DateTime.now().millisecondsSinceEpoch}-${_counter++}';
}

/// Opened in main() alongside the other boxes.
final chatBoxProvider = Provider<Box<ChatMessageModel>>(
  (ref) => Hive.box<ChatMessageModel>(kChatBoxName),
);

final chatServiceProvider = FutureProvider<ChatService>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  return ChatService(ref.watch(chatBoxProvider), prefs);
});

/// Rebuilds whenever the box changes, so a new turn appears without the screen
/// having to be told about it.
///
/// Emits once up front as well. Watching a Hive box only reports changes, so
/// without that first read the screen opened on an empty conversation and
/// stayed that way until something was typed — the turns were in the box the
/// whole time, and the box simply had nothing new to announce.
final chatTurnsProvider =
    StreamProvider.family<List<ChatMessageModel>, String>((ref, threadId) {
  final box = ref.watch(chatBoxProvider);
  List<ChatMessageModel> read() {
    final all = box.values.where((m) => m.threadId == threadId).toList();
    all.sort((a, b) => a.at.compareTo(b.at));
    return all;
  }

  return () async* {
    yield read();
    await for (final _ in box.watch()) {
      yield read();
    }
  }();
});

/// How a reply is coming along, for the screen to draw.
@immutable
class ChatProgress {
  const ChatProgress({
    this.streaming = false,
    this.text = '',
    this.error,
    this.waitingToStart = false,
  });

  /// A reply is being produced.
  final bool streaming;

  /// What has arrived so far.
  final String text;

  final String? error;

  /// Asked, but nothing has come back yet — which on a cold engine is fifteen
  /// to twenty seconds of model loading and needs saying out loud.
  final bool waitingToStart;

  ChatProgress copyWith({
    bool? streaming,
    String? text,
    String? error,
    bool clearError = false,
    bool? waitingToStart,
  }) =>
      ChatProgress(
        streaming: streaming ?? this.streaming,
        text: text ?? this.text,
        error: clearError ? null : (error ?? this.error),
        waitingToStart: waitingToStart ?? this.waitingToStart,
      );
}
