/// The evidence behind an unconfirmed capture, on screen: the notification it
/// was read from, and what the model on the device made of it.
///
/// Every judgement about an unconfirmed payment comes down to one question:
/// what did the message actually say? Without it the user is being asked to
/// vouch for the app's reading of something they cannot see, and a promotional
/// message and a real debit look identical once both have been reduced to a
/// payee and an amount.
///
/// So the raw text is shown verbatim, selectable, and copyable. It is never
/// cleaned up or reflowed: the wording is the evidence, and a tidied version of
/// the evidence is a different thing.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// How much of the message is shown before it has to be expanded. Enough for a
/// bank SMS to be read whole, since most are shorter than this.
const int _kCollapsedLines = 4;

class SourceTextView extends StatefulWidget {
  const SourceTextView({
    super.key,
    required this.text,
    this.label = 'What the notification said',
    this.dense = false,
  });

  /// The raw notification text, as captured.
  final String text;

  final String label;

  /// Tighter spacing, for a list card rather than a dialog.
  final bool dense;

  @override
  State<SourceTextView> createState() => _SourceTextViewState();
}

class _SourceTextViewState extends State<SourceTextView> {
  bool _expanded = false;

  /// Whether the message is long enough that collapsing it hides anything.
  ///
  /// Measured rather than guessed from the character count, because a
  /// notification is often one long line that wraps to six on a phone and four
  /// on a tablet.
  bool _overflows(BoxConstraints constraints, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: style),
      maxLines: _kCollapsedLines,
      textDirection: Directionality.of(context),
    )..layout(maxWidth: constraints.maxWidth);
    return painter.didExceedMaxLines;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = widget.text.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();

    final style = TextStyle(
      fontSize: widget.dense ? 12 : 13,
      height: 1.4,
      color: scheme.onSurfaceVariant,
      // A monospaced face makes a reference number or a masked account tail
      // readable digit by digit, which is exactly what gets checked here.
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Courier', 'monospace'],
    );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(widget.dense ? 10 : 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.notifications_none_rounded,
                  size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.label,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.3,
                      color: scheme.onSurfaceVariant),
                ),
              ),
              if (!widget.dense)
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  tooltip: 'Copy the message',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: trimmed));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Message copied.')),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final overflows = _overflows(constraints, style);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    trimmed,
                    style: style,
                    maxLines: _expanded || !overflows ? null : _kCollapsedLines,
                  ),
                  if (overflows)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: InkWell(
                        onTap: () => setState(() => _expanded = !_expanded),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text(
                            _expanded ? 'Show less' : 'Show the whole message',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: scheme.primary),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// What the on-device model read a notification as, when it was asked.
///
/// Shown under the message rather than instead of it. A reading is only worth
/// anything next to the words it was made from — and it is the reason a row the
/// rules threw away is in front of the user at all, so saying nothing would
/// leave them wondering why an advert is in their inbox.
class ScreeningNoteView extends StatelessWidget {
  const ScreeningNoteView({super.key, required this.note, this.dense = false});

  final String? note;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final text = note?.trim() ?? '';
    if (text.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.only(top: dense ? 8 : 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.auto_awesome_outlined,
              size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
