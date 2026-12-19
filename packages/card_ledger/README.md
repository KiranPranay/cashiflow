# card_ledger

Card Ledger as a Flutter module: statement dues, spends, cashback, limits and
shared spends across many credit cards, stored **only on the device**. It is
the mobile port of the Card Ledger web app and reads and writes the same JSON
backup format, so a ledger moves between the two without losing anything.

It is built to drop into another Flutter app (e.g. Cashi Flow), either as one
screen or piece by piece.

- **Dependencies:** Flutter, `path_provider`, `webview_flutter` and
  `local_auth` (official packages). It uses no state-management, routing or
  database package, so it can't clash with the host app's versions
  (Riverpod, go_router, Hive, …).
- **Theming:** `CardLedgerHome` takes the host's colours and type, and fits
  them with its own shapes and spacing (`CardLedgerTheme.forHost`), so a
  host's card margins or see-through app bar don't break its layouts. The
  paid / due-soon / overdue colours come from `LedgerPalette`, which the host
  can override.
- **Platforms:** iPhone looks and behaves like iOS; elsewhere it uses
  Material's navigation bar, app bar, menus and date picker.
- **Storage:** a JSON file in the app's Application Support folder; backups
  and exports in Documents. Swappable via `LedgerStorage`.

## Add it to an app

```yaml
# pubspec.yaml of the host app
dependencies:
  card_ledger:
    path: packages/card_ledger     # wherever the package sits
```

Requires Dart ≥ 3.9.2 and Flutter ≥ 3.35.

## Ways to use it

### 1. The whole module as one screen

```dart
import 'package:card_ledger/card_ledger.dart';

GoRoute(path: '/cards', builder: (_, __) => const CardLedgerHome());
```

`CardLedgerHome` has its own bottom navigation (Overview, Transactions,
Cards, Settings). With no controller given, it creates one and loads the
ledger from the default location.

### 2. One shared controller, plus a dashboard card

Create one controller for the app, then use it for the module route and for
small widgets on the host's own screens. With Riverpod (as in Cashi Flow):

```dart
import 'package:card_ledger/card_ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// One Card Ledger for the whole app, loaded on first use.
final cardLedgerProvider = ChangeNotifierProvider<CardLedgerController>(
  (ref) => CardLedgerController()..load(),
);

/// The full module as one route.
final cardLedgerRoute = GoRoute(
  path: '/cards',
  builder: (context, state) => Consumer(
    builder: (context, ref, _) => CardLedgerHome(controller: ref.watch(cardLedgerProvider)),
  ),
);

/// Credit-card dues on the host dashboard; tap to open the module.
class CardLedgerDashboardCard extends ConsumerWidget {
  const CardLedgerDashboardCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => CardLedgerDuesSummary(
        controller: ref.watch(cardLedgerProvider),
        onTap: () => context.push('/cards'),
      );
}
```

Then add `cardLedgerRoute` to the `GoRouter` routes and put
`const CardLedgerDashboardCard()` on the dashboard. Cashi Flow does this, with
a dashboard section of its own built on `controller.view.paymentPicture()`
(`lib/presentation/cards/`).

#### On Android: lend it your file picker and share sheet

On iPhone the package picks PDFs through a web file input, and its backups
are in the Files app. Android has neither, so give the controller both
through `HostFiles`. Without them, statement PDFs can't be uploaded, backups
can't be restored from a file, and saved backups can't leave the app:

```dart
CardLedgerController(
  files: HostFiles(
    pick: (extension) async { … },   // file_picker → (name:, bytes:) or null
    share: (path) async { … },       // share_plus
  ),
)
```

