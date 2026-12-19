import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../data/install_expiry.dart';
import '../data/ledger_controller.dart';
import '../data/ledger_storage.dart';
import 'app_lock.dart';
import 'card_editor.dart';
import 'cards_screen.dart';
import 'install_expiry.dart';
import 'large_title.dart';
import 'overview_screen.dart';
import 'scope.dart';
import 'settings_screen.dart';
import 'statements_screen.dart';
import 'theme.dart';
import 'transactions_screen.dart';

/// The whole of Card Ledger as one widget: Overview, Transactions, Cards and
/// Settings behind a bottom navigation bar.
///
/// Drop it into any app as a screen:
///
/// ```dart
/// GoRoute(path: '/cards', builder: (_, __) => const CardLedgerHome())
/// ```
///
/// It uses, in order: [controller]; a [CardLedgerScope] above it; or a
/// controller of its own on [storage] (default: the app's documents folders).
class CardLedgerHome extends StatefulWidget {
  const CardLedgerHome({super.key, this.controller, this.storage, this.initialTab = 0, this.showAppearance = false});

  final CardLedgerController? controller;
  final LedgerStorage? storage;
  final int initialTab;

  /// Shows the light/dark choice in Settings (the standalone app sets this).
  final bool showAppearance;

  @override
  State<CardLedgerHome> createState() => _CardLedgerHomeState();
}

class _CardLedgerHomeState extends State<CardLedgerHome> {
  CardLedgerController? _own;
  late int tab = widget.initialTab;

  CardLedgerController _controller(BuildContext context) {
    final c = widget.controller ?? CardLedgerScope.maybeOf(context);
    if (c != null) return c;
    return _own ??= CardLedgerController(storage: widget.storage)..load();
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller(context);
    c.load();
    return Theme(
      data: CardLedgerTheme.forHost(Theme.of(context)),
      child: CardLedgerScope(
        controller: c,
        child: DismissKeyboardOnTap(
          child: Builder(
            builder: (context) {
              final ctl = CardLedgerScope.of(context);
              if (!ctl.loaded) return const Scaffold(body: Center(child: CircularProgressIndicator.adaptive()));
              final pages = [
                LedgerOverviewScreen(onOpenSettings: () => setState(() => tab = 3), onAddCard: () => openCardEditor(context)),
                const LedgerTransactionsScreen(),
                const LedgerCardsScreen(),
                LedgerSettingsScreen(showAppearance: widget.showAppearance),
              ];
              return Scaffold(
                body: Stack(
                  children: [
                    Column(
                      children: [
                        const _ProblemBanner(),
                        const _SyncBanner(),
                        Expanded(
                          // a banner above already sits under the status bar: the page must not add that gap again
                          child: MediaQuery.removePadding(
                            context: context,
                            removeTop: ctl.syncing || ctl.saveFailed || ctl.loadIssue != null || ctl.repairNote.isNotEmpty,
                            child: IndexedStack(index: tab, children: pages),
                          ),
                        ),
                      ],
                    ),
                    // the statement reader's (invisible) web view, while it exists
                    const StatementEngineHost(),
                  ],
                ),
                bottomNavigationBar: _TabBar(tab: tab, onTap: (i) => setState(() => tab = i)),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The four tabs: an iOS tab bar on iPhone (compact, tinted when chosen), a
/// Material navigation bar elsewhere.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.tab, required this.onTap});
  final int tab;
  final ValueChanged<int> onTap;

  static const _tabs = [
    (Icons.space_dashboard_outlined, Icons.space_dashboard, 'Overview'),
    (Icons.receipt_long_outlined, Icons.receipt_long, 'Transactions'),
    (Icons.credit_card_outlined, Icons.credit_card, 'Cards'),
    (Icons.settings_outlined, Icons.settings, 'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (!LargeTitlePage.isApple(context)) {
      return NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: onTap,
        destinations: [
          for (final (icon, on, label) in _tabs) NavigationDestination(icon: Icon(icon), selectedIcon: Icon(on), label: label),
        ],
      );
    }
    return CupertinoTabBar(
      currentIndex: tab,
      onTap: onTap,
      iconSize: 26,
      height: 52,
      activeColor: cs.primary,
      inactiveColor: LedgerPalette.of(context).muted,
      backgroundColor: cs.surface,
      border: Border(top: BorderSide(color: cs.outlineVariant, width: 0.5)),
      items: [for (final (icon, on, label) in _tabs) BottomNavigationBarItem(icon: Icon(icon), activeIcon: Icon(on), label: label)],
    );
  }
}

/// While statements are being read: what is happening, on every tab.
class _SyncBanner extends StatelessWidget {
  const _SyncBanner();
  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    if (!ctl.syncing) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.primaryContainer,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              child: Text(
                ctl.syncProgress.isEmpty ? 'Reading statements…' : ctl.syncProgress,
                style: TextStyle(fontSize: 12.5, color: cs.onPrimaryContainer, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const LinearProgressIndicator(minHeight: 2),
          ],
        ),
      ),
    );
  }
}

/// Problems that must outlive a toast: storage refusing writes, a stored
/// ledger that could not be read, records that needed repair.
class _ProblemBanner extends StatelessWidget {
  const _ProblemBanner();

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final pal = LedgerPalette.of(context);
    final msgs = <String>[
      if (ctl.saveFailed)
        'Changes are not being saved (${ctl.saveError}). Everything on screen will be lost when the app closes — save a backup now.',
      if (ctl.loadIssue != null)
        switch (ctl.loadIssue!) {
          LoadIssue.storageError => 'Your saved ledger could not be opened. Card Ledger started empty and has not overwritten anything.',
          LoadIssue.unreadable =>
            'Your saved ledger was not valid JSON. A copy was kept aside; Card Ledger started empty. Restore a backup.',
          LoadIssue.shape => 'Your saved ledger was not in the Card Ledger format. A copy was kept aside; Card Ledger started empty.',
        },
      if (ctl.repairNote.isNotEmpty) 'Some stored records needed repair — ${ctl.repairNote}.',
    ];
    if (msgs.isEmpty) return const SizedBox.shrink();
    return Material(
      color: ctl.saveFailed || ctl.loadIssue != null ? pal.badWash : pal.warnWash,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: pal.warnInk),
              const SizedBox(width: 10),
              Expanded(
                child: Text(msgs.join('\n'), style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface)),
              ),
              if (ctl.saveFailed)
                TextButton(onPressed: ctl.retrySave, child: const Text('Retry'))
              else
                IconButton(tooltip: 'Dismiss', icon: const Icon(Icons.close), onPressed: ctl.dismissLoadIssue),
            ],
          ),
        ),
      ),
    );
  }
}

