import 'dart:io';

import 'package:card_ledger/card_ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'statement_sync_test.dart' show FakeEndpoint, FakeEngine, iciciRead, subj;
import 'ui_test.dart' show ledgerApp, loadFonts, phone, screenshots, testPhone;

Future<void> settle(WidgetTester t) async {
  await t.pumpAndSettle();
  await t.pump(const Duration(seconds: 2));
}

Future<void> shot(String name) async {
  if (screenshots) await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
}

void main() {
  setUpAll(() async {
    if (screenshots && Directory('${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts').existsSync()) {
      await loadFonts();
    }
  });

  testPhone('connect Gmail, sync, see the due, then save the missing password', (t) async {
    phone(t);
    final ep = FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI', hasPdf: true)], {});
    final c = CardLedgerController(
      storage: MemoryLedgerStorage(),
      clock: () => DateTime(2026, 12, 18, 10, 30),
      statementEngine: () => FakeEngine({subj: iciciRead()}),
      statementEndpoint: ep,
    );
    await c.load();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);

    // first run offers Gmail
    await t.tap(find.text('Read statements from Gmail'));
    await settle(t);
    expect(find.text('No connection yet'), findsOneWidget);
    await shot('13-statements-empty');

    await t.tap(find.text('Add a Gmail connection'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Web app URL'), 'not a url');
    await t.enterText(find.widgetWithText(TextField, 'TOKEN'), 'secret-token');
    await t.tap(find.text('Save'));
    await settle(t);
    expect(find.textContaining('https:// URL'), findsOneWidget); // refused until it is a real URL
    await t.enterText(find.widgetWithText(TextField, 'Web app URL'), 'https://script.google.com/macros/s/AKfycbxABCDEFGHIJKLMNOP/exec');
    await t.tap(find.text('Save'));
    await settle(t);
    expect(c.hasSyncConnection, isTrue);
    expect(find.text('script.google.com/…/AKfycb…MNOP/exec'), findsOneWidget);

    await t.tap(find.text('Sync statements'));
    await settle(t);
    expect(c.lastSyncReport!.parsed, 1);
    expect(find.textContaining('Read 1 statement — 1 due, 2 transactions imported'), findsOneWidget);
    expect(find.text('ICICI'), findsOneWidget);
    expect(find.text('Missing'), findsOneWidget);
    await shot('14-statements-synced');

    await t.tap(find.text('ICICI'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'ABCD0101');
    await t.tap(find.text('Save').last);
    await settle(t);
    expect(c.stmtPassword('ICICI'), 'ABCD0101');
    expect(find.text('Saved'), findsWidgets);

    // back on the Overview the statement's due is on the board
    await t.pageBack();
    await settle(t);
    expect(find.text('Statement dues'), findsOneWidget);
    expect(find.textContaining('Amazon Pay ICICI Bank Credit Card', findRichText: true), findsWidgets);
    expect(find.byTooltip('Sync statements'), findsOneWidget);
    await shot('15-overview-after-sync');
  });

  testPhone('a missing password is flagged on the Overview', (t) async {
    phone(t);
    final c = CardLedgerController(
      storage: MemoryLedgerStorage(),
      clock: () => DateTime(2026, 12, 18, 10, 30),
      statementEngine: () => FakeEngine({subj: iciciRead()}),
      statementEndpoint: FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI')], {}),
    );
    await c.load();
    c.saveSyncAccount(label: 'Main', url: 'https://script.google.com/x/exec', token: 't');
    await c.syncStatements();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    expect(find.textContaining('PDF password needed for ICICI'), findsOneWidget);
    // the card's menu offers a re-read of its statements
    await t.tap(find.text('Cards').last);
    await settle(t);
    await t.tap(find.byTooltip('More actions for Amazon Pay ICICI Bank Credit Card ••1234'));
    await settle(t);
    expect(find.text('Re-read statements'), findsOneWidget);
  });

  testPhone('add a bank’s password by hand, see a changed one flagged, update it', (t) async {
    phone(t);
    final c = CardLedgerController(
      storage: MemoryLedgerStorage(),
      clock: () => DateTime(2026, 12, 18, 10, 30),
      statementEngine: () => FakeEngine({subj: StatementRead(needPassword: true)}), // the bank changed it
      statementEndpoint: FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI')], {}),
    );
    await c.load();
    c.saveSyncAccount(label: 'Main', url: 'https://script.google.com/x/exec', token: 't');
    c.saveCard(const LedgerCard(id: 'icici', name: 'Amazon Pay ICICI', color: '#2a78d6')); // past the first-run screen
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    final ctx = t.element(find.byType(Scaffold).first);
    pushLedgerPage(ctx, const StatementsPage());
    await settle(t);

    // add one before any sync has seen it
    Finder onPage(Finder f) => find.descendant(of: find.byType(StatementsPage), matching: f);
    final add = onPage(find.text('Add')).last; // the passwords section's (the first is Gmail's)
    await t.scrollUntilVisible(add, 200, scrollable: onPage(find.byType(Scrollable)).first);
    await t.tap(add);
    await settle(t);
    await t.tap(find.widgetWithText(ActionChip, 'ICICI'));
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'OLDPW');
    await t.pumpAndSettle();
    await shot('17-password-add');
    await t.tap(find.text('Save').last);
    await settle(t);
    expect(c.stmtPassword('ICICI'), 'OLDPW');
    expect(find.text('ICICI'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);

    await c.syncStatements();
    await settle(t);
    expect(find.text('Not working'), findsOneWidget);
    await shot('16-password-not-working');

    await t.tap(find.text('ICICI'));
    await settle(t);
    expect(find.text('Remove'), findsOneWidget);
    await shot('18-password-edit');
    await t.enterText(find.widgetWithText(TextField, 'Password'), 'OLDPW, NEWPW');
    await t.tap(find.text('Save').last);
    await settle(t);
    expect(c.stmtPassword('ICICI'), 'OLDPW, NEWPW');
    expect(find.text('Not working'), findsNothing);
    expect(find.textContaining('2 passwords'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget); // offered in the toast

    // the Overview nags until it is fixed
    c.lastSyncReport!.needPassword.add('ICICI');
    c.setStmtPassword('Axis', 'AX'); // any change rebuilds
    await t.pageBack();
    await settle(t);
    expect(find.textContaining('may have changed it'), findsOneWidget);
    expect(find.text('Update password'), findsOneWidget);
  });

  testPhone('pull down on the Overview reads new statements', (t) async {
    phone(t);
    final c = CardLedgerController(
      storage: MemoryLedgerStorage(),
      clock: () => DateTime(2026, 12, 18, 10, 30),
      statementEngine: () => FakeEngine({subj: iciciRead()}),
      statementEndpoint: FakeEndpoint([const StatementEmail(gid: 'g1', date: '2026-12-12', subject: subj, bank: 'ICICI')], {}),
    );
    await c.load();
    c.saveSyncAccount(label: 'Main', url: 'https://script.google.com/x/exec', token: 't');
    c.saveCard(const LedgerCard(id: 'x', name: 'Coral', color: '#2a78d6')); // past the first-run screen
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    expect(c.lastSyncReport, isNull);
    final list = find.descendant(of: find.byType(LedgerOverviewScreen), matching: find.byType(Scrollable)).first;
    await t.fling(list, const Offset(0, 400), 1500);
    await settle(t);
    expect(c.lastSyncReport?.parsed, 1);
    await t.scrollUntilVisible(find.text('Statement dues'), 200, scrollable: list);
    expect(find.text('Statement dues'), findsOneWidget);
  });
}
