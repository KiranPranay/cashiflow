import 'dart:io';

import 'package:card_ledger/card_ledger.dart';
import 'package:card_ledger/src/ui/common.dart' show Meter, NetworkLogos;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Real fonts, so screenshots are readable (tests use a box font otherwise).
Future<void> loadFonts() async {
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path;
  final dir = '$sdk/bin/cache/artifacts/material_fonts';
  Future<ByteData> f(String n) async => ByteData.sublistView(await File('$dir/$n').readAsBytes());
  // Roboto also stands in for Apple's system font, which the iOS theme asks for
  for (final family in ['Roboto', 'CupertinoSystemText', 'CupertinoSystemDisplay', '.SF UI Text', '.SF UI Display', '.SF Pro Text', '.SF Pro Display']) {
    final loader = FontLoader(family)
      ..addFont(f('roboto-regular.ttf'))
      ..addFont(f('roboto-medium.ttf'))
      ..addFont(f('roboto-bold.ttf'))
      ..addFont(f('roboto-black.ttf'));
    await loader.load();
  }
  final icons = FontLoader('MaterialIcons')..addFont(f('materialicons-regular.otf'));
  await icons.load();
}

/// iPhone 15: 393 × 852 points at 3×.
/// An iPhone 15's screen.
void phone(WidgetTester t) {
  t.view.physicalSize = const Size(1179, 2556);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

/// A widget test run as iOS (its alerts, switches, scrolling and pull to
/// refresh), as the app runs on the iPhone.

void testPhone(String description, WidgetTesterCallback body, {bool skip = false}) =>
    testWidgets(description, body, skip: skip, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

/// The logo files are the networks' trademarks and are not in the repository
/// (see assets/logos/README.md): the test that needs them runs where they are.
final bool hasLogos = ['visa', 'mastercard', 'rupay', 'amex', 'diners'].every((n) => File('assets/logos/$n.png').existsSync());

/// Waits for the list of bundled logos, which is read on real time.
Future<void> logosListed(WidgetTester t) => t.runAsync(() async {
  while (NetworkLogos.paths.value == null) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
});

/// Face ID that answers [result] at once.
class FakeAuth extends DeviceAuth {
  FakeAuth({this.kind = DeviceUnlock.faceId, this.result = AuthResult.success});
  DeviceUnlock kind;
  AuthResult result;
  final asked = <String>[];
  @override
  Future<DeviceUnlock> available() async => kind;
  @override
  Future<AuthResult> authenticate(String reason) async {
    asked.add(reason);
    return result;
  }
}

/// The app goes to the background (or the app switcher), step by step as iOS does.
void leave(WidgetTester t) {
  for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
    if (t.binding.lifecycleState != s) t.binding.handleAppLifecycleStateChanged(s);
  }
}

/// …and comes back.
void comeBack(WidgetTester t) {
  for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
    t.binding.handleAppLifecycleStateChanged(s);
  }
}

/// The app, with its lock on this device's memory instead of a file.
Widget ledgerApp(CardLedgerController c, {AppLock? lock, DateTime? expires}) => CardLedgerApp(
  controller: c,
  appLock: lock ?? AppLock(auth: FakeAuth(), store: MemoryAppLockStore()),
  installExpiry: () async => expires,
);

Future<CardLedgerController> sampleLedger({bool sample = true}) async {
  final c = CardLedgerController(storage: MemoryLedgerStorage(), clock: () => DateTime(2026, 12, 18, 10, 30));
  await c.load();
  if (sample) c.loadSample();
  return c;
}

/// Screenshots are compared only when asked for: they depend on this machine's
/// font rendering. Regenerate with
///   CARD_LEDGER_SCREENSHOTS=1 flutter test --update-goldens
final bool screenshots = Platform.environment['CARD_LEDGER_SCREENSHOTS'] == '1';

Future<void> shot(String name) async {
  if (screenshots) await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
}

Future<void> settle(WidgetTester t) async {
  await t.pumpAndSettle();
  await t.pump(const Duration(seconds: 2)); // let the auto-backup timer run
  if (screenshots) await decodeImages(t);
}

