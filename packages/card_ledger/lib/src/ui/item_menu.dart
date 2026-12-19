import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import 'large_title.dart';
import 'scope.dart';

/// One entry of an item's action menu.
class LedgerAction {
  const LedgerAction(this.label, this.icon, this.onSelected, {this.destructive = false, this.enabled = true});
  final String label;
  final IconData icon;
  final VoidCallback onSelected;

  /// Shown in red (deleting, for instance).
  final bool destructive;
  final bool enabled;
}

/// Actions in groups; a menu shows a separator between groups.
typedef LedgerActionGroups = List<List<LedgerAction>>;

/// Long-press [child] for its menu of [actions].
///
/// On iPhone this is the system's context menu: the item shrinks a little
/// while held, then lifts out ([preview], default [child]) above a blurred
/// screen with the actions under it. Elsewhere a Material popup menu opens
/// where the finger is. The actions are also offered to VoiceOver/TalkBack as
/// custom actions.
class LongPressMenu extends StatefulWidget {
  const LongPressMenu({super.key, required this.actions, required this.child, this.preview, this.onPreviewTap});

  /// Built when the menu opens, so it always reflects the current state.
  final LedgerActionGroups Function() actions;
  final Widget child;

  /// What is lifted above the menu. It is shown without its gestures.
  final WidgetBuilder? preview;

  /// Tapping the lifted preview closes the menu and does this (usually what a
  /// tap on the item does).
  final VoidCallback? onPreviewTap;

  @override
  State<LongPressMenu> createState() => _LongPressMenuState();
}

class _LongPressMenuState extends State<LongPressMenu> with SingleTickerProviderStateMixin {
  // runs for as long as a long press takes to be recognised
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: kLongPressTimeout,
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final Animation<double> _scale = Tween<double>(begin: 1, end: 0.965).animate(
    CurvedAnimation(
      parent: _press,
      curve: const Interval(0.3, 1, curve: Curves.easeOut),
    ),
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  Future<void> _open(Offset at) async {
    _press.reverse();
    final groups = _visible(widget.actions());
    if (groups.isEmpty) return;
    HapticFeedback.mediumImpact();
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final from = box.localToGlobal(Offset.zero) & box.size;
    if (LargeTitlePage.isApple(context)) {
      await showIosMenu(
        context,
        groups: groups,
        anchor: from,
        pointer: at,
        preview: widget.preview ?? (_) => widget.child,
        onPreviewTap: widget.onPreviewTap,
      );
    } else {
      await _showMaterialMenu(context, groups, Rect.fromCenter(center: at, width: 1, height: 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = _visible(widget.actions());
    return Semantics(
      customSemanticsActions: {
        for (final a in groups.expand((g) => g))
          if (a.enabled) CustomSemanticsAction(label: a.label): a.onSelected,
      },
      child: GestureDetector(
        onLongPressDown: (_) => _press.forward(from: 0),
        onLongPressCancel: () => _press.reverse(),
        onLongPressStart: (d) => _open(d.globalPosition),
        child: ScaleTransition(scale: _scale, child: widget.child),
      ),
    );
  }
}

LedgerActionGroups _visible(LedgerActionGroups groups) => groups.where((g) => g.isNotEmpty).toList();

/// A "•••" button that opens [actions]: an iOS menu under the button on
/// iPhone, a Material popup menu elsewhere.
class LedgerMenuButton extends StatelessWidget {
  const LedgerMenuButton({super.key, required this.actions, this.tooltip, this.icon});
  final LedgerActionGroups Function() actions;
  final String? tooltip;
  final Widget? icon;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip ?? 'More actions',
      icon: icon ?? Icon(LargeTitlePage.isApple(context) ? Icons.more_horiz : Icons.more_vert),
      onPressed: () {
        final groups = _visible(actions());
        if (groups.isEmpty) return;
        final box = context.findRenderObject() as RenderBox;
        final from = box.localToGlobal(Offset.zero) & box.size;
        if (LargeTitlePage.isApple(context)) {
          HapticFeedback.selectionClick();
          showIosMenu(context, groups: groups, anchor: from);
        } else {
          _showMaterialMenu(context, groups, from);
        }
      },
    );
  }
}

Future<void> _showMaterialMenu(BuildContext context, LedgerActionGroups groups, Rect at) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final picked = await showMenu<LedgerAction>(
    context: context,
    position: RelativeRect.fromRect(at, Offset.zero & overlay.size),
    items: [
      for (var i = 0; i < groups.length; i++) ...[
        if (i > 0) const PopupMenuDivider(),
        for (final a in groups[i])
          PopupMenuItem(
            value: a,
            enabled: a.enabled,
            child: Row(
              children: [
                Icon(a.icon, size: 20, color: a.destructive ? Theme.of(context).colorScheme.error : null),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(a.label, style: a.destructive ? TextStyle(color: Theme.of(context).colorScheme.error) : null),
                ),
              ],
            ),
          ),
      ],
    ],
  );
  picked?.onSelected();
}

