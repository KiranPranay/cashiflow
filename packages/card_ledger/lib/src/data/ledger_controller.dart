import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/format.dart';
import '../core/json_util.dart';
import '../core/ledger_state.dart';
import '../core/ledger_view.dart';
import '../core/models.dart';
import '../core/paste_import.dart';
import '../core/sample_data.dart';
import '../core/txn_rules.dart';
import '../statements/statement_endpoint.dart';
import '../statements/statement_engine.dart';
import '../statements/statement_sync.dart';
import '../statements/webview_engine.dart';
import 'host_files.dart';
import 'ledger_storage.dart';

/// Why the stored ledger could not be read at start-up.
enum LoadIssue { unreadable, shape, storageError }

/// What a backup file holds, checked and ready to replace the ledger.
class RestorePreview {
  const RestorePreview._(this._raw, this.cards, this.txns, this.dues, this.accounts);
  final JsonMap _raw;
  final int cards;
  final int txns;
  final int dues;
  final int accounts;
}

/// Owns the ledger: loads it, applies every change, saves it (atomically) and
/// takes the automatic daily backup. Listen to it to rebuild on change.
///
/// One controller per ledger. A host app can create it once and share it with
/// `CardLedgerScope`, or let `CardLedgerHome` create its own.
class CardLedgerController extends ChangeNotifier {
  /// [statementEngine] and [statementEndpoint] read statements; the defaults
  /// are the bundled WebView engine and the Gmail Apps Script over HTTPS.
  CardLedgerController({
    LedgerStorage? storage,
    DateTime Function()? clock,
    StatementEngine Function()? statementEngine,
    StatementEndpoint? statementEndpoint,
    this.files = const HostFiles(),
  }) : _storage = storage,
       _clock = clock ?? DateTime.now,
       _engineFactory = statementEngine ?? WebViewStatementEngine.new,
       _endpoint = statementEndpoint;

  LedgerStorage? _storage;
  final DateTime Function() _clock;
  final StatementEngine Function() _engineFactory;
  final StatementEndpoint? _endpoint;

  /// The host app's file picker and share sheet, when it lends them.
  final HostFiles files;
  StatementEngine? _engine;

  LedgerState _state = LedgerState.empty();
  bool _loaded = false;
  Future<void>? _loading;
  LedgerView? _view;
  int _revision = 0;

  LoadIssue? loadIssue;
  String repairNote = '';
  bool saveFailed = false;
  String saveError = '';

  /// The storage in use (created on [load] when none was given).
  LedgerStorage? get storage => _storage;
  bool get loaded => _loaded;
  LedgerState get state => _state;
  int get revision => _revision;
  String get today => isoOf(_clock());

  /// The controller's clock (injectable for tests).
  DateTime get now => _clock();

  /// Read-only queries over the current ledger, rebuilt after each change
  /// (and when the date rolls over).
  LedgerView get view {
    final t = today;
    final v = _view;
    if (v != null && v.today == t) return v;
    return _view = LedgerView(_state, t);
  }

