import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/card_ident.dart';
import '../core/format.dart';
import '../core/models.dart';
import 'theme.dart';

const tabular = [FontFeature.tabularFigures()];

/// `#rrggbb` → Color (grey for anything else).
Color hexColor(String? hex) {
  final h = (hex ?? '').replaceFirst('#', '');
  if (h.length == 3) {
    final v = int.tryParse(h.split('').map((c) => '$c$c').join(), radix: 16);
    if (v != null) return Color(0xFF000000 | v);
  }
  if (h.length == 6) {
    final v = int.tryParse(h, radix: 16);
    if (v != null) return Color(0xFF000000 | v);
  }
  if (h.length == 8) {
    final v = int.tryParse(h.substring(6) + h.substring(0, 6), radix: 16);
    if (v != null) return Color(v);
  }
  return const Color(0xFF8B887F);
}

enum Tone { neutral, good, warn, bad, accent }

/// A small status pill ("In 3 days", "Paid", "Overdue").
class StatusChip extends StatelessWidget {
  const StatusChip(this.label, {super.key, this.tone = Tone.neutral, this.icon});
  final String label;
  final Tone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final (bg, fg) = switch (tone) {
      Tone.good => (p.goodWash, p.goodInk),
      Tone.warn => (p.warnWash, p.warnInk),
      Tone.bad => (p.badWash, p.badInk),
      Tone.accent => (cs.primaryContainer, cs.onPrimaryContainer),
      Tone.neutral => (cs.surfaceContainerHighest, cs.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 12, color: fg), const SizedBox(width: 4)],
        // shrinks with an ellipsis rather than overflowing a narrow column
        // (large iOS text sizes, long wording such as "16 days overdue")
        Flexible(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg, fontFeatures: tabular)),
        ),
      ]),
    );
  }
}

/// Small upper-case label above a figure.
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {super.key, this.color});
  final String text;
  final Color? color;
  @override
  Widget build(BuildContext context) => Text(
        text.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          letterSpacing: 0.6,
          fontWeight: FontWeight.w700,
          color: color ?? LedgerPalette.of(context).muted,
        ),
      );
}

/// A rupee amount in tabular figures.
class Money extends StatelessWidget {
  const Money(this.amount, {super.key, this.size = 15, this.weight = FontWeight.w600, this.color, this.approx = false});
  final double amount;
  final double size;
  final FontWeight weight;
  final Color? color;
  final bool approx;
  @override
  Widget build(BuildContext context) => Text(
        approx ? fmtApprox(amount) : fmtInr(amount),
        style: TextStyle(fontSize: size, fontWeight: weight, color: color, fontFeatures: tabular),
      );
}

/// A bordered panel — the web app's `.panel`.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.title, this.trailing, this.subtitle, this.color});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: color ?? cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
      ),
      padding: padding,
      child: title == null
          ? child
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text(title!, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                ?trailing,
              ]),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: TextStyle(fontSize: 12.5, color: LedgerPalette.of(context).muted)),
              ],
              const SizedBox(height: 12),
              child,
            ]),
    );
  }
}

/// A coloured dot for a card.
class Swatch extends StatelessWidget {
  const Swatch(this.color, {super.key, this.size = 10});
  final String? color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: hexColor(color), borderRadius: BorderRadius.circular(size / 3)),
      );
}

/// "Amazon Pay ICICI ••1234", with the last four quieter.
class CardName extends StatelessWidget {
  const CardName(this.card, {super.key, this.style, this.maxLines = 1});
  final LedgerCard? card;
  final TextStyle? style;
  final int maxLines;
  @override
  Widget build(BuildContext context) {
    final id = cardIdent(card);
    final base = style ?? DefaultTextStyle.of(context).style.copyWith(fontWeight: FontWeight.w600);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: card == null ? 'Unknown card' : id.name),
        if (id.last4.isNotEmpty)
          TextSpan(
            text: '  ••${id.last4}',
            style: TextStyle(color: LedgerPalette.of(context).muted, fontWeight: FontWeight.w500, fontFeatures: tabular),
          ),
      ]),
      style: base,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Which card networks have a logo file bundled in `assets/logos/`
/// (`visa.png`, `mastercard.png`, …; see the README there). Read once from the
/// asset manifest; until it is read (a moment at start) the word mark shows.
abstract final class NetworkLogos {
  static final ValueNotifier<Map<String, String>?> paths = ValueNotifier(null);
  static Future<void>? _loading;

  static void ensureLoaded() {
    _loading ??= () async {
      final found = <String, String>{};
      try {
        final assets = (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets().toSet();
        for (final k in CardNetwork.keys) {
          for (final ext in const ['png', 'webp', 'jpg', 'jpeg']) {
            // inside a host app the package's assets sit under packages/card_ledger/;
            // in the package's own tests it is the root package
            final p = ['packages/card_ledger/assets/logos/$k.$ext', 'assets/logos/$k.$ext'].where(assets.contains).firstOrNull;
            if (p != null) {
              found[k] = p;
              break;
            }
          }
        }
      } catch (_) {
        // no manifest: word marks it is
      }
      paths.value = found;
    }();
  }
}

/// The card network: its official logo on a small white plate when the file
/// is bundled (so one file reads in the light and the dark theme), otherwise
/// its word mark ("VISA", "AMEX").
class NetworkMark extends StatelessWidget {
  const NetworkMark(this.card, {super.key, this.height = 13});
  final LedgerCard? card;