/// Shows an iOS menu of [groups].
///
/// With a [preview] it is a context menu: the preview is lifted from [anchor]
/// (the pressed item) over a blurred screen, the menu under it on the side of
/// [pointer]. Without one it is a button's menu, opening under [anchor].
Future<void> showIosMenu(
  BuildContext context, {
  required LedgerActionGroups groups,
  required Rect anchor,
  Offset? pointer,
  WidgetBuilder? preview,
  VoidCallback? onPreviewTap,
}) {
  final theme = Theme.of(context);
  final scope = CardLedgerScope.maybeOf(context);
  // the menu is drawn above the whole app, outside the ledger's scope and
  // the host's theme, so both are carried over to the preview
  Widget keep(Widget w) => Theme(
    data: theme,
    child: scope == null ? w : CardLedgerScope(controller: scope, child: w),
  );
  return Navigator.of(context, rootNavigator: true).push(
    _IosMenuRoute(
      groups: groups,
      anchor: anchor,
      pointer: pointer ?? anchor.center,
      preview: preview == null ? null : (ctx) => keep(Builder(builder: preview)),
      onPreviewTap: onPreviewTap,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _IosMenuRoute extends PopupRoute<void> {
  _IosMenuRoute({
    required this.groups,
    required this.anchor,
    required this.pointer,
    required this.preview,
    required this.onPreviewTap,
    required this.barrierLabel,
  });

  final LedgerActionGroups groups;
  final Rect anchor;
  final Offset pointer;
  final WidgetBuilder? preview;
  final VoidCallback? onPreviewTap;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 320);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 180);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    return _IosMenuPage(route: this, animation: animation);
  }
}

class _IosMenuPage extends StatelessWidget {
  const _IosMenuPage({required this.route, required this.animation});
  final _IosMenuRoute route;
  final Animation<double> animation;

  void _pick(BuildContext context, LedgerAction a) {
    HapticFeedback.selectionClick();
    Navigator.of(context).pop();
    a.onSelected();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hasPreview = route.preview != null;
    final rows = route.groups.fold<int>(0, (n, g) => n + g.length);
    final estimate = rows * 44.0 + (route.groups.length - 1) * 8;
    final alignRight = route.pointer.dx > mq.size.width / 2;
    final above =
        !hasPreview &&
        route.anchor.bottom + 6 + estimate > mq.size.height - mq.padding.bottom - 12 &&
        route.anchor.top - 6 - estimate > mq.padding.top;
    final grow = CurvedAnimation(parent: animation, curve: Curves.easeOutBack, reverseCurve: Curves.easeIn);
    final fade = CurvedAnimation(
      parent: animation,
      curve: const Interval(0, 0.6, curve: Curves.easeOut),
      reverseCurve: Curves.easeIn,
    );

    final menu = FadeTransition(
      opacity: fade,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.35, end: 1).animate(grow),
        alignment: above
            ? (alignRight ? Alignment.bottomRight : Alignment.bottomLeft)
            : (alignRight ? Alignment.topRight : Alignment.topLeft),
        child: _MenuPanel(groups: route.groups, onPick: (a) => _pick(context, a)),
      ),
    );

    Widget? lifted;
    if (hasPreview) {
      lifted = FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(grow),
          child: GestureDetector(
            onTap: () {
              Navigator.of(context).pop();
              route.onPreviewTap?.call();
            },
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.5 : 0.16),
                    blurRadius: 30,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Material(
                  color: Theme.of(context).cardTheme.color ?? Theme.of(context).colorScheme.surface,
                  // a preview taller than the room left is cut short, not squeezed
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    child: IgnorePointer(child: Builder(builder: route.preview!)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      children: [
        // the screen behind: blurred and dimmed for a context menu, left as
        // it is for a button's menu; a tap anywhere closes the menu
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).pop(),
            child: hasPreview
                ? AnimatedBuilder(
                    animation: animation,
                    builder: (_, _) => BackdropFilter(
                      filter: ui.ImageFilter.blur(sigmaX: 14 * animation.value, sigmaY: 14 * animation.value),
                      child: ColoredBox(color: Colors.black.withValues(alpha: (dark ? 0.35 : 0.14) * animation.value)),
                    ),
                  )
                : const SizedBox.expand(),
          ),
        ),
        CustomMultiChildLayout(
          delegate: _MenuLayout(anchor: route.anchor, alignRight: alignRight, above: above, padding: mq.padding),
          children: [
            if (lifted != null) LayoutId(id: _Slot.preview, child: lifted),
            LayoutId(id: _Slot.menu, child: menu),
          ],
        ),
      ],
    );
  }
}

