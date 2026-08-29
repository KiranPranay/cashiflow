/// Shared handling for anything that removes the user's data.
///
/// Every destructive action in the app goes through here so they all behave
/// the same way: ask first in plain language, then leave a countdown the user
/// can cancel. Several delete buttons used to fire the moment they were
/// tapped, with no way back.
library;

import 'dart:async';

import 'package:flutter/material.dart';

/// How long the undo bar stays up.
const Duration kUndoWindow = Duration(seconds: 6);

/// Asks before removing something. Returns true only if the user said yes.
///
/// [message] should say plainly what disappears, in words a non-technical
/// reader understands.
Future<bool> confirmDelete(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Delete',
  String cancelLabel = 'Keep it',
  bool permanent = false,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final answer = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message),
          if (permanent) ...[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'This one cannot be undone.',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: scheme.error),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancelLabel)),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return answer ?? false;
}

/// Shows the countdown bar that lets the user put back what they just removed.
///
/// [onUndo] runs only if they tap Undo before the timer runs out.
void showUndoBar(
  BuildContext context, {
  required String message,
  required Future<void> Function() onUndo,
  Duration window = kUndoWindow,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      duration: window,
      behavior: SnackBarBehavior.floating,
      content: _UndoBar(
        message: message,
        window: window,
        onUndo: () async {
          messenger.hideCurrentSnackBar();
          await onUndo();
        },
      ),
    ),
  );
}

/// Asks, removes, then offers a timed undo — the whole flow in one call.
///
/// Returns true when the removal went ahead (the user may still undo it).
Future<bool> confirmAndDelete(
  BuildContext context, {
  required String title,
  required String message,
  required String undoMessage,
  required Future<void> Function() onDelete,
  required Future<void> Function() onUndo,
  String confirmLabel = 'Delete',
  Duration window = kUndoWindow,
}) async {
  final ok = await confirmDelete(
    context,
    title: title,
    message: message,
    confirmLabel: confirmLabel,
  );
  if (!ok) return false;

  await onDelete();
  if (context.mounted) {
    showUndoBar(context, message: undoMessage, onUndo: onUndo, window: window);
  }
  return true;
}

/// Snackbar body showing how long is left to change your mind.
class _UndoBar extends StatefulWidget {
  final String message;
  final Duration window;
  final VoidCallback onUndo;

  const _UndoBar({
    required this.message,
    required this.window,
    required this.onUndo,
  });

  @override
  State<_UndoBar> createState() => _UndoBarState();
}

class _UndoBarState extends State<_UndoBar> {
  late int _left = widget.window.inSeconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _left = _left > 0 ? _left - 1 : 0);
      if (_left == 0) t.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.window.inSeconds;
    return Row(
      children: [
        Expanded(child: Text(widget.message)),
        const SizedBox(width: 12),
        SizedBox(
          width: 26,
          height: 26,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                value: total == 0 ? 0 : _left / total,
                strokeWidth: 2,
              ),
              Text('$_left', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
        TextButton(onPressed: widget.onUndo, child: const Text('Undo')),
      ],
    );
  }
}