/// Card Ledger as a complete app (used by the iPhone app in this repo).
class CardLedgerApp extends StatefulWidget {
  const CardLedgerApp({super.key, this.storage, this.controller, this.appLock, this.installExpiry = readInstallExpiry});
  final LedgerStorage? storage;
  final CardLedgerController? controller;

  /// The optional Face ID lock. Default: one using this device's Face ID and
  /// passcode, off until it is turned on in Settings → Privacy.
  final AppLock? appLock;

  /// When this install stops opening (null: it doesn't, or not known). Shown
  /// in Settings, with a warning on the Overview for its last two days.
  final Future<DateTime?> Function() installExpiry;
  @override
  State<CardLedgerApp> createState() => _CardLedgerAppState();
}

class _CardLedgerAppState extends State<CardLedgerApp> with WidgetsBindingObserver {
  late final CardLedgerController c = widget.controller ?? CardLedgerController(storage: widget.storage);
  late final AppLock lock = widget.appLock ?? AppLock();
  DateTime? expires;
  late DateTime seen = c.now;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.load();
    widget.installExpiry().then((d) {
      if (mounted && d != null) setState(() => expires = d);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // finish pending writes before iOS suspends the app
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) c.flush();
    // days may have passed: look again at how long this install has left
    if (state == AppLifecycleState.resumed && expires != null) setState(() => seen = c.now);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (widget.controller == null) c.dispose();
    if (widget.appLock == null) lock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final mode = switch (c.themeMode) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
        return MaterialApp(
          title: 'Card Ledger',
          debugShowCheckedModeBanner: false,
          theme: CardLedgerTheme.light(),
          darkTheme: CardLedgerTheme.dark(),
          themeMode: mode,
          // dialogs too: tapping empty space puts the keyboard away; the lock
          // screen covers everything, dialogs and pushed pages included
          builder: (context, child) => AppLockGate(
            lock: lock,
            child: InstallExpiryScope(
              expires: expires,
              now: seen,
              child: DismissKeyboardOnTap(child: child ?? const SizedBox.shrink()),
            ),
          ),
          home: CardLedgerScope(controller: c, child: const CardLedgerHome(showAppearance: true)),
        );
      },
    );
  }
}
