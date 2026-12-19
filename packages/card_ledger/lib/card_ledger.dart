/// Card Ledger — credit-card dues, transactions, cashback and limits, stored
/// locally on the device. Use the whole thing, or just the pieces:
///
/// * [CardLedgerApp] — a complete app (MaterialApp included).
/// * [CardLedgerHome] — the full module as one screen, for a host app's router.
/// * [LedgerOverviewScreen], [LedgerTransactionsScreen], [LedgerCardsScreen],
///   [LedgerSettingsScreen] — single screens (put a [CardLedgerScope] above).
/// * [CardLedgerDuesSummary], [PaymentSummaryPanel], [DuesBoard] — widgets
///   for a host app's own dashboard.
/// * [CardLedgerController] + `package:card_ledger/core.dart` — the data and
///   rules without any UI.
/// * [AppLockGate] + [AppLock] — the optional Face ID lock, for a host app
///   that wants it (CardLedgerApp has it).
library;

export 'core.dart';
export 'src/data/host_files.dart';
export 'src/data/install_expiry.dart' show readInstallExpiry, provisionExpiry;
export 'src/data/ledger_controller.dart';
export 'src/data/ledger_storage.dart';
export 'src/statements/statement_endpoint.dart' show StatementEndpoint, HttpStatementEndpoint, StatementEmail, StatementPayload;
export 'src/statements/statement_engine.dart' show StatementEngine, StatementRead;
export 'src/statements/statement_sync.dart' show SyncReport, SyncAccount, StatementSyncer;
export 'src/statements/webview_engine.dart' show WebViewStatementEngine;
export 'src/ui/app_lock.dart'
    show AppLock, AppLockGate, AppLockScope, AppLockSettings, AppLockStore, FileAppLockStore, MemoryAppLockStore, DeviceAuth, LocalDeviceAuth, DeviceUnlock, AuthResult;
export 'src/ui/calculator.dart' show TransferCalculator, openCalculator;
export 'src/ui/card_editor.dart' show CardEditor, openCardEditor;
export 'src/ui/cards_screen.dart' show LedgerCardsScreen, CardTile;
export 'src/ui/dues.dart' show CardLedgerDuesSummary, PaymentSummaryPanel, DuesBoard, DueTile;
export 'src/ui/home.dart' show CardLedgerHome, CardLedgerApp;
export 'src/ui/item_menu.dart' show LedgerAction, LedgerActionGroups, LongPressMenu, LedgerMenuButton, showIosMenu;
export 'src/ui/overview_screen.dart' show LedgerOverviewScreen, TrendChart;
export 'src/ui/people.dart' show OwedPanel, PeopleScreen, ReceiptSheet;
export 'src/ui/scope.dart';
export 'src/ui/settings_screen.dart' show LedgerSettingsScreen, RestorePage, PasteImportPage, CategoriesPage;
export 'src/ui/pdf_upload.dart' show uploadStatementPdf;
export 'src/ui/statements_screen.dart' show StatementsPage, StatementPdfFilesPage, SyncStatementsButton, StatementEngineHost, runStatementSync;
export 'src/ui/theme.dart';
export 'src/ui/transactions_screen.dart' show LedgerTransactionsScreen, TxnRow;
export 'src/ui/txn_editor.dart' show TxnEditor, openTxnEditor;