Statement sync also needs the `INTERNET` permission in the host's main
`AndroidManifest.xml` (Flutter's template has it only for debug builds).

The host's own backup and "erase everything" don't cover Card Ledger's data.
Use `state.encode()`, `previewRestore`/`restore` and `eraseAll()` if they
should.

### 3. Single screens or panels in your own layout

Put a `CardLedgerScope` above them:

```dart
CardLedgerScope(
  controller: controller,
  child: const LedgerCardsScreen(),     // or LedgerOverviewScreen, LedgerTransactionsScreen, LedgerSettingsScreen
)
```

Panels for a host's own pages: `PaymentSummaryPanel`, `DuesBoard`,
`OwedPanel`, `CardTile`, `TrendChart`, `CardLedgerDuesSummary`. Editors that
open as sheets: `openTxnEditor`, `openCardEditor`, `openCalculator`.

Pages pushed from inside the module (statement transactions, restore, …) carry
the scope with them, so they work even when the module itself is a route in
the host's navigator.

### 4. Data and rules only, no UI

```dart
import 'package:card_ledger/core.dart';   // pure Dart, no Flutter

final v = controller.view;                 // LedgerView over the current ledger
final p = v.paymentPicture();              // unpaid total, overdue, next due
final dues = v.duesBoard();                // latest statement per card, grouped
final month = v.spendSummary('2026-12');   // net spend, refunds, cashback
final cap = v.capCashback(card);           // quarterly cashback-cap progress
```

`CardLedgerController` is a `ChangeNotifier`. Listen to it to react to changes;
its methods (`saveTxn`, `setDuePaid`, `saveCard`, `restore`, …) make every
change and save it.

## Storage

| What | Where (iOS) |
|---|---|
| The ledger | `Application Support/card_ledger/card-ledger.v1.json`, written atomically |
| Backups (manual + daily automatic, last 30 kept) | `Documents/Card Ledger/Backups/` |
| CSV exports | `Documents/Card Ledger/Exports/` |

For backups to appear in **Files → On My iPhone**, the host app's
`ios/Runner/Info.plist` needs:

```xml
<key>UIFileSharingEnabled</key><true/>
<key>LSSupportsOpeningDocumentsInPlace</key><true/>
```

To keep the ledger somewhere else (an encrypted store, the host's database),
implement `LedgerStorage` and pass it: `CardLedgerController(storage: …)`.
`MemoryLedgerStorage` is there for tests and previews.

A ledger that can't be read at start-up is never overwritten: it is kept
aside as `card-ledger.v1.recovery.json`, and a banner says so.

## Compatibility with the web app

- Same object, same field names, schema version 3. A backup from the web app
  restores here, and a backup taken here restores in the web app.
- Fields the phone doesn't use yet (Gmail sync endpoints, statement-PDF
  passwords, Excel export bookkeeping, parser metadata) are kept untouched on
  every save.
- A backup from a newer schema is refused rather than half-loaded.

## Card-network logos

Cards and dues rows show the card's network. When `assets/logos/` holds the
network's logo (`visa.png`, `mastercard.png`, `rupay.png`, `amex.png`,
`diners.png`; PNG/WebP/JPEG) it is shown on a small white plate, as in the
web app; otherwise the text wordmark. The files are the networks' trademarks:
they are git-ignored, bundled only into your own build (see
`assets/logos/README.md`).

## Long-press menus

Long-press a card or a transaction for its actions. On iPhone this is the
system-style context menu: the item shrinks a little while held, then lifts
out above a blurred screen, with the actions below it. Tapping the lifted
transaction opens it. Elsewhere a Material popup menu opens where the finger
is. VoiceOver and TalkBack offer the same actions as custom actions.

- **Card:** Record payment (or Mark as unpaid), Add expense, Statement
  transactions, All transactions, Edit card, Upload statement PDF, Re-read
  statements, Mark as closed / Reopen, Delete card. The card's ••• button
  opens the same list.
- **Transaction:** Edit, Duplicate (a new row dated today, for a repeat
  bill), Copy amount, Card transactions, Delete (with Undo, like swiping).

`LongPressMenu`, `LedgerMenuButton` and `LedgerAction` are exported, so a
host can use them for its own lists.

## App lock (Face ID)

