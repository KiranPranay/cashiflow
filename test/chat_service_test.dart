import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';

/// What the engine is shown for one question. The failures that matter here
/// are invisible from the outside: a prompt missing its figures still produces
/// a confident paragraph, it is just a paragraph about nothing.
void main() {
  final snapshot = FinancialSnapshot(
    accounts: [
      AccountModel(
        id: 'hdfc',
        name: 'HDFC Savings',
        type: 'Bank',
        balance: 0,
        openingBalance: 1234,
      ),
    ],
    transactions: const [],
    categories: const [],
    loans: const [],
    asOf: DateTime(2026, 12, 29),
  );

  ChatMessageModel turn(String role, String text, int day) =>
      ChatMessageModel.of(
        id: '$day',
        threadId: 't',
        role: role,
        text: text,
        at: DateTime(2026, 12, day),
      );

  List<ChatTurn> build({
    List<ChatMessageModel> history = const [],
    String question = 'what is my balance',
  }) =>
      ChatService.promptFor(
        snapshot: snapshot,
        history: history,
        question: question,
      );

  group('the figures come before the question', () {
    test('the first turn is the system turn, and it holds the figures', () {
      final prompt = build();
      expect(prompt.first.role, kChatRoleSystem);
      expect(prompt.first.content, contains('HDFC Savings: 1234.00'));
      expect(prompt.first.content, contains('Never invent'));
    });

    test('the question is last', () {
      final prompt = build(question: 'what is my balance');
      expect(prompt.last.role, kChatRoleUser);
      expect(prompt.last.content, 'what is my balance');
    });

    test('a bare question still carries the briefing', () {
      // The failure to avoid: an empty history short-circuiting the assembly
      // and the first question of a conversation being answered from nothing.
      expect(build(history: const []).length, greaterThanOrEqualTo(2));
      expect(build(history: const []).first.content, contains('TODAY'));
    });
  });

  group('how much of the conversation is replayed', () {
    test('a short conversation goes back whole', () {
      final history = [
        turn(kChatRoleUser, 'hello', 1),
        turn(kChatRoleAssistant, 'hello back', 2),
      ];
      final prompt = build(history: history);
      expect(prompt.map((t) => t.content), containsAll(['hello', 'hello back']));
    });

    test('roles are preserved, so the model can tell who said what', () {
      final prompt = build(history: [
        turn(kChatRoleUser, 'my question', 1),
        turn(kChatRoleAssistant, 'my answer', 2),
      ]);
      final roles = {
        for (final t in prompt)
          if (t.content == 'my question') 'q' else if (t.content == 'my answer') 'a'
      };
      expect(roles, isNotEmpty);
      expect(
        prompt.firstWhere((t) => t.content == 'my answer').role,
        kChatRoleAssistant,
      );
    });

    test('a long conversation is cut down, newest kept', () {
      final history = [
        for (var i = 1; i <= 28; i++)
          turn(i.isEven ? kChatRoleAssistant : kChatRoleUser, 'turn $i', i)
      ];
      final prompt = build(history: history, question: 'and now');
      final texts = prompt.map((t) => t.content).toList();
      expect(texts.any((t) => t == 'turn 28'), isTrue);
      expect(texts.any((t) => t == 'turn 1'), isFalse);
    });

    test('an older turn that matches the question is recalled', () {
      final history = [
        turn(kChatRoleAssistant, 'November groceries came to 4200', 1),
        for (var i = 2; i <= 20; i++) turn(kChatRoleUser, 'unrelated $i', i),
      ];
      final prompt = build(history: history, question: 'the groceries figure');
      final recalled = prompt.where((t) =>
          t.role == kChatRoleSystem && t.content.contains('Earlier in this'));
      expect(recalled, hasLength(1));
      expect(recalled.single.content, contains('4200'));
    });

    test('nothing is recalled when nothing matches', () {
      final history = [
        for (var i = 1; i <= 20; i++) turn(kChatRoleUser, 'unrelated $i', i),
      ];
      final prompt = build(history: history, question: 'photosynthesis');
      expect(
        prompt.where((t) => t.content.contains('Earlier in this')),
        isEmpty,
      );
    });
  });

  group('what a reply is allowed to cost', () {
    test('the reply budget leaves room for a few sentences', () {
      expect(kChatReplyTokens, greaterThanOrEqualTo(200));
    });

    test('generation is not at zero temperature', () {
      // Zero is right for picking one label out of a list, which is what
      // screening does. Prose at zero gets stuck repeating itself.
      expect(kChatTemperature, greaterThan(0));
      // ...but low enough that a figure is copied rather than improvised.
      expect(kChatTemperature, lessThan(0.5));
    });
  });
}
