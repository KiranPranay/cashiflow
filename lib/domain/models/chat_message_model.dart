import 'package:hive/hive.dart';

import 'package:cashi_flow/domain/chat_memory.dart';

part 'chat_message_model.g.dart';

/// One line of a conversation, stored so it can be read back and searched.
///
/// The vector travels with the text rather than being recomputed on load. A
/// thousand turns would otherwise be a thousand embeddings on every cold
/// start, which is work done over and over for an answer that cannot change.
@HiveType(typeId: 5)
class ChatMessageModel extends HiveObject implements Recallable {
  @HiveField(0)
  final String id;

  /// Which conversation this belongs to. A new chat gets a new id, so the
  /// history of one is not dragged into the context of another.
  @HiveField(1)
  final String threadId;

  /// 'user' or 'assistant'. The system prompt is rebuilt from the ledger on
  /// every turn and is deliberately not stored: it would be stale by the time
  /// anybody read it back, and it holds figures that belong to the ledger.
  @HiveField(2)
  final String role;

  @HiveField(3)
  final String text;

  @HiveField(4)
  @override
  final DateTime at;

  /// The vector this text hashes to, for [recall].
  @HiveField(5)
  @override
  final List<double> vector;

  /// Which query the answer was built from, when it was built from one.
  ///
  /// Kept so an answer can say where its figures came from. An assistant that
  /// states a number without being able to name its source is indistinguishable
  /// from one that made the number up.
  @HiveField(6)
  final String? groundedOn;

  /// Set when the turn did not complete — the model timed out, or was stopped.
  /// The text written so far is kept either way; half an answer is still worth
  /// reading, as long as it is not presented as a whole one.
  @HiveField(7, defaultValue: false)
  final bool incomplete;

  ChatMessageModel({
    required this.id,
    required this.threadId,
    required this.role,
    required this.text,
    required this.at,
    required this.vector,
    this.groundedOn,
    this.incomplete = false,
  });

  /// Builds a turn and its vector together, so the two cannot disagree.
  factory ChatMessageModel.of({
    required String id,
    required String threadId,
    required String role,
    required String text,
    required DateTime at,
    String? groundedOn,
    bool incomplete = false,
  }) =>
      ChatMessageModel(
        id: id,
        threadId: threadId,
        role: role,
        text: text,
        at: at,
        vector: embed(text),
        groundedOn: groundedOn,
        incomplete: incomplete,
      );

  bool get isUser => role == kChatRoleUser;
  bool get isAssistant => role == kChatRoleAssistant;

  ChatMessageModel copyWith({
    String? text,
    String? groundedOn,
    bool? incomplete,
  }) =>
      ChatMessageModel(
        id: id,
        threadId: threadId,
        role: role,
        text: text ?? this.text,
        at: at,
        // Recomputed when the text changes: a vector that describes an earlier
        // draft of the same turn is worse than no vector, because it still
        // matches things.
        vector: text == null ? vector : embed(text),
        groundedOn: groundedOn ?? this.groundedOn,
        incomplete: incomplete ?? this.incomplete,
      );
}

/// Roles, matching the three Tara Core accepts.
const String kChatRoleSystem = 'system';
const String kChatRoleUser = 'user';
const String kChatRoleAssistant = 'assistant';