  /// The logo's height; the plate adds a little around it.
  final double height;

  @override
  Widget build(BuildContext context) {
    final n = cardNetwork(card);
    if (n.key.isEmpty) return const SizedBox.shrink();
    NetworkLogos.ensureLoaded();
    final cs = Theme.of(context).colorScheme;
    final word = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(4), border: Border.all(color: cs.outline)),
      child: Text(
        CardNetwork.mark(n.key),
        style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.3, color: cs.onSurfaceVariant),
      ),
    );
    return Semantics(
      label: 'Card network: ${CardNetwork.label(n.key)}',
      excludeSemantics: true,
      child: ValueListenableBuilder(
        valueListenable: NetworkLogos.paths,
        builder: (context, paths, _) {
          final path = paths?[n.key];
          if (path == null) return word;
          // Amex's mark is a square box: at the wide marks' height its lettering
          // would be unreadable, so it stands taller
          final h = n.key == 'amex' ? height * 1.5 : height;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: LedgerPalette.of(context).border),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: height * 4.5),
              child: Image.asset(
                path,
                height: h,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => Text(
                  CardNetwork.mark(n.key),
                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0.3, color: Colors.grey.shade800),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A progress bar on a track. [pct] 0–100.
class Meter extends StatelessWidget {
  const Meter({super.key, required this.pct, required this.color, this.height = 6});
  final double pct;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) {
    final p = LedgerPalette.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: Container(
        height: height,
        width: double.infinity,
        color: p.track,
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: pct.clamp(0, 100) / 100,
          heightFactor: 1,
          child: ColoredBox(color: color),
        ),
      ),
    );
  }
}

/// A label / value row.
class KV extends StatelessWidget {
  const KV(this.label, this.value, {super.key, this.valueWidget});
  final String label;
  final String value;
  final Widget? valueWidget;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 5, child: Text(label, style: TextStyle(color: LedgerPalette.of(context).muted, fontSize: 13.5))),
          const SizedBox(width: 12),
          Flexible(
            flex: 7,
            child: valueWidget ??
                Text(value, textAlign: TextAlign.right, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, fontFeatures: tabular)),
          ),
        ]),
      );
}

class Hint extends StatelessWidget {
  const Hint(this.text, {super.key, this.color});
  final String text;
  final Color? color;
  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: 12.5, height: 1.35, color: color ?? LedgerPalette.of(context).muted));
}

/// An empty list or panel, said plainly.
class EmptyNote extends StatelessWidget {
  const EmptyNote(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(children: [
          if (icon != null) ...[Icon(icon, size: 32, color: LedgerPalette.of(context).faint), const SizedBox(height: 8)],
          Text(text, textAlign: TextAlign.center, style: TextStyle(color: LedgerPalette.of(context).muted)),
        ]),
      );
}

/// A confirmation dialog. Returns true when confirmed.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  bool destructive = false,
}) async {
  final p = LedgerPalette.of(context);
  final platform = Theme.of(context).platform;
  if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
    // the system alert: Cancel on the left, the action on the right (red when it destroys)
    final r = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Padding(padding: const EdgeInsets.only(top: 4), child: Text(message)),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          CupertinoDialogAction(
            isDestructiveAction: destructive,
            isDefaultAction: !destructive,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return r == true;
  }
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(message)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: p.bad, foregroundColor: Colors.white) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return r == true;
}

/// A short message at the bottom, with an optional undo.
void toast(BuildContext context, String message, {VoidCallback? undo, String undoLabel = 'Undo'}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(message),
    duration: Duration(seconds: undo == null ? 3 : 6),
    action: undo == null ? null : SnackBarAction(label: undoLabel, onPressed: undo),
  ));
}

/// Section heading inside a scrolling page.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key, this.trailing, this.padding = const EdgeInsets.fromLTRB(4, 20, 4, 8)});
  final String text;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) => Padding(
        padding: padding,
        child: Row(children: [
          Expanded(child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
          ?trailing,
        ]),
      );
}

/// "Tue, 24 Dec 2025".
String fmtDayHeading(String iso) {
  final d = parseIso(iso);
  if (d == null) return iso;
  const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${wd[d.weekday - 1]}, ${d.day} ${kMonths[d.month - 1]} ${d.year}';
}

/// Lenient rupee entry: "1,23,456.50" → 123456.5.
double? parseRupees(String s) {
  final t = s.replaceAll(RegExp(r'[₹,\s]'), '');
  if (t.isEmpty) return null;
  return double.tryParse(t);
}

String inputAmount(double? v) {
  if (v == null || v == 0) return '';
  return v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
}
