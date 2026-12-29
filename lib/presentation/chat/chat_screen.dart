import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/data/services/chat_service.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/presentation/chat/chat_controller.dart';

/// Asking about your own money, in words, with nothing leaving the phone.
///
/// The list is reversed rather than scrolled: a reply arrives a few characters
/// at a time over tens of seconds, and a controller chasing the bottom of a
/// growing list fights the user every time they scroll up to read what was
/// said earlier.
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // Loading the model takes fifteen to twenty seconds on this phone. Started
    // now, it is usually ready by the time anybody has finished typing.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(chatControllerProvider.notifier).warm();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    await ref.read(chatControllerProvider.notifier).ask(text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = ref.watch(chatControllerProvider);
    final thread = ref.watch(currentThreadProvider).valueOrNull;
    final turns = thread == null
        ? const <ChatMessageModel>[]
        : ref.watch(chatTurnsProvider(thread)).valueOrNull ??
            const <ChatMessageModel>[];
    final engine = ref.read(chatControllerProvider.notifier).backend;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ask about your money'),
        actions: [
          if (turns.isNotEmpty)
            IconButton(
              tooltip: 'Start a new conversation',
              icon: const Icon(Icons.add_comment_outlined),
              onPressed: () async {
                await ref
                    .read(chatControllerProvider.notifier)
                    .startNewConversation();
                ref.invalidate(currentThreadProvider);
              },
            ),
        ],
      ),
      body: Column(
        children: [
          if (engine == null) _NoEngine(scheme: scheme),
          if (progress.error != null)
            MaterialBanner(
              backgroundColor: scheme.errorContainer,
              content: Text(progress.error!,
                  style: TextStyle(color: scheme.onErrorContainer)),
              actions: [
                TextButton(
                  onPressed: ref.read(chatControllerProvider.notifier).dismissError,
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          Expanded(
            child: turns.isEmpty && !progress.streaming
                ? _Empty(onPick: (q) {
                    _input.text = q;
                    _send();
                  })
                : ListView(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    children: [
                      if (progress.streaming)
                        _Bubble(
                          text: progress.waitingToStart
                              ? 'Thinking. The model may be loading, which '
                                  'takes a few seconds the first time.'
                              : progress.text,
                          fromUser: false,
                          muted: progress.waitingToStart,
                        ),
                      for (final turn in turns.reversed)
                        _Bubble(
                          text: turn.text,
                          fromUser: turn.isUser,
                          groundedOn: turn.groundedOn,
                          incomplete: turn.incomplete,
                        ),
                    ],
                  ),
          ),
          _Composer(
            controller: _input,
            focus: _focus,
            streaming: progress.streaming,
            enabled: engine != null,
            onSend: _send,
            onStop: ref.read(chatControllerProvider.notifier).stop,
          ),
        ],
      ),
    );
  }
}

class _NoEngine extends StatelessWidget {
  const _NoEngine({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: scheme.secondaryContainer,
      padding: const EdgeInsets.all(12),
      child: Text(
        'This needs an on-device model. Switch one on under Settings → How '
        'payments are sorted. Your figures never leave the phone either way.',
        style: TextStyle(fontSize: 12, color: scheme.onSecondaryContainer),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onPick});

  final void Function(String) onPick;

  static const _suggestions = [
    'What have I got across my accounts?',
    'How much do I owe on my cards?',
    'What falls due in the next month?',
    'How did this month compare with last?',
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 24),
        Icon(Icons.forum_outlined, size: 44, color: scheme.primary),
        const SizedBox(height: 16),
        Text(
          'Ask in your own words',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          'Answers are worked out by the app from your own ledger, then put '
          'into words by a model running on this phone. Nothing is sent '
          'anywhere.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 24),
        for (final s in _suggestions)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              onPressed: () => onPick(s),
              child: Text(s, textAlign: TextAlign.center),
            ),
          ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.text,
    required this.fromUser,
    this.groundedOn,
    this.incomplete = false,
    this.muted = false,
  });

  final String text;
  final bool fromUser;
  final String? groundedOn;
  final bool incomplete;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: fromUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: fromUser ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(fromUser ? 16 : 4),
            bottomRight: Radius.circular(fromUser ? 4 : 16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              text.isEmpty ? '…' : text,
              style: TextStyle(
                fontSize: 14,
                height: 1.4,
                fontStyle: muted ? FontStyle.italic : FontStyle.normal,
                color: fromUser
                    ? scheme.onPrimaryContainer
                    : muted
                        ? scheme.onSurfaceVariant
                        : scheme.onSurface,
              ),
            ),
            if (incomplete)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Stopped before it finished.',
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
            // Where the figures came from. An answer that states a number
            // without being able to name its source is indistinguishable from
            // one that invented it.
            if (!fromUser && (groundedOn?.isNotEmpty ?? false))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'From: ${groundedOn!}',
                  style: TextStyle(
                    fontSize: 10,
                    fontStyle: FontStyle.italic,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focus,
    required this.streaming,
    required this.enabled,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool streaming;
  final bool enabled;
  final VoidCallback onSend;
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focus,
                enabled: enabled && !streaming,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => onSend(),
                decoration: InputDecoration(
                  hintText: enabled ? 'Ask about your money' : 'Needs a model',
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // One button, because stopping and sending are never both wanted.
            streaming
                ? IconButton.filled(
                    tooltip: 'Stop',
                    onPressed: onStop,
                    icon: const Icon(Icons.stop_rounded),
                  )
                : IconButton.filled(
                    tooltip: 'Send',
                    onPressed: enabled ? onSend : null,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
          ],
        ),
      ),
    );
  }
}
