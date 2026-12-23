import 'dart:convert';
import 'dart:io';

import 'package:card_ledger/card_ledger.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'statement_sync_test.dart' show FakeEndpoint, FakeEngine, iciciRead;
import 'ui_test.dart' show loadFonts, phone, screenshots, settle, shot;

/// A host's theme with the choices that would break Card Ledger's layouts if
/// they leaked in: they are Cashi Flow's.
ThemeData hostTheme(Brightness b) {
  final cs = ColorScheme.fromSeed(seedColor: const Color(0xFF00E676), brightness: b);
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    colorScheme: cs,
    scaffoldBackgroundColor: b == Brightness.light ? const Color(0xFFF6F8FA) : cs.surface,
    appBarTheme: const AppBarTheme(backgroundColor: Colors.transparent, elevation: 0, centerTitle: true),
    cardTheme: CardThemeData(
      color: b == Brightness.light ? Colors.white : cs.surfaceContainerHighest,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFFFFB74D),
      foregroundColor: Colors.black87,
      shape: CircleBorder(),
    ),
  );
}

void main() {
  setUpAll(() async {
    if (screenshots) await loadFonts();
  });

  final shared = <String>[];
  final picked = <String>[];
  PickedFile? next;
  setUp(() {
    shared.clear();
    picked.clear();
    next = null;
  });

  Future<CardLedgerController> ledger({bool sample = true, FakeEngine? engine}) async {
    final c = CardLedgerController(
      storage: MemoryLedgerStorage()..userCanBrowse = false,
      clock: () => DateTime(2026, 12, 18, 10, 30),
      statementEngine: engine == null ? null : () => engine,
      statementEndpoint: engine == null ? null : FakeEndpoint([], {}),
      files: HostFiles(
        pick: (ext) async {
          picked.add(ext);
          return next;
        },
        share: (path) async => shared.add(path),
      ),
    );
    await c.load();
    if (sample) c.loadSample();
    return c;
  }

  Future<void> open(WidgetTester t, CardLedgerController c, {Brightness b = Brightness.light, int tab = 0}) async {
    phone(t);
    await t.pumpWidget(
      MaterialApp(
        theme: hostTheme(b),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => CardLedgerHome(controller: c, initialTab: tab))),
                child: const Text('Open cards'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open cards'));
    await settle(t);
  }

  testWidgets('every tab fits an Android host, in its colours, and leads back to it', (t) async {
    final c = await ledger();
    await open(t, c);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(CupertinoTabBar), findsNothing);
    await shot('30-host-overview');
    for (final (tab, name) in [('Transactions', '31-host-transactions'), ('Cards', '32-host-cards'), ('Settings', '33-host-settings')]) {
      await t.tap(find.text(tab).last);
      await settle(t);
      await shot(name);
      expect(t.takeException(), isNull, reason: tab);
    }
    final ctx = t.element(find.byType(NavigationBar));
    expect(Theme.of(ctx).colorScheme.primary, hostTheme(Brightness.light).colorScheme.primary);
    expect(Theme.of(ctx).cardTheme.margin, EdgeInsets.zero);
    await t.tap(find.byType(BackButton).hitTestable().first);
    await settle(t);
    expect(find.text('Open cards'), findsOneWidget);
  });

  testWidgets('a dark host stays dark', (t) async {
    await open(t, await ledger(), b: Brightness.dark, tab: 2);
    await shot('34-host-cards-dark');
    final cs = Theme.of(t.element(find.byType(NavigationBar))).colorScheme;
    expect(cs.brightness, Brightness.dark);
    expect(cs.surfaceContainerHighest, isNot(cs.surface)); // a chip shows on its card
    expect(t.takeException(), isNull);
  });

  testWidgets('a backup is restored from a file the host picks', (t) async {
    final source = await ledger();
    final backup = source.state.encode();
    final c = await ledger(sample: false);
    await open(t, c);
    expect(find.textContaining('AirDrop'), findsNothing); // iPhone-only advice
    await t.tap(find.text('Restore a backup'));
    await settle(t);
    await t.tap(find.text('Restore from a backup').hitTestable().first);
    await settle(t);
    expect(find.textContaining('Files app'), findsNothing);
    next = (name: 'broken.json', bytes: utf8.encode('not a backup'));
    await t.tap(find.text('Choose a backup file'));
    await settle(t);
    expect(find.textContaining('Not restored'), findsOneWidget);
    expect(c.state.cards, isEmpty);
    next = (name: 'card-ledger-backup.json', bytes: utf8.encode(backup));
    await t.tap(find.text('Choose a backup file'));
    await settle(t);
    await t.tap(find.text('Restore'));
    await settle(t);
    expect(picked, ['json', 'json']);
    expect(c.state.cards.length, source.state.cards.length);
    expect(c.state.txns.length, source.state.txns.length);
  });

  testWidgets('a saved backup can be shared out of the app', (t) async {
    await open(t, await ledger(), tab: 3);
    await t.tap(find.text('Back up now'));
    await t.pumpAndSettle();
    await t.tap(find.text('Share'));
    await settle(t);
    expect(shared.single, startsWith('Backups/card-ledger-backup-'));
    await t.scrollUntilVisible(find.text('Where backups are'), 200, scrollable: find.byType(Scrollable).hitTestable().first);
    expect(find.textContaining('keep a copy somewhere else'), findsOneWidget);
  });

  testWidgets('a statement PDF comes from the host’s picker', (t) async {
    final engine = FakeEngine({'icici.pdf': iciciRead()});
    final c = await ledger(sample: false, engine: engine);
    await open(t, c);
    await t.scrollUntilVisible(find.text('Upload a statement PDF'), 100, scrollable: find.byType(Scrollable).hitTestable().first);
    await settle(t);
    await t.tap(find.text('Upload a statement PDF')); // cancelled: nothing happens
    await settle(t);
    expect(c.state.dues, isEmpty);
    next = (name: 'icici.pdf', bytes: utf8.encode('%PDF'));
    await t.tap(find.text('Upload a statement PDF'));
    await settle(t);
    expect(picked, ['pdf', 'pdf']);
    expect(c.state.dues, hasLength(1));
  });

  test('where backups are is said without iPhone wording when the folder is private', () {
    FileLedgerStorage at({bool? browse}) =>
        FileLedgerStorage(dataDir: Directory('d'), userDir: Directory('u/Card Ledger'), userCanBrowse: browse);
    expect(at(browse: false).backupLocationHint, isNot(contains('iPhone')));
    expect(at(browse: true).backupLocationHint, contains('On My iPhone'));
  });
}
