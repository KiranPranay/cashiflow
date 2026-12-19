import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'theme.dart';

/// A top-level page with a large title that shrinks into the bar as the page
/// scrolls, as in iOS's own apps (Settings, Mail, Wallet). Its bar is clear
/// over the page until content scrolls under it.
///
/// [onRefresh], when given, makes the page "pull down to refresh" with the
/// iOS spinner between the title and the content.
///
/// On Android (a host app such as Cashi Flow) the same page uses Material's
/// large app bar and pull-to-refresh, so one widget serves both.
class LargeTitlePage extends StatelessWidget {
  const LargeTitlePage({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const [],
    required this.slivers,
    this.onRefresh,
    this.floatingActionButton,
  });

  final String title;

  /// A quiet line under the large title ("3 cards · 1 awaiting payment"); it
  /// scrolls away with the content.
  final String? subtitle;
  final List<Widget> actions;
  final List<Widget> slivers;
  final Future<void> Function()? onRefresh;
  final Widget? floatingActionButton;

  static bool isApple(BuildContext context) {
    final p = Theme.of(context).platform;
    return p == TargetPlatform.iOS || p == TargetPlatform.macOS;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final pal = LedgerPalette.of(context);
    final under = subtitle == null
        ? null
        : SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                subtitle!,
                style: TextStyle(fontSize: 14, color: pal.muted, fontWeight: FontWeight.w500),
              ),
            ),
          );

    if (isApple(context)) {
      // bar buttons tinted like iOS's
      final trailing = actions.isEmpty
          ? null
          : IconButtonTheme(
              data: IconButtonThemeData(
                style: IconButton.styleFrom(foregroundColor: cs.primary, visualDensity: VisualDensity.compact),
              ),
              child: PopupMenuTheme(
                data: PopupMenuTheme.of(context).copyWith(iconColor: cs.primary),
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            );
      return Scaffold(
        floatingActionButton: floatingActionButton,
        // tells the bar the page's colour, so it stays clear (no background, no
        // hairline) until content scrolls under it, as on iOS 15 and later
        body: CupertinoPageScaffoldBackgroundColor(
          color: theme.scaffoldBackgroundColor,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            slivers: [
              CupertinoSliverNavigationBar(
                largeTitle: Text(title),
                trailing: trailing,
                alwaysShowMiddle: false,
                backgroundColor: theme.scaffoldBackgroundColor.withValues(alpha: 0.92),
                border: Border(bottom: BorderSide(color: cs.outlineVariant, width: 0.5)),
                // four of these live side by side under the tab bar: no hero flights between them
                transitionBetweenRoutes: false,
              ),
              if (onRefresh != null) CupertinoSliverRefreshControl(onRefresh: onRefresh),
              ?under,
              ...slivers,
            ],
          ),
        ),
      );
    }

    Widget body = CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverAppBar.large(title: Text(title), actions: [...actions, const SizedBox(width: 4)]),
        ?under,
        ...slivers,
      ],
    );
    if (onRefresh != null) body = RefreshIndicator(onRefresh: onRefresh!, edgeOffset: 64, child: body);
    return Scaffold(floatingActionButton: floatingActionButton, body: body);
  }
}

/// Pick a day: iOS's date wheel in a sheet with Cancel and Done, or
/// Material's calendar elsewhere. Null when cancelled.
Future<DateTime?> pickDate(BuildContext context, {required DateTime initial, DateTime? first, DateTime? last}) async {
  final lo = first ?? DateTime(2000);
  final hi = last ?? DateTime(2100);
  var start = DateTime(initial.year, initial.month, initial.day);
  if (start.isBefore(lo)) start = lo;
  if (start.isAfter(hi)) start = hi;

  if (!LargeTitlePage.isApple(context)) {
    return showDatePicker(context: context, initialDate: start, firstDate: lo, lastDate: hi);
  }

  var picked = start;
  final today = DateTime.now();
  return showCupertinoModalPopup<DateTime>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(context);
      return Container(
        height: 300,
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(ctx).bottom),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
        ),
        child: Column(
          children: [
            Row(
              children: [
                CupertinoButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                const Spacer(),
                if (!today.isBefore(lo) && !today.isAfter(hi))
                  CupertinoButton(
                    onPressed: () => Navigator.pop(ctx, DateTime(today.year, today.month, today.day)),
                    child: const Text('Today'),
                  ),
                CupertinoButton(
                  onPressed: () => Navigator.pop(ctx, picked),
                  child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            Divider(height: 1, color: theme.colorScheme.outlineVariant),
            Expanded(
              child: CupertinoTheme(
                data: CupertinoThemeData(brightness: theme.brightness),
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.date,
                  // 18 Dec 2026, as dates are written everywhere else in the app
                  dateOrder: DatePickerDateOrder.dmy,
                  showDayOfWeek: true,
                  initialDateTime: start,
                  minimumDate: lo,
                  maximumDate: hi,
                  onDateTimeChanged: (d) => picked = DateTime(d.year, d.month, d.day),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