**Settings → Privacy → Face ID lock** makes the app ask for Face ID (or
Touch ID, or the device passcode, which always works too) when it opens.
**Require unlock** sets how long the app can be away before it asks again:
immediately, or after 1, 5 or 15 minutes. While the lock is on, the app's
screen is covered in the app switcher. Turning the lock on or off asks for
Face ID first.

The setting belongs to the device, not the ledger. It is kept in its own
file (`app-lock.json`, next to the ledger), not in backups, so restoring a
backup leaves it as it is. If the device's passcode is removed, the lock
lets you in rather than locking you out.

The lock is opt-in for a host app. `CardLedgerApp` has it. A host wraps its
own app in `AppLockGate`, usually in `MaterialApp.builder`:

```dart
final lock = AppLock();   // keep one for the app's lifetime
MaterialApp(builder: (context, child) => AppLockGate(lock: lock, child: child!), …)
```

Settings shows the Privacy section only when a gate is above it. A host
that uses the lock needs:
- `NSFaceIDUsageDescription` in its iOS `Info.plist`;
- on Android, a `MainActivity` that extends `FlutterFragmentActivity`
  (see the `local_auth` docs).

A host without the gate needs neither, because `local_auth` is never
called.

## Install expiry

An app signed with a personal Apple ID stops opening after 7 days.
`CardLedgerApp` shows the date under **Settings → This install**, and the
Overview warns from two days before. The warning appears in the app, so it is
only seen when the app is opened.

The date comes from `embedded.mobileprovision`, the signing profile inside the
installed app (`readInstallExpiry`), so it moves on with each reinstall. An App
Store or TestFlight copy has no such file and shows nothing. Nor does
`CardLedgerHome` inside a host app.

## Statement PDFs and Gmail sync

**Settings → Statement sync** reads bank statement PDFs straight from Gmail,
the same way the web app does:

1. The web app's Apps Script (`gmail-sync/Code.gs`, deployed in your own Google
   account) lists the statement emails and serves each PDF. Add its `/exec`
   URL and TOKEN under **Gmail connections**, or restore a web-app backup,
   which carries them over.
2. Each PDF is decrypted and read **on the phone** with the bank's password
   (**Statement PDF passwords**; "OLD, NEW" when a bank changes it). Tap a
   bank to change or remove its password, or **Add** one before any sync has
   seen the bank. A saved password that fails to open the latest statement is
   flagged **Not working** there and on the Overview. Passwords never leave
   the device.
3. The statement's due, rows, limit, cashback cap and network land on its card.
   A card is created the first time its number appears. Re-reading keeps "paid"
   ticks, "spent for" marks and receipts.

Also: **Read a PDF from Files** (a statement that isn't in Gmail), **Re-read**
for one statement or one card, a parser-version back-fill, and closed cards'
statements set aside. These behave as in the web app.

**How it reads PDFs.** The bank parsers are *not* re-implemented in Dart. They
are extracted from the web app and run with the same pdf.js (3.11.174, bundled,
offline) in a hidden WebView (`assets/statement/`). The web app stays the one
place parsers are tuned: `parsers.js` is generated from it, so fix a parser
there and extract it again rather than editing the copy here.

The sync logic itself (what to read, which card, what to replace or keep) is
Dart (`lib/src/statements/statement_sync.dart`), ported from the web app's
`stmtSync`, with unit tests. `StatementEngine` and `StatementEndpoint` are
interfaces, so a host can supply its own.

## Not in this version

- The Excel workbook export (CSV export is here).

## Development

```sh
flutter test                 # unit + widget tests
flutter analyze
# Write screenshots of the screens to test/goldens (git-ignored: they depend on
# the machine's fonts):
CARD_LEDGER_SCREENSHOTS=1 flutter test --update-goldens
```

Layout: `lib/src/core` (pure Dart: models, rules, formatting, import),
`lib/src/data` (controller, storage), `lib/src/ui` (screens and widgets).