  /// Loads the ledger (once; later calls wait on the same load).
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    _storage ??= await FileLedgerStorage.standard();
    String? raw;
    try {
      raw = await _storage!.read();
    } catch (e) {
      loadIssue = LoadIssue.storageError;
      saveError = '$e';
    }
    JsonMap? parsed;
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final j = jsonDecode(raw);
        if (j is Map && j['cards'] is List && j['txns'] is List) {
          parsed = asMap(j);
        } else {
          loadIssue = LoadIssue.shape;
        }
      } catch (_) {
        loadIssue = LoadIssue.unreadable;
      }
      // never quietly start fresh over data that could not be read
      if (parsed == null) {
        try {
          await _storage!.keepRecovery(raw);
        } catch (_) {}
      }
    }
    if (parsed != null) {
      final r = LedgerState.normalize(parsed, today: today);
      _state = r.state;
      repairNote = r.repairNote;
    } else {
      _state = LedgerState.empty();
    }
    _loaded = true;
    _changed(save: false);
  }

  void _changed({bool save = true}) {
    _revision++;
    _view = null;
    notifyListeners();
    if (save) _scheduleSave();
  }

  // ------------------------------------------------------------- persistence

  Future<void> _writeChain = Future.value();
  Timer? _autoBackupTimer;

  void _scheduleSave() {
    final json = _state.encode(pretty: false);
    _writeChain = _writeChain.then((_) async {
      try {
        await _storage!.write(json);
        if (saveFailed) {
          saveFailed = false;
          saveError = '';
          notifyListeners();
        }
      } catch (e) {
        saveFailed = true;
        saveError = '$e';
        notifyListeners();
      }
    });
    // a burst of changes makes one backup, a moment after the last of them
    _autoBackupTimer?.cancel();
    _autoBackupTimer = Timer(const Duration(milliseconds: 1500), () => unawaited(_maybeAutoBackup()));
  }

  /// Waits for pending writes (tests, and before the app is backgrounded).
  Future<void> flush() async {
    await _writeChain;
  }

  /// Saves again after a failure.
  void retrySave() => _scheduleSave();

  @override
  void dispose() {
    _autoBackupTimer?.cancel();
    _engine?.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- preferences

  Object? pref(String key) => _state.ui[key];

  void setPref(String key, Object? value) {
    if (value == null) {
      _state.ui.remove(key);
    } else {
      _state.ui[key] = value;
    }
    _changed();
  }

  /// 'system' | 'light' | 'dark'.
  String get themeMode => (pref('theme') as String?) ?? 'system';

  /// 'daily' (default) | 'off'.
  String get autoBackupMode {
    final m = pref('autoBackup');
    return m == 'off' ? 'off' : 'daily';
  }

  bool get includeOthers => pref('inclOthers') == true;
  set includeOthers(bool v) => setPref('inclOthers', v);

  // ------------------------------------------------------------ transactions

  /// Adds (no [existing]) or edits a transaction from the form's values.
  /// Only the fields the form owns are written, so an imported row keeps its
  /// provenance (statement, Gmail id, created time).
  Txn saveTxn({
    Txn? existing,
    required String date,
    required double amount,
    required String kindChoice,
    required String cardId,
    String? categoryId,
    String desc = '',
    double cashback = 0,
    String forId = '',
  }) {
    final r = resolveTxn(kindChoice, amount, existing);
    // a bill payment or cashback credit is never "for" anyone
    final shareable = r.kind != TxnKind.payment && r.kind != TxnKind.cashback;
    final lockedOwner = existing != null && existing.isSettled;
    final who = lockedOwner ? existing.forId : (shareable ? forId : '');
    final cat = (categoryId == null || categoryId.isEmpty) ? '' : categoryId;
    Txn t;
    if (existing != null) {
      t = existing.copyWith(
        date: date,
        amount: r.amount,
        kind: r.kind,
        cardId: cardId,
        categoryId: cat,
        desc: desc,
        cashback: cashback,
        forId: who,
      );
      final i = _state.txns.indexWhere((x) => x.id == existing.id);
      if (i >= 0) _state.txns[i] = t;
    } else {
      t = Txn(
        id: newId(),
        created: _clock().millisecondsSinceEpoch,
        cardId: cardId,
        date: date,
        amount: r.amount,
        kind: r.kind,
        categoryId: cat,
        desc: desc,
        cashback: cashback,
        forId: who,
      );
      _state.txns.add(t);
    }
    _changed();
    return t;
  }

  /// Deletes a row; returns what is needed to put it back.
  ({Txn txn, int index, List<Receipt> rcpts})? deleteTxn(String id) {
    final i = _state.txns.indexWhere((t) => t.id == id);
    if (i < 0) return null;
    final t = _state.txns.removeAt(i);
    final before = List.of(_state.rcpts);
    // a receipt exists to settle spends: drop the reference, and the receipt
    // itself once it has nothing left to settle
    _state.rcpts = _state.rcpts
        .map((r) => r.txnIds.contains(id) ? Receipt.fromJson({...r.toJson(), 'txnIds': r.txnIds.where((x) => x != id).toList()}) : r)
        .where((r) => r.txnIds.isNotEmpty)
        .toList();
    _changed();
    return (txn: t, index: i, rcpts: before);
  }

  void undoDeleteTxn(({Txn txn, int index, List<Receipt> rcpts}) undo) {
    _state.txns.insert(undo.index.clamp(0, _state.txns.length), undo.txn);
    _state.rcpts = undo.rcpts;
    _changed();
  }

  /// Adds pasted rows to a card; returns how many.
  int importRows(List<ImportRow> rows, String cardId) {
    final now = _clock().millisecondsSinceEpoch;
    final v = view;
    for (final r in rows) {
      _state.txns.add(
        Txn(
          id: newId(),
          created: now,
          cardId: cardId,
          kind: r.amount < 0 ? TxnKind.refund : TxnKind.spend,
          categoryId: r.amount >= 0 ? v.categorize(r.desc) : '',
          date: r.date,
          amount: r.amount,
          desc: r.desc,
          cashback: r.cashback,
        ),
      );
    }
    _changed();
    return rows.length;
  }

  // ------------------------------------------------------------------- cards

  String nextCardColor() => kCardColors[_state.cards.length % kCardColors.length];

  /// Adds or replaces (same id) a card.
  void saveCard(LedgerCard card) {
    final i = _state.cards.indexWhere((c) => c.id == card.id);
    if (i >= 0) {
      _state.cards[i] = card;
    } else {
      _state.cards.add(card);
    }
    _changed();
  }

  /// Deletes a card with its rows, dues and card-number mapping.
  void deleteCard(String id) {
    _state.cards.removeWhere((c) => c.id == id);
    _state.txns.removeWhere((t) => t.cardId == id);
    _state.dues.removeWhere((d) => d.cardId == id);
    _state.gmailMap.removeWhere((k, v) => v == id);
    final setAside = asMap(_state.stmt['setAside']);
    final done = asMap(_state.stmt['done']);
    setAside.removeWhere((gid, cid) {
      if (cid == id) done.remove(gid);
      return cid == id;
    });
    _changed();
  }

  void closeCard(String id) => _updateCard(id, (c) => c.copyWith(closed: today));
  void reopenCard(String id) {
    _updateCard(id, (c) => c.copyWith(closed: null));
    // statements set aside for this card can be read again
    final setAside = asMap(_state.stmt['setAside']);
    final done = asMap(_state.stmt['done']);
    setAside.removeWhere((gid, cid) {
      if (cid == id) done.remove(gid);
      return cid == id;
    });
  }

  void _updateCard(String id, LedgerCard Function(LedgerCard) f) {
    final i = _state.cards.indexWhere((c) => c.id == id);
    if (i < 0) return;
    _state.cards[i] = f(_state.cards[i]);
    _changed();
  }

  /// Cards with no rows and no dues.
  List<LedgerCard> get unusedCards {
    final used = {..._state.txns.map((t) => t.cardId), ..._state.dues.map((d) => d.cardId)};
    return _state.cards.where((c) => !used.contains(c.id)).toList();
  }

  int removeUnusedCards() {
    final gone = unusedCards.map((c) => c.id).toSet();
    _state.cards.removeWhere((c) => gone.contains(c.id));
    _state.gmailMap.removeWhere((k, v) => gone.contains(v));
    _changed();
    return gone.length;
  }

  // -------------------------------------------------------------------- dues

  /// Records a statement as paid here (it does not pay the bank).
  void setDuePaid(String dueId, bool paid) {
    final i = _state.dues.indexWhere((d) => d.id == dueId);
    if (i < 0) return;
    _state.dues[i] = _state.dues[i].copyWith(paid: paid);
    _changed();
  }

  // -------------------------------------------------------------- categories

  void saveCategory(SpendCategory c) {
    final i = _state.categories.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      _state.categories[i] = c;
    } else {
      _state.categories.add(c);
    }
    _changed();
  }

  /// Deletes a category; its rows become uncategorised.
  void deleteCategory(String id) {
    _state.categories.removeWhere((c) => c.id == id);
    for (var i = 0; i < _state.txns.length; i++) {
      if (_state.txns[i].categoryId == id) _state.txns[i] = _state.txns[i].copyWith(categoryId: '');
    }
    _changed();
  }

  /// Tags uncategorised purchases by keyword; returns how many changed.
  int retagUncategorised() {
    final v = view;
    var n = 0;
    for (var i = 0; i < _state.txns.length; i++) {
      final t = _state.txns[i];
      if (!t.countsAsSpend) continue;
      if (t.categoryId != null && t.categoryId!.isNotEmpty && v.catById(t.categoryId) != null) continue;
      final c = v.categorize(t.desc);
      if (c.isEmpty) continue;
      _state.txns[i] = t.copyWith(categoryId: c);
      n++;
    }
    if (n > 0) _changed();
    return n;
  }

  void resetCategories() {
    _state.categories = List.of(kDefaultCategories);
    _changed();
  }

  // ------------------------------------------------- spends for other people

  /// Finds (case-insensitively) or adds a person.
  Person? addPerson(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return null;
    final cut = clean.length > 60 ? clean.substring(0, 60) : clean;
    for (final p in _state.people) {
      if (p.name.toLowerCase() == cut.toLowerCase()) return p;
    }
    final p = Person(id: newId(), name: cut, created: _clock().millisecondsSinceEpoch);
    _state.people.add(p);
    _changed();
    return p;
  }

  void renamePerson(String id, String name) {
    final i = _state.people.indexWhere((p) => p.id == id);
    final clean = name.trim();
    if (i < 0 || clean.isEmpty) return;
    _state.people[i] = Person(id: id, name: clean, created: _state.people[i].created, extras: _state.people[i].extras);
    _changed();
  }

  /// Removes a person who has no spends left against them.
  bool removePerson(String id) {
    if (_state.txns.any((t) => t.forId == id)) return false;
    _state.people.removeWhere((p) => p.id == id);
    _changed();
    return true;
  }

  SavingsAccount addAccount({required String bank, required String last4, String nick = ''}) {
    final b = bank.trim();
    final l4 = last4.replaceAll(RegExp(r'\D'), '');
    final four = l4.length > 4 ? l4.substring(l4.length - 4) : l4;
    for (final a in _state.accts) {
      if (a.bank.trim().toLowerCase() == b.toLowerCase() && a.last4 == four) return a;
    }
    final a = SavingsAccount(id: newId(), bank: b, last4: four, nick: nick.trim());
    _state.accts.add(a);
    _changed();
    return a;
  }

  /// Records money received back; the ticked spends become settled.
  Receipt recordReceipt({
    required String personId,
    required String date,
    required List<String> txnIds,
    double? amount,
    String acctId = '',
    String app = '',
    String note = '',
  }) {
    final picked = txnIds.toSet();
    final settles = _state.txns.where((t) => picked.contains(t.id)).fold<double>(0, (a, t) => a + t.amount);
    if (app.isNotEmpty && !_state.apps.contains(app)) _state.apps.add(app);
    final r = Receipt(
      id: newId(),
      personId: personId,
      date: date,
      amount: amount ?? settles,
      settles: settles,
      acctId: acctId,
      app: app,
      note: note,
      txnIds: txnIds,
      created: _clock().millisecondsSinceEpoch,
    );
    _state.rcpts.add(r);
    for (var i = 0; i < _state.txns.length; i++) {
      if (picked.contains(_state.txns[i].id)) _state.txns[i] = _state.txns[i].copyWith(forId: personId, rcptId: r.id);
    }
    _state.ui['lastAcct'] = acctId;
    _state.ui['lastApp'] = app;
    _changed();
    return r;
  }

  /// Undoes a receipt: its spends go back to being owed.
  void undoReceipt(String rcptId) {
    for (var i = 0; i < _state.txns.length; i++) {
      if (_state.txns[i].rcptId == rcptId) _state.txns[i] = _state.txns[i].copyWith(rcptId: '');
    }
    _state.rcpts.removeWhere((r) => r.id == rcptId);
    _changed();
  }

  // ------------------------------------------------------------ sample data

  bool loadSample() {
    if (view.hasSampleData) return false;
    final v = view;
    final s = buildSampleData(today: today, existingCards: _state.cards.length, categorize: v.categorize);
    _state.cards.addAll(s.cards);
    _state.txns.addAll(s.txns);
    _state.dues.addAll(s.dues);
    _changed();
    return true;
  }

  void removeSample() {
    final gone = _state.cards.where((c) => c.sample).map((c) => c.id).toSet();
    _state.cards.removeWhere((c) => c.sample);
    _state.txns.removeWhere((t) => t.sample || gone.contains(t.cardId));
    _state.dues.removeWhere((d) => d.sample || gone.contains(d.cardId));
    _state.gmailMap.removeWhere((k, v) => gone.contains(v));
    _changed();
  }

  // ---------------------------------------------------------- destructive

  /// Clears every transaction, due and receipt; keeps cards, people,
  /// categories, statement settings and preferences.
  void clearImported() {
    _state.txns = [];
    _state.dues = [];
    _state.rcpts = [];
    _state.stmt['done'] = <String, dynamic>{};
    _changed();
  }

  void eraseAll() {
    if (syncing) throw StateError('a statement sync is running — wait for it to finish');
    _state = LedgerState.empty();
    loadIssue = null;
    repairNote = '';
    _changed();
  }

  void dismissLoadIssue() {
    loadIssue = null;
    repairNote = '';
    notifyListeners();
  }

  // ---------------------------------------------------- backup and restore

  bool get _hasData => _state.cards.any((c) => !c.sample) || _state.txns.any((t) => !t.sample);

  /// When the last backup was taken, or null.
  DateTime? get lastBackup {
    final s = _state.meta['lastBackup'];
    return s is String && s.isNotEmpty ? DateTime.tryParse(s)?.toLocal() : null;
  }

  /// Writes a full backup now; returns where it went.
  Future<String> backupNow({bool auto = false}) async {
    final now = _clock();
    final prev = _state.meta['lastBackup'];
    final prevAuto = _state.meta['lastAutoBackup'];
    final name = auto ? backupFileName(now).replaceFirst('card-ledger-backup-', 'card-ledger-autobackup-') : backupFileName(now);
    _state.meta['lastBackup'] = now.toUtc().toIso8601String();
    if (auto) _state.meta['lastAutoBackup'] = {'at': now.toUtc().toIso8601String(), 'name': name};
    try {
      final where = await _storage!.writeBackup(name, _state.encode());
      if (auto) await _storage!.pruneAutoBackups(30);
      _changedNoAutoBackup();
      return where;
    } catch (e) {
      _state.meta['lastBackup'] = prev;
      if (prevAuto == null) {
        _state.meta.remove('lastAutoBackup');
      } else {
        _state.meta['lastAutoBackup'] = prevAuto;
      }
      rethrow;
    }
  }

  void _changedNoAutoBackup() {
    _revision++;
    _view = null;
    notifyListeners();
    final json = _state.encode(pretty: false);
    _writeChain = _writeChain.then((_) async {
      try {
        await _storage!.write(json);
      } catch (e) {
        saveFailed = true;
        saveError = '$e';
        notifyListeners();
      }
    });
  }

  Future<void> _maybeAutoBackup() async {
    if (autoBackupMode == 'off' || !_hasData) return;
    final last = lastBackup;
    if (last != null && isoOf(last) == today) return; // one a day
    try {
      await backupNow(auto: true);
    } catch (_) {
      // a failed automatic backup must not disturb the user; the Data screen
      // still shows how old the last good one is
    }
  }

  Future<String> exportCsv() {
    final now = _clock();
    String p(int n) => n.toString().padLeft(2, '0');
    return _storage!.writeExport('card-ledger-transactions-${now.year}-${p(now.month)}-${p(now.day)}.csv', view.exportCsv());
  }

  Future<List<BackupFile>> listBackups() => _storage!.listBackups();

  Future<String> readFile(String path) => _storage!.readFile(path);

  /// Checks a backup's text. Throws a [FormatException] with the reason when
  /// it cannot be restored.
  RestorePreview previewRestore(String text) {
    Object? b;
    try {
      b = jsonDecode(text);
    } catch (_) {
      throw const FormatException('the file is not valid JSON');
    }
    final why = validateBackup(b);
    if (why != null) throw FormatException(why);
    final m = asMap(b);
    final sync = m['sync'];
    return RestorePreview._(
      m,
      (m['cards'] as List).length,
      (m['txns'] as List).length,
      m['dues'] is List ? (m['dues'] as List).length : 0,
      sync is Map && sync['accounts'] is List ? (sync['accounts'] as List).length : 0,
    );
  }

  /// Replaces the whole ledger with a checked backup. Returns the repair note.
  String restore(RestorePreview p) {
    if (syncing) throw StateError('a statement sync is running — wait for it to finish');
    final r = LedgerState.normalize(p._raw, today: today);
    _state = r.state;
    loadIssue = null;
    repairNote = r.repairNote;
    _changed();
    return r.repairNote;
  }
  // ------------------------------------------------------ statement sync

  /// A statement read or sync is running.
  bool syncing = false;

  /// What the running sync is doing ('' when idle).
  String syncProgress = '';

  /// The last sync's outcome (this session).
  SyncReport? lastSyncReport;

  /// The last upload's outcome (this session).
  String lastUploadMessage = '';

  /// Text of every statement read this session, for diagnosing a misread.
  final Map<String, StatementDebug> statementDebug = {};

  StatementEngine get _statementEngine => _engine ??= _engineFactory();

  JsonMap get _stmt => _state.stmt;
  JsonMap _stmtObj(String key) {
    final v = _stmt[key];
    if (v is Map<String, dynamic>) return v;
    final m = asMap(v);
    _stmt[key] = m;
    return m;
  }

  List<SyncAccount> get syncAccounts => ((_state.sync['accounts'] as List?) ?? const []).map(SyncAccount.fromJson).toList();
  bool get hasSyncConnection => syncAccounts.any((a) => a.url.trim().isNotEmpty);

  /// Adds ([index] null) or replaces a Gmail connection.
  void saveSyncAccount({int? index, required String label, required String url, required String token}) {
    final list = ((_state.sync['accounts'] as List?) ?? const []).toList();
    final prev = index != null && index < list.length ? SyncAccount.fromJson(list[index]) : null;
    final acc = SyncAccount(label: label.trim(), url: url.trim(), token: token.trim(), last: prev?.last ?? '');
    if (prev != null) {
      list[index!] = {...asMap(list[index]), ...acc.toJson()};
    } else {
      list.add(acc.toJson());
    }
    _state.sync['accounts'] = list;
    _changed();
  }

  void removeSyncAccount(int index) {
    final list = ((_state.sync['accounts'] as List?) ?? const []).toList();
    if (index < 0 || index >= list.length) return;
    list.removeAt(index);
    _state.sync['accounts'] = list;
    _changed();
  }

  /// When the last full sync finished, or null.
  DateTime? get lastSync {
    final s = _state.sync['last'];
    return s is String && s.isNotEmpty ? DateTime.tryParse(s)?.toLocal() : null;
  }

  /// Banks seen in the inbox whose statements are PDFs (they need a password).
  ///
  /// Also every bank with a saved password, so one can always be edited: an
  /// uploaded PDF's bank, one added by hand, or one whose Gmail statements are
  /// email-only but whose PDFs you upload.
  List<String> get statementBanks {
    final nopdf = _stmtObj('nopdf');
    final pass = _stmtObj('pass');
    bool saved(String b) => '${pass[b] ?? ''}'.trim().isNotEmpty;
    final out = <String>[];
    for (final b in (_stmt['banks'] is List ? _stmt['banks'] as List : const []).map((e) => '$e')) {
      if ((nopdf[b] != true || saved(b)) && !out.contains(b)) out.add(b);
    }
    for (final b in pass.keys) {
      if (saved(b) && !out.contains(b)) out.add(b);
    }
    return out;
  }

  /// Banks whose SAVED password did not open a statement in the last sync —
  /// usually because the bank changed it.
  List<String> get banksWithFailingPassword =>
      (lastSyncReport?.needPassword ?? const <String>{}).where((b) => stmtPassword(b).trim().isNotEmpty).toList();

  /// Forgets a bank's PDF password(s) and drops it from the list, so a bank
  /// added by mistake does not linger as "missing". A new statement from it
  /// lists it again on the next sync.
  void removeStmtPassword(String bank) {
    _stmtObj('pass').remove(bank);
    if (_stmt['banks'] is List) _stmt['banks'] = (_stmt['banks'] as List).where((b) => '$b' != bank).toList();
    lastSyncReport?.needPassword.remove(bank);
    _changed();
  }

  String stmtPassword(String bank) => '${_stmtObj('pass')[bank] ?? ''}';
  List<String> get banksMissingPassword => statementBanks.where((b) => stmtPassword(b).trim().isEmpty).toList();

  /// Saves a bank's PDF password(s) — several separated by commas when the
  /// bank changed it (old, new). Stored on this device only.
  void setStmtPassword(String bank, String value) {
    // tidy "a ,b,, c" into "a, b, c"; a new password is no longer "not working"
    _stmtObj('pass')[bank] = value.split(RegExp(r'[\n,]+')).map((p) => p.trim()).where((p) => p.isNotEmpty).join(', ');
    lastSyncReport?.needPassword.remove(bank);
    if (!(_stmt['banks'] is List && (_stmt['banks'] as List).contains(bank))) {
      _stmt['banks'] = [...(_stmt['banks'] is List ? _stmt['banks'] as List : const []), bank];
    }
    _changed();
  }

  /// `yyyy-mm`: statements dated from this month on are read.
  String get stmtSinceMonth {
    final s = asStr(_stmt['since']) ?? '';
    return s.length >= 7 ? s.substring(0, 7) : today.substring(0, 7);
  }

  void setStmtSinceMonth(String monthKey) {
    if (!RegExp(r'^\d{4}-\d{2}$').hasMatch(monthKey)) return;
    _stmt['since'] = '$monthKey-01';
    _changed();
  }

  /// Synced (not uploaded) statements of a card.
  List<String> gidsForCard(String cardId) =>
      view.statementList.where((x) => x.cardId == cardId && !x.gid.startsWith('upload:')).map((x) => x.gid).toList();

  StatementSyncer _syncer() => StatementSyncer(
    state: _state,
    engine: _statementEngine,
    endpoint: _endpoint ?? HttpStatementEndpoint(),
    clock: _clock,
    onChanged: _changed,
    onProgress: (m) {
      syncProgress = m;
      notifyListeners();
    },
  );

  /// Reads new statements from every Gmail connection — or, with [only],
  /// re-reads exactly those statements.
  Future<SyncReport> syncStatements({Set<String>? only}) async {
    if (syncing) return lastSyncReport ?? (SyncReport()..errors.add('a sync is already running'));
    syncing = true;
    syncProgress = only == null ? 'Reading statements — this can take a minute…' : 'Re-reading…';
    notifyListeners();
    final s = _syncer();
    SyncReport report;
    try {
      report = await s.run(only: only);
    } catch (e) {
      report = SyncReport()..errors.add('$e');
    } finally {
      syncing = false;
      syncProgress = '';
    }
    statementDebug.addAll(s.debug);
    lastSyncReport = report;
    _changed();
    return report;
  }

  Future<SyncReport> rereadStatement(String gid) => syncStatements(only: {gid});

  Future<SyncReport> rereadCard(String cardId) {
    final gids = gidsForCard(cardId);
    if (gids.isEmpty) {
      return Future.value(SyncReport()..noConnection = 'No synced statement is on record for this card yet — run a full sync first.');
    }
    return syncStatements(only: gids.toSet());
  }

  /// PDFs the user put in the app's folder (Files → On My iPhone).
  Future<List<BackupFile>> listStatementPdfs() => _storage!.listUserFiles('.pdf');

  /// Reads a statement PDF from the app's folder in Files.
  Future<String> readStatementPdf(BackupFile f) async {
    final bytes = await _storage!.readBytes(f.path);
    final r = await uploadStatement(b64: base64Encode(bytes), fileName: f.name);
    return r.message;
  }

  /// Reads a statement PDF the user picked. A locked PDF none of the saved
  /// passwords opens answers `needPassword`; call again with [password]. A
  /// password that worked is remembered for the PDF's bank.
  Future<UploadReport> uploadStatement({required String b64, required String fileName, String? password}) async {
    if (syncing) {
      return const UploadReport(message: 'A statement sync is running — try again when it finishes.', cardId: '', gid: '');
    }
    syncing = true;
    syncProgress = 'Reading $fileName…';
    notifyListeners();
    final s = _syncer();
    UploadReport r;
    try {
      r = await s.readUpload(b64: b64, fileName: fileName, extraPasswords: [?password]);
      if (!r.needPassword) {
        lastUploadMessage = '✓ ${r.message}';
        final pw = password?.trim() ?? '';
        if (pw.isNotEmpty && r.bank.isNotEmpty) {
          final have = stmtPassword(r.bank).split(RegExp(r'[\n,]+')).map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
          if (!have.contains(pw)) setStmtPassword(r.bank, [...have, pw].join(', '));
        }
      }
    } catch (e) {
      r = UploadReport(message: 'Could not read $fileName: $e', cardId: '', gid: '');
      lastUploadMessage = '✕ ${r.message}';
    } finally {
      syncing = false;
      syncProgress = '';
    }
    statementDebug.addAll(s.debug);
    _changed();
    return r;
  }

  /// Saves the text of the statements read this session (to send with a
  /// "this bank's statement reads wrong" report). Returns where it went.
  Future<String> exportStatementDebug() {
    final now = _clock();
    String p(int n) => n.toString().padLeft(2, '0');
    final text = statementDebug.values.map((d) => d.render()).join('\n\n');
    return _storage!.writeExport(
      'card-ledger-statement-text-${now.year}-${p(now.month)}-${p(now.day)}-${p(now.hour)}${p(now.minute)}.txt',
      text,
    );
  }
}