/// Images (the network logos) decode on real time, not the test's fake clock:
/// decode the ones on screen so a screenshot shows them.
Future<void> decodeImages(WidgetTester t) async {
  final images = find.byType(Image).evaluate().toList();
  if (images.isEmpty) return;
  await t.runAsync(() async {
    for (final e in images) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await t.pump();
}

void main() {
  setUpAll(() async {
    if (screenshots && Directory('${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts').existsSync()) {
      await loadFonts();
    }
  });

  testPhone('every tab renders the sample ledger without layout errors', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);

    expect(find.text('Overview'), findsWidgets);
    expect(find.text('Statement dues'), findsOneWidget);
    await shot('01-overview');

    await t.drag(find.byType(CustomScrollView).first, const Offset(0, -900));
    await settle(t);
    await shot('02-overview-spending');

    await t.drag(find.byType(CustomScrollView).first, const Offset(0, -900));
    await settle(t);
    await shot('03-overview-breakdown');

    await t.tap(find.text('Transactions').last);
    await settle(t);
    expect(find.textContaining('transactions · net spend'), findsOneWidget);
    await shot('04-transactions');

    await t.tap(find.text('Cards').last);
    await settle(t);
    expect(find.text('Credit used — all cards'.toUpperCase()), findsOneWidget);
    await shot('05-cards');

    await t.tap(find.text('Settings').last);
    await settle(t);
    expect(find.text('Back up now'), findsOneWidget);
    await shot('06-settings');
  });

  testPhone('a due opens, records payment, and undoes', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    final payable = c.view.paymentPicture().payable;
    expect(payable, isNotEmpty);

    await t.ensureVisible(find.byIcon(Icons.expand_more).first);
    await settle(t);
    await t.tap(find.byIcon(Icons.expand_more).first);
    await settle(t);
    await shot('07-due-open');
    await t.scrollUntilVisible(find.text('Record payment'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    await t.tap(find.text('Record payment').first);
    await settle(t);
    expect(c.view.paymentPicture().payable.length, payable.length - 1);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(c.view.paymentPicture().payable.length, payable.length);
  });

  testPhone('add an expense through the form', (t) async {
    phone(t);
    final c = await sampleLedger();
    final before = c.state.txns.length;
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Transactions').last);
    await settle(t);
    await t.tap(find.byTooltip('Add expense'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Amount (₹)'), '1250.50');
    await t.enterText(find.widgetWithText(TextField, 'Description'), 'Swiggy dinner');
    await settle(t);
    expect(find.text('Saves as Purchase.'), findsOneWidget);
    await shot('08-add-expense');
    await t.tap(find.text('Save'));
    await settle(t);
    expect(c.state.txns.length, before + 1);
    final added = c.state.txns.last;
    expect(added.amount, 1250.5);
    expect(added.kind, 'spend');
    expect(added.categoryId, 'cat-food'); // suggested from the description
  });

  testPhone('a refund typed as a negative amount saves as a refund', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Transactions').last);
    await settle(t);
    await t.tap(find.byTooltip('Add expense'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Amount (₹)'), '-300');
    await settle(t);
    expect(find.text('Saves as Refund.'), findsOneWidget);
    await t.tap(find.text('Save'));
    await settle(t);
    expect(c.state.txns.last.kind, 'refund');
    expect(c.state.txns.last.amount, -300);
  });

  testPhone('card editor, calculator and filters open', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Cards').last);
    await settle(t);
    await t.tap(find.text('Add card'));
    await settle(t);
    await shot('09-card-editor');
    await t.enterText(find.widgetWithText(TextField, 'Card name'), 'HDFC Millennia ••9876');
    await t.tap(find.text('Save card'));
    await settle(t);
    expect(c.state.cards.any((x) => x.name == 'HDFC Millennia ••9876'), isTrue);

    await t.tap(find.byTooltip('Card → bank transfer calculator'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Amount to reach your bank (₹)'), '10000');
    await settle(t);
    expect(find.text('Transact this amount'.toUpperCase()), findsOneWidget);
    await shot('10-calculator');
    await t.tap(find.text('Done'));
    await settle(t);

    await t.tap(find.text('Transactions').last);
    await settle(t);
    await t.tap(find.text('Card'));
    await settle(t);
    await t.tap(find.text('Sample · Fuel Saver ••1357').last);
    await settle(t);
    final n = c.view.filterTxns(TxnFilter(card: c.state.cards.firstWhere((x) => x.name.contains('Fuel')).id)).length;
    expect(find.textContaining('${plural(n, 'transaction')} · net spend'), findsOneWidget);
  });

  testPhone('first run on an empty ledger', (t) async {
    phone(t);
    final c = await sampleLedger(sample: false);
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    expect(find.text('Nothing here yet'), findsOneWidget);
    await shot('00-first-run');
    await t.scrollUntilVisible(find.text('Try it with sample data'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    await t.tap(find.text('Try it with sample data'));
    await settle(t);
    expect(c.view.hasSampleData, isTrue);
  });

  testPhone('dark theme renders', (t) async {
    phone(t);
    final c = await sampleLedger();
    c.setPref('theme', 'dark');
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await shot('11-overview-dark');
  });

  testPhone('embeds in a host app: dues card + pushed module keep the scope', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: const Color(0xFF00E676), useMaterial3: true),
      home: CardLedgerScope(
        controller: c,
        child: Builder(
          builder: (ctx) => Scaffold(
            appBar: AppBar(title: const Text('Host dashboard')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              CardLedgerDuesSummary(
                onTap: () => Navigator.of(ctx).push(MaterialPageRoute(builder: (_) => CardLedgerHome(controller: c))),
              ),
            ]),
          ),
        ),
      ),
    ));
    await settle(t);
    expect(find.text('Credit card dues'), findsOneWidget);
    await shot('12-host-dashboard');
    await t.tap(find.text('Credit card dues'));
    await settle(t);
    expect(find.text('Statement dues'), findsOneWidget);
    // a page pushed from inside the module still sees the ledger
    await t.tap(find.text('Cards').last);
    await settle(t);
    await t.tap(find.widgetWithText(OutlinedButton, 'Transactions').first);
    await settle(t);
    expect(find.textContaining('transactions · net spend'), findsOneWidget);
  });

  test('backup → restore round trip through the controller', () async {
    final c = await sampleLedger();
    c.saveTxn(date: '2026-12-10', amount: 99, kindChoice: 'auto', cardId: c.state.cards.first.id, desc: 'Tea');
    final where = await c.backupNow();
    expect(where, startsWith('Backups/card-ledger-backup-2026-12-18-'));
    final text = await c.readFile(where);
    final fresh = await sampleLedger(sample: false);
    final p = fresh.previewRestore(text);
    expect(p.txns, c.state.txns.length);
    fresh.restore(p);
    expect(fresh.state.txns.length, c.state.txns.length);
    expect(fresh.state.txns.any((t) => t.desc == 'Tea'), isTrue);
    expect(() => fresh.previewRestore('{"cards": 1}'), throwsFormatException);
    await fresh.flush();
    expect((fresh.storage as MemoryLedgerStorage).data, isNotNull);
  });

  testPhone('network logos show on a white plate; a network without a file keeps its word mark', (t) async {
    phone(t);
    final c = await sampleLedger();
    final nets = ['visa', 'mastercard', 'rupay'];
    final cards = c.state.cards.toList();
    for (var i = 0; i < cards.length; i++) {
      c.saveCard(cards[i].copyWith(network: nets[i % nets.length]));
    }
    c.saveCard(const LedgerCard(id: 'amex', name: 'Platinum Travel', color: '#5b6b7c', network: 'amex'));
    c.saveCard(const LedgerCard(id: 'diners', name: 'Black Metal', color: '#2f2f2f', network: 'diners'));
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await logosListed(t);
    expect(NetworkLogos.paths.value!.keys, containsAll([...nets, 'amex', 'diners'])); // the bundled files
    await settle(t);
    await shot('20-network-logos-dues');
    await t.tap(find.text('Cards').last);
    await settle(t);
    expect(find.byType(Image), findsWidgets);
    final sem = t.ensureSemantics();
    await t.pump();
    expect(find.bySemanticsLabel(RegExp('Card network: Visa')), findsWidgets); // VoiceOver reads the network
    sem.dispose();
    await shot('19-network-logos');
    final amex = find.byWidgetPredicate((w) => w is Image && '${w.image}'.contains('amex'));
    await t.scrollUntilVisible(amex, 300, scrollable: find.byType(Scrollable).first);
    expect(amex, findsOneWidget);
    // a network without a file keeps its word mark
    final all = NetworkLogos.paths.value!;
    NetworkLogos.paths.value = {...all}..remove('amex');
    await t.pump();
    expect(find.text('AMEX'), findsOneWidget);
    NetworkLogos.paths.value = all;
    await t.pump();
    final rupay = find.byWidgetPredicate((w) => w is Image && '${w.image}'.contains('rupay'));
    await t.scrollUntilVisible(rupay, 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 300)); // the card's header into view
    await settle(t);
    expect(rupay, findsOneWidget);
    await shot('21-network-logos-more');
  }, skip: !hasLogos);

  testPhone('without any logo files every card shows its network as a word mark', (t) async {
    phone(t);
    final c = await sampleLedger();
    final cards = c.state.cards.toList();
    for (final (i, net) in ['visa', 'mastercard', 'rupay'].indexed) {
      c.saveCard(cards[i].copyWith(network: net));
    }
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await logosListed(t);
    final found = NetworkLogos.paths.value;
    addTearDown(() => NetworkLogos.paths.value = found);
    NetworkLogos.paths.value = {};
    await t.tap(find.text('Cards').last);
    await settle(t);
    expect(find.text('VISA'), findsWidgets);
    expect(find.byType(Image), findsNothing);
  });

  testPhone('the calculator opens without the keyboard, and a tap on empty space puts it away', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Cards').last);
    await settle(t);
    await t.tap(find.byTooltip('Card → bank transfer calculator'));
    await settle(t);
    expect(t.testTextInput.isVisible, isFalse); // no keyboard over the results on open

    await t.tap(find.widgetWithText(TextField, 'Amount to reach your bank (₹)'));
    await t.pump();
    expect(t.testTextInput.isVisible, isTrue);
    await t.tap(find.text('Card → bank transfer')); // the title: nothing tappable there
    await t.pump();
    expect(t.testTextInput.isVisible, isFalse);
    expect(FocusManager.instance.primaryFocus?.context?.widget, isNot(isA<EditableText>()));
  });

  testPhone('swipe a transaction left to delete it, with Undo', (t) async {
    phone(t);
    final c = await sampleLedger();
    final before = c.state.txns.length;
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Transactions').last);
    await settle(t);
    final row = find.byType(Dismissible).first;
    await t.drag(row, const Offset(-500, 0));
    await settle(t);
    expect(c.state.txns.length, before - 1); // no second question
    expect(find.text('Transaction deleted'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(c.state.txns.length, before);
  });

  testPhone('a transaction date is picked on the iOS wheel', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Transactions').last);
    await settle(t);
    await t.tap(find.byTooltip('Add expense'));
    await settle(t);
    await t.tap(find.byIcon(Icons.calendar_today));
    await settle(t);
    expect(find.byType(CupertinoDatePicker), findsOneWidget);
    await shot('22-date-wheel');
    // one notch up on the day wheel: the day before
    await t.drag(find.textContaining('18').last, const Offset(0, 34), touchSlopY: 0);
    await settle(t);
    await t.tap(find.text('Done'));
    await settle(t);
    expect(find.byType(CupertinoDatePicker), findsNothing);
    expect(find.text('Thu, 17 Dec 2026'), findsOneWidget);
  });

  testPhone('long-press a card: it lifts out above its actions; ••• opens the same menu', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Cards').last);
    await settle(t);
    final tile = find.byType(CardTile).first;
    final card = t.widget<CardTile>(tile).card;
    final due = c.view.latestStmtByCard[card.id]!;
    expect(LedgerView.owedOf(due), greaterThan(0));

    await t.longPress(tile);
    await settle(t);
    // the tile's own button also says Record payment: the menu's is the last
    expect(find.text('Record payment'), findsNWidgets(2));
    for (final label in ['Add expense', 'Statement transactions', 'All transactions', 'Edit card', 'Delete card…']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    await shot('23-card-menu');
    await t.tap(find.text('Record payment').last);
    await settle(t);
    expect(c.view.latestStmtByCard[card.id]!.paid, isTrue);
    expect(find.textContaining('Recorded as paid'), findsOneWidget);

    // a paid statement offers to take the payment back
    await t.longPress(find.byType(CardTile).first);
    await settle(t);
    await t.tap(find.text('Mark as unpaid'));
    await settle(t);
    expect(c.view.latestStmtByCard[card.id]!.paid, isFalse);

    // the ••• button: the same actions, under the button, without lifting the card
    await t.tap(find.byTooltip('More actions for ${card.name}'));
    await settle(t);
    expect(find.text('Upload statement PDF'), findsOneWidget);
    await shot('25-card-button-menu');
    await t.tap(find.text('Edit card'));
    await settle(t);
    expect(find.byType(CardEditor), findsOneWidget);
  });

  testPhone('long-press a transaction: duplicate it, copy its amount, delete it', (t) async {
    phone(t);
    final c = await sampleLedger();
    final before = c.state.txns.length;
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Transactions').last);
    await settle(t);
    final row = find.byType(TxnRow).first;
    final txn = t.widget<TxnRow>(row).txn;

    await t.longPress(row);
    await settle(t);
    for (final label in ['Edit', 'Duplicate', 'Copy amount', 'Card transactions', 'Delete']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await shot('24-txn-menu');
    await t.tap(find.text('Duplicate'));
    await settle(t);
    expect(find.byType(TxnEditor), findsOneWidget);
    await t.tap(find.text('Save'));
    await settle(t);
    expect(c.state.txns.length, before + 1);
    final copy = c.state.txns.last;
    expect(copy.id, isNot(txn.id));
    expect((copy.desc, copy.amount, copy.cardId), (txn.desc, txn.amount, txn.cardId));
    expect(copy.date, c.view.today);

    // tapping the lifted row opens it, as a tap on the row does
    await t.longPress(find.byType(TxnRow).first);
    await settle(t);
    await t.tap(find.byType(TxnRow).last, warnIfMissed: false); // the lifted copy ignores touches; what holds it takes the tap
    await settle(t);
    expect(find.text('Edit expense'), findsOneWidget);
    await t.tap(find.text('Cancel').last);
    await settle(t);

    final first = t.widget<TxnRow>(find.byType(TxnRow).first).txn;
    await t.longPress(find.byType(TxnRow).first);
    await settle(t);
    await t.tap(find.text('Copy amount'));
    await settle(t);
    expect(copied, isNotNull);
    expect(double.parse(copied!), (first.kind == TxnKind.cashback ? first.cashback : first.amount).abs());

    await t.longPress(find.byType(TxnRow).first);
    await settle(t);
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(c.state.txns.length, before);
    expect(find.text('Transaction deleted'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(c.state.txns.length, before + 1);
  });

  testPhone('Face ID lock: turned on in Settings, asked for again after time away', (t) async {
    phone(t);
    final c = await sampleLedger();
    final auth = FakeAuth();
    final store = MemoryAppLockStore();
    final lock = AppLock(auth: auth, store: store);
    await t.pumpWidget(ledgerApp(c, lock: lock));
    await settle(t);
    expect(find.text('Card Ledger is locked'), findsNothing);
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.scrollUntilVisible(find.text('Face ID lock'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    await t.tap(find.text('Face ID lock'));
    await settle(t);
    expect(lock.enabled, isTrue);
    expect(auth.asked, ['Turn on the lock for Card Ledger']);
    expect(store.data, contains('"on":true'));
    expect(find.text('After 1 minute'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Require unlock'), 100, scrollable: find.byType(Scrollable).first);
    await settle(t);
    await shot('26-privacy-settings');

    await t.tap(find.text('Require unlock'));
    await settle(t);
    expect(find.byType(CupertinoActionSheet), findsOneWidget);
    await t.tap(find.text('Immediately'));
    await settle(t);
    expect(lock.lockAfter, Duration.zero);
    expect(store.data, contains('"afterSec":0'));

    // to the app switcher: the ledger is covered at once
    auth.result = AuthResult.cancelled;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(lock.covered, isTrue);
    leave(t);
    await t.pump();
    // back: locked, and Face ID asked for straight away (cancelled here)
    comeBack(t);
    await settle(t);
    expect(lock.locked, isTrue);
    expect(auth.asked.last, 'Unlock Card Ledger');
    expect(find.text('Card Ledger is locked'), findsOneWidget);
    auth.result = AuthResult.success;
    await t.tap(find.text('Unlock with Face ID'));
    await settle(t);
    expect(find.text('Card Ledger is locked'), findsNothing);
    expect(find.text('Require unlock'), findsOneWidget); // back where it was
  });

  testPhone('with the lock on, the app opens locked; a short trip away does not lock it again', (t) async {
    phone(t);
    final c = await sampleLedger();
    final auth = FakeAuth(result: AuthResult.cancelled);
    var now = DateTime(2026, 12, 19, 9);
    final store = MemoryAppLockStore('{"on":true,"afterSec":60}');
    final lock = AppLock(auth: auth, store: store, clock: () => now);
    await t.pumpWidget(ledgerApp(c, lock: lock));
    await settle(t);
    expect(find.text('Card Ledger is locked'), findsOneWidget);
    expect(find.text('Unlock with Face ID'), findsOneWidget);
    await shot('27-lock-screen');
    // the ledger underneath takes no taps
    await t.tap(find.text('Cards').last, warnIfMissed: false);
    await t.pump();
    expect(find.text('Card Ledger is locked'), findsOneWidget);

    auth.result = AuthResult.failed;
    await t.tap(find.text('Unlock with Face ID'));
    await settle(t);
    expect(find.text('Not recognised. Try again.'), findsOneWidget);
    auth.result = AuthResult.success;
    await t.tap(find.text('Unlock with Face ID'));
    await settle(t);
    expect(find.text('Card Ledger is locked'), findsNothing);

    // 40 seconds in another app: still open
    final asked = auth.asked.length;
    leave(t);
    await t.pump();
    now = now.add(const Duration(seconds: 40));
    comeBack(t);
    await settle(t);
    expect(lock.locked, isFalse);
    expect(auth.asked.length, asked);
    // two minutes: locked
    leave(t);
    await t.pump();
    now = now.add(const Duration(minutes: 2));
    comeBack(t);
    await settle(t);
    expect(lock.locked, isFalse); // Face ID answered at once
    expect(auth.asked.length, asked + 1);

    // turning it off asks first; a cancel leaves it on
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.scrollUntilVisible(find.text('Face ID lock'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    auth.result = AuthResult.cancelled;
    await t.tap(find.text('Face ID lock'));
    await settle(t);
    expect(lock.enabled, isTrue);
    auth.result = AuthResult.success;
    await t.tap(find.text('Face ID lock'));
    await settle(t);
    expect(lock.enabled, isFalse);
    expect(store.data, contains('"on":false'));
    expect(auth.asked.last, 'Turn off the lock for Card Ledger');
  });

  testPhone('an install that runs out: its date in Settings, a warning on the Overview for the last two days', (t) async {
    phone(t);
    var now = DateTime(2026, 12, 19, 10);
    final c = CardLedgerController(storage: MemoryLedgerStorage(), clock: () => now);
    await c.load();
    c.loadSample();
    await t.pumpWidget(ledgerApp(c, expires: DateTime(2026, 12, 26, 9, 40)));
    await settle(t);
    expect(find.textContaining('stops opening'), findsNothing);
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.scrollUntilVisible(find.text('This install'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    expect(find.text('Works until Sat, 26 Dec, 9:40 AM'), findsOneWidget);
    expect(find.textContaining('7 days left'), findsOneWidget);
    await shot('28-install-expiry');
    await t.tap(find.text('Overview').last);
    await settle(t);

    // left in the background: the warning is there when the app comes back
    Future<void> backAt(DateTime d) async {
      leave(t);
      await t.pump();
      now = d;
      comeBack(t);
      await settle(t);
    }

    await backAt(DateTime(2026, 12, 24, 9, 39)); // a minute more than two days
    expect(find.textContaining('stops opening'), findsNothing);
    await backAt(DateTime(2026, 12, 24, 9, 40));
    expect(find.text('Card Ledger stops opening on Sat, 26 Dec at 9:40 AM'), findsOneWidget);
    await shot('29-install-warning');
    await backAt(DateTime(2026, 12, 25, 20));
    expect(find.text('Card Ledger stops opening tomorrow at 9:40 AM'), findsOneWidget);
    await backAt(DateTime(2026, 12, 26, 8));
    expect(find.text('Card Ledger stops opening today at 9:40 AM'), findsOneWidget);
    await backAt(DateTime(2026, 12, 26, 9, 41));
    expect(find.text('This install of Card Ledger has run out'), findsOneWidget);
  });

  testPhone('an install that runs out next year shows the year', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c, expires: DateTime(2027, 12, 18, 9, 40)));
    await settle(t);
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.scrollUntilVisible(find.text('This install'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    expect(find.text('Works until Sat, 18 Dec 2027, 9:40 AM'), findsOneWidget);
  });

  testPhone('an install that does not run out says nothing about it', (t) async {
    phone(t);
    final c = await sampleLedger();
    await t.pumpWidget(ledgerApp(c));
    await settle(t);
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.scrollUntilVisible(find.text('Erase'), 200, scrollable: find.byType(Scrollable).first);
    await settle(t);
    expect(find.text('This install'), findsNothing);
  });

  test('the expiry date is read from the signing profile next to the executable', () async {
    final dir = await Directory.systemTemp.createTemp('card_ledger_install');
    addTearDown(() => dir.delete(recursive: true));
    final exe = '${dir.path}${Platform.pathSeparator}Runner';
    expect(await readInstallExpiry(executable: exe), isNull); // an App Store copy has no profile
    final profile = File('${dir.path}${Platform.pathSeparator}embedded.mobileprovision');
    await profile.writeAsBytes([
      0x30, 0x82, 0xff, 0x00, 0x80, // the signed envelope around the property list is binary
      ...'<plist><dict><key>CreationDate</key><date>2026-12-19T04:10:25Z</date>'
              '<key>ExpirationDate</key>\n\t<date>2026-12-26T04:10:25Z</date></dict></plist>'
          .codeUnits,
      0x00, 0xfe,
    ]);
    expect(await readInstallExpiry(executable: exe), DateTime.utc(2026, 12, 26, 4, 10, 25));
    await profile.writeAsBytes([0x30, 0x82, 0xff]);
    expect(await readInstallExpiry(executable: exe), isNull);
  });

  testWidgets('a meter is filled from the start, as far as its percentage', (t) async {
    const fill = Color(0xff0000ff);
    Future<Size> filled(double pct) async {
      await t.pumpWidget(
        MaterialApp(
          theme: CardLedgerTheme.light(),
          home: Center(
            child: SizedBox(
              width: 200,
              child: Column(children: [Meter(pct: pct, color: fill, height: 8)]),
            ),
          ),
        ),
      );
      final bar = find.byWidgetPredicate((w) => w is ColoredBox && w.color == fill);
      expect(t.getSize(find.byType(Meter)), const Size(200, 8));
      expect(t.getTopLeft(bar), t.getTopLeft(find.byType(Meter)));
      return t.getSize(bar);
    }

    expect(await filled(25), const Size(50, 8));
    expect(await filled(0), const Size(0, 8));
    expect(await filled(140), const Size(200, 8));
  });
}
