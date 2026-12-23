import 'package:flutter/material.dart';

import '../data/ledger_controller.dart';

/// Makes a [CardLedgerController] available to Card Ledger widgets below it
/// and rebuilds them when the ledger changes.
///
/// ```dart
/// CardLedgerScope(controller: controller, child: const LedgerOverviewScreen())
/// ```
class CardLedgerScope extends InheritedNotifier<CardLedgerController> {
  const CardLedgerScope({super.key, required CardLedgerController controller, required super.child}) : super(notifier: controller);

  /// The controller, rebuilding the caller when the ledger changes.
  static CardLedgerController of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<CardLedgerScope>();
    assert(s != null, 'No CardLedgerScope above this widget. Wrap it in CardLedgerScope(controller: …) or use CardLedgerHome.');
    return s!.notifier!;
  }

  /// The controller, without subscribing to changes (for callbacks).
  static CardLedgerController read(BuildContext context) {
    final s = context.getInheritedWidgetOfExactType<CardLedgerScope>();
    assert(s != null, 'No CardLedgerScope above this widget.');
    return s!.notifier!;
  }

  static CardLedgerController? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<CardLedgerScope>()?.notifier;
}

/// Pushes a page that keeps the ledger scope. Needed because a route pushed
/// from inside a host app's screen is a sibling of that screen, not a child,
/// and would otherwise not see the scope.
Future<T?> pushLedgerPage<T>(BuildContext context, Widget page) {
  final c = CardLedgerScope.read(context);
  final theme = Theme.of(context);
  return Navigator.of(context).push<T>(
    MaterialPageRoute(
      builder: (_) => Theme(
        data: theme,
        child: CardLedgerScope(
          controller: c,
          child: DismissKeyboardOnTap(child: page),
        ),
      ),
    ),
  );
}

/// A modal bottom sheet that keeps the ledger scope.
Future<T?> showLedgerSheet<T>(BuildContext context, Widget Function(BuildContext) builder, {bool fullHeight = true}) {
  final c = CardLedgerScope.read(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => CardLedgerScope(
      controller: c,
      child: DismissKeyboardOnTap(
        child: fullHeight ? FractionallySizedBox(heightFactor: 0.94, child: Builder(builder: builder)) : Builder(builder: builder),
      ),
    ),
  );
}

/// Closes the keyboard when a tap lands on empty space (anything that is not
/// a button, field or other tappable). iOS's number pads have no return key,
/// so without this the keyboard of an amount field could not be put away.
class DismissKeyboardOnTap extends StatelessWidget {
  const DismissKeyboardOnTap({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      GestureDetector(behavior: HitTestBehavior.translucent, onTap: () => FocusManager.instance.primaryFocus?.unfocus(), child: child);
}