enum _Slot { preview, menu }

class _MenuLayout extends MultiChildLayoutDelegate {
  _MenuLayout({required this.anchor, required this.alignRight, required this.above, required this.padding});
  final Rect anchor;
  final bool alignRight;
  final bool above;
  final EdgeInsets padding;

  static const _margin = 12.0;
  static const _gap = 10.0;
  static const _menuWidth = 250.0;

  @override
  void performLayout(Size size) {
    final top = padding.top + _margin;
    final bottom = size.height - padding.bottom - _margin;
    final room = math.max(0.0, bottom - top);
    final menu = layoutChild(_Slot.menu, BoxConstraints(maxWidth: math.min(_menuWidth, size.width - 2 * _margin), maxHeight: room * 0.72));

    if (!hasChild(_Slot.preview)) {
      // a button's menu: under the button (over it when there is no room), on its side
      final y = above ? anchor.top - 6 - menu.height : anchor.bottom + 6;
      final x = alignRight ? anchor.right - menu.width : anchor.left;
      positionChild(
        _Slot.menu,
        Offset(
          x.clamp(_margin, math.max(_margin, size.width - _margin - menu.width)).toDouble(),
          y.clamp(top, math.max(top, bottom - menu.height)).toDouble(),
        ),
      );
      return;
    }

    // a context menu: the lifted item stays where it was when it can, the
    // menu under it; the pair moves up when the menu would run off the screen
    final width = math.min(anchor.width, size.width - 2 * _margin);
    final preview = layoutChild(
      _Slot.preview,
      BoxConstraints(minWidth: width, maxWidth: width, maxHeight: math.max(0.0, room - menu.height - _gap)),
    );
    final left = anchor.left.clamp(_margin, math.max(_margin, size.width - _margin - width)).toDouble();
    var y = anchor.top;
    if (y + preview.height + _gap + menu.height > bottom) y = bottom - menu.height - _gap - preview.height;
    if (y < top) y = top;
    positionChild(_Slot.preview, Offset(left, y));
    final mx = alignRight ? left + width - menu.width : left;
    positionChild(
      _Slot.menu,
      Offset(mx.clamp(_margin, math.max(_margin, size.width - _margin - menu.width)).toDouble(), y + preview.height + _gap),
    );
  }

  @override
  bool shouldRelayout(_MenuLayout old) =>
      old.anchor != anchor || old.alignRight != alignRight || old.above != above || old.padding != padding;
}

/// The rounded, frosted list of actions.
class _MenuPanel extends StatelessWidget {
  const _MenuPanel({required this.groups, required this.onPick});
  final LedgerActionGroups groups;
  final ValueChanged<LedgerAction> onPick;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hairline = dark ? const Color(0xA6545458) : const Color(0x4A3C3C43);
    final band = dark ? const Color(0x66000000) : const Color(0x14000000);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.45 : 0.14),
            blurRadius: 40,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 30, sigmaY: 30),
          child: ColoredBox(
            color: dark ? const Color(0xD82C2C2E) : const Color(0xE6F4F4F6),
            child: IntrinsicWidth(
              stepWidth: 0,
              child: Material(
                type: MaterialType.transparency,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var g = 0; g < groups.length; g++) ...[
                        if (g > 0) SizedBox(height: 8, child: ColoredBox(color: band)),
                        for (var i = 0; i < groups[g].length; i++) ...[
                          if (i > 0) Container(height: 0.5, color: hairline),
                          _MenuRow(action: groups[g][i], onPick: onPick),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({required this.action, required this.onPick});
  final LedgerAction action;
  final ValueChanged<LedgerAction> onPick;
  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final red = dark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30);
    final ink = Theme.of(context).colorScheme.onSurface;
    final color = !a.enabled
        ? ink.withValues(alpha: 0.32)
        : a.destructive
        ? red
        : ink;
    return Semantics(
      button: true,
      enabled: a.enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: a.enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: a.enabled ? () => widget.onPick(a) : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          color: _down ? (dark ? const Color(0x30FFFFFF) : const Color(0x1F000000)) : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(a.label, style: TextStyle(fontSize: 17, color: color, height: 1.2)),
              ),
              const SizedBox(width: 12),
              Icon(a.icon, size: 20, color: color),
            ],
          ),
        ),
      ),
    );
  }
}
