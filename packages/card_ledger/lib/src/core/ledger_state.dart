import 'dart:convert';

import 'format.dart';
import 'json_util.dart';
import 'models.dart';

/// Version of the stored shape. A backup from a NEWER schema is refused rather
/// than half-understood (same rule and number as the web app).
const int kSchemaVersion = 3;

/// Card colours, in the order new cards take them.
const List<String> kCardColors = [
  '#2a78d6', '#008300', '#e87ba4', '#eda100', '#1baf7a', '#eb6834',
  '#4a3aa7', '#e34948', '#0e7490', '#7c5c2e', '#5b7f2b', '#a34a8f',
];

/// Ways money comes back from a person.
const List<String> kDefaultApps = [
  'GPay', 'PhonePe', 'Paytm', 'BHIM', 'Amazon Pay', 'CRED', 'Bank transfer',
];

/// Starter categories (same ids, icons and keywords as the web app).
final List<SpendCategory> kDefaultCategories = [
  const SpendCategory(id: 'cat-food', icon: '🍔', name: 'Food & Dining', keywords: ['swiggy', 'zomato', 'restaurant', 'dineout', 'cafe', 'eatery', 'food', 'pizza', 'kfc', 'mcdonald', 'dominos']),
  const SpendCategory(id: 'cat-groc', icon: '🛒', name: 'Groceries', keywords: ['bigbasket', 'blinkit', 'grocery', 'dmart', 'instamart', 'jiomart', 'zepto', 'supermarket', 'dept stores', 'kirana']),
  const SpendCategory(id: 'cat-shop', icon: '🛍️', name: 'Shopping', keywords: ['amazon', 'flipkart', 'myntra', 'ajio', 'shopping', 'mall', 'reliance trends', 'lifestyle', 'meesho', 'nykaa']),
  const SpendCategory(id: 'cat-travel', icon: '✈️', name: 'Travel', keywords: ['irctc', 'makemytrip', 'uber', 'ola', 'rapido', 'flight', 'hotel', 'travel', 'airline', 'goibibo', 'redbus', 'indigo', 'railway']),
  const SpendCategory(id: 'cat-fuel', icon: '⛽', name: 'Fuel', keywords: ['fuel', 'petrol', 'hpcl', 'bpcl', 'ioc', 'indian oil', 'bharat petroleum', 'hp petrol', 'filling station']),
  const SpendCategory(id: 'cat-bills', icon: '💡', name: 'Bills & Utilities', keywords: ['electricity', 'airtel', 'jio', 'vodafone', 'water', 'gas', 'utilities', 'recharge', 'dth', 'broadband', 'bbps', 'paymentsbank']),
  const SpendCategory(id: 'cat-ent', icon: '🎬', name: 'Entertainment', keywords: ['netflix', 'spotify', 'hotstar', 'prime', 'bookmyshow', 'movie', 'entertainment', 'youtube', 'jiocinema']),
  const SpendCategory(id: 'cat-fin', icon: '💰', name: 'Finance', keywords: ['groww', 'zerodha', 'mutual fund', 'insurance', 'emi', 'sip', 'invest']),
  const SpendCategory(id: 'cat-health', icon: '🩺', name: 'Health', keywords: ['pharmacy', 'apollo', 'hospital', 'medical', 'pharmeasy', '1mg', 'netmeds', 'clinic', 'diagnostic']),
];

/// The whole ledger — the same object the web app keeps under
/// `localStorage["card-ledger.v1"]` and writes into its JSON backups.
///
/// Parts this app does not use yet (Gmail sync endpoints, statement-PDF
/// passwords, the Excel export bookkeeping, …) are kept verbatim in
/// [sync], [stmt], [gmailMap] and [extras], so nothing is lost on a round trip
/// between the phone and the web app.
class LedgerState {
  LedgerState({
    required this.cards,
    required this.txns,
    required this.dues,
    required this.categories,
    required this.people,
    required this.rcpts,
    required this.accts,
    required this.apps,
    required this.ui,
    required this.meta,
    required this.sync,
    required this.stmt,
    required this.gmailMap,
    required this.extras,
  });

  List<LedgerCard> cards;
  List<Txn> txns;
  List<Due> dues;
  List<SpendCategory> categories;
  List<Person> people;
  List<Receipt> rcpts;
  List<SavingsAccount> accts;
  List<String> apps;

  /// View preferences (theme, autoBackup, inclOthers, cardSort, calc, …).
  JsonMap ui;

  /// Backup bookkeeping: schema, lastBackup (ISO time), lastAutoBackup.
  JsonMap meta;
  JsonMap sync;
  JsonMap stmt;
  JsonMap gmailMap;
  JsonMap extras;

  /// An empty ledger with the starter categories.
  factory LedgerState.empty() => LedgerState(
        cards: [],
        txns: [],
        dues: [],
        categories: List.of(kDefaultCategories),
        people: [],
        rcpts: [],
        accts: [],
        apps: List.of(kDefaultApps),
        ui: {},
        meta: {'schema': kSchemaVersion, 'lastBackup': ''},
        sync: {'accounts': [], 'last': ''},
        stmt: _emptyStmt(),
        gmailMap: {},
        extras: {},
      );

  static JsonMap _emptyStmt() => {
        'pass': <String, dynamic>{},
        'done': <String, dynamic>{},
        'banks': <dynamic>[],
        'nopdf': <String, dynamic>{},
        'since': '',
        'xls': <String, dynamic>{},
        'setAside': <String, dynamic>{},
      };

  static const _known = {
    'cards', 'txns', 'dues', 'categories', 'people', 'rcpts', 'accts', 'apps',
    'ui', 'meta', 'sync', 'stmt', 'gmailMap',
  };

  JsonMap toJson() => {
        ...extras,
        'cards': cards.map((c) => c.toJson()).toList(),
        'txns': txns.map((t) => t.toJson()).toList(),
        'sync': sync,
        'gmailMap': gmailMap,
        'stmt': stmt,
        'dues': dues.map((d) => d.toJson()).toList(),
        'categories': categories.map((c) => c.toJson()).toList(),
        'ui': ui,
        'people': people.map((p) => p.toJson()).toList(),
        'rcpts': rcpts.map((r) => r.toJson()).toList(),
        'accts': accts.map((a) => a.toJson()).toList(),
        'apps': apps,
        'meta': meta,
      };

  /// Pretty JSON, as the web app writes its backups.
  String encode({bool pretty = true}) =>
      pretty ? const JsonEncoder.withIndent('  ').convert(toJson()) : jsonEncode(toJson());

  bool get isEmpty => cards.isEmpty && txns.isEmpty && dues.isEmpty;

  /// Reads a stored or restored object, filling in optional parts and repairing
  /// the few fields every screen relies on (ids, dates, amounts) in place.
  /// Records are never dropped for a bad field — only entries that are not
  /// objects at all. Mirrors the web app's `normalize` + `repairRecords`.
  static NormalizeResult normalize(JsonMap s, {required String today}) {
    var fixed = 0, dropped = 0;

    List<JsonMap> objects(Object? v) {
      if (v is! List) {
        if (v != null) fixed++;
        return [];
      }
      final out = v.whereType<Map>().map(asMap).toList();
      dropped += v.length - out.length;
      return out;
    }

    // --- cards
    final cards = <LedgerCard>[];
    final rawCards = objects(s['cards']);
    for (var i = 0; i < rawCards.length; i++) {
      var c = LedgerCard.fromJson(rawCards[i]);
      if (c.id.isEmpty) {
        c = c.copyWith(id: newId());
        fixed++;
      }
      if (c.name.isEmpty) {
        c = c.copyWith(name: 'Card ${i + 1}');
        fixed++;
      }
      if (!isHexColor(c.color)) {
        c = c.copyWith(color: kCardColors[i % kCardColors.length]);
        fixed++;
      }
      if (c.closed != null && c.closed!.isEmpty) c = c.copyWith(closed: today);
      cards.add(c);
    }

    // --- people / receipts (before txns: a spend may only point at people
    // and receipts that exist)
    final people = objects(s['people'])
        .where((p) => p['name'] is String && (p['name'] as String).isNotEmpty)
        .map(Person.fromJson)
        .map((p) => p.id.isEmpty ? Person(id: newId(), name: p.name, created: p.created, extras: p.extras) : p)
        .toList();
    final rcpts = objects(s['rcpts'])
        .map(Receipt.fromJson)
        .map((r) => r.id.isEmpty
            ? Receipt(id: newId(), personId: r.personId, date: r.date, amount: r.amount, settles: r.settles, acctId: r.acctId, app: r.app, note: r.note, txnIds: r.txnIds, created: r.created, extras: r.extras)
            : r)
        .toList();
    final pids = people.map((p) => p.id).toSet();
    final rids = rcpts.map((r) => r.id).toSet();

    // --- transactions
    final txns = <Txn>[];
    for (final raw in objects(s['txns'])) {
      var t = Txn.fromJson(raw);
      var id = t.id, date = t.date, amount = t.amount;
      if (id.isEmpty) {
        id = newId();
        fixed++;
      }
      if (!isIsoish(date)) {
        final created = raw['created'];
        date = isIsoish(created) ? (created as String).substring(0, 10) : today;
        fixed++;
      } else if (date.length > 10) {
        date = date.substring(0, 10);
      }
      if (!amount.isFinite) {
        amount = 0;
        fixed++;
      }
      t = Txn(
        id: id,
        cardId: t.cardId,
        date: date,
        amount: amount,
        desc: t.desc,
        cashback: t.cashback,
        kind: t.kind,
        categoryId: t.categoryId,
        stmtGid: t.stmtGid,
        gmailId: t.gmailId,
        created: t.created,
        forId: pids.contains(t.forId) ? t.forId : '',
        rcptId: rids.contains(t.rcptId) ? t.rcptId : '',
        sample: t.sample,
        extras: t.extras,
      );
      txns.add(t);
    }

    // --- dues
    final dues = <Due>[];
    for (final raw in objects(s['dues'])) {
      var d = Due.fromJson(raw);
      if (raw['totalDue'] != null && asNum(raw['totalDue']) == null) fixed++;
      var id = d.id, gid = d.gid, stmtDate = d.stmtDate;
      if (id.isEmpty) {
        id = newId();
        fixed++;
      }
      if (raw['gid'] is! String) gid = id;
      if (stmtDate.isNotEmpty && !isIsoish(stmtDate)) {
        stmtDate = '';
        fixed++;
      }
      if (id != d.id || gid != d.gid || stmtDate != d.stmtDate) {
        d = Due(
          id: id, gid: gid, cardId: d.cardId, bank: d.bank, totalDue: d.totalDue,
          minDue: d.minDue, dueDate: d.dueDate, from: d.from, to: d.to,
          stmtDate: stmtDate, paid: d.paid, summary: d.summary, cashback: d.cashback,
          points: d.points, pointsTotal: d.pointsTotal, spends: d.spends,
          spendsSrc: d.spendsSrc, fees: d.fees, sample: d.sample, extras: d.extras,
        );
      }
      dues.add(d);
    }

    // --- categories
    List<SpendCategory> categories;
    if (s['categories'] is! List) {
      categories = List.of(kDefaultCategories);
    } else {
      final raw = objects(s['categories']);
      categories = [];
      for (var i = 0; i < raw.length; i++) {
        var c = SpendCategory.fromJson(raw[i]);
        if (c.id.isEmpty) {
          c = SpendCategory(id: 'cat-$i-${newId().substring(0, 4)}', name: c.name, icon: c.icon, keywords: c.keywords, extras: c.extras);
          fixed++;
        }
        if (raw[i]['name'] is! String) {
          c = c.copyWith(name: 'Category ${i + 1}');
          fixed++;
        }
        categories.add(c);
      }
    }

    final accts = objects(s['accts'])
        .where((a) => (a['bank'] ?? '') != '' || (a['last4'] ?? '') != '')
        .map(SavingsAccount.fromJson)
        .map((a) => a.id.isEmpty ? SavingsAccount(id: newId(), bank: a.bank, last4: a.last4, nick: a.nick, extras: a.extras) : a)
        .toList();
    final apps = (s['apps'] is List && (s['apps'] as List).isNotEmpty)
        ? (s['apps'] as List).map((e) => '$e').toList()
        : List.of(kDefaultApps);

    // --- sync (old single-endpoint shape → accounts list)
    final oldSync = asMap(s['sync']);
    JsonMap sync;
    if (oldSync['accounts'] is! List) {
      final url = oldSync['url'];
      sync = {
        'accounts': url is String && url.isNotEmpty
            ? [
                {'label': '', 'url': url, 'token': oldSync['token'] ?? '', 'last': oldSync['last'] ?? ''}
              ]
            : <dynamic>[],
        'last': oldSync['last'] ?? '',
      };
    } else {
      sync = Map.of(oldSync);
      sync['last'] = sync['last'] ?? '';
    }

    // --- statement bookkeeping (kept for the web app's statement sync)
    final stmt = Map<String, dynamic>.of(asMap(s['stmt']));
    stmt['pass'] = isObj(stmt['pass']) ? stmt['pass'] : <String, dynamic>{};
    stmt['done'] = isObj(stmt['done']) ? stmt['done'] : <String, dynamic>{};
    stmt['banks'] = stmt['banks'] is List ? stmt['banks'] : <dynamic>[];
    stmt['nopdf'] = isObj(stmt['nopdf']) ? stmt['nopdf'] : <String, dynamic>{};
    stmt['since'] = stmt['since'] is String ? stmt['since'] : '';
    stmt['xls'] = isObj(stmt['xls']) ? stmt['xls'] : <String, dynamic>{};
    final setAside = isObj(stmt['setAside']) ? Map<String, dynamic>.of(asMap(stmt['setAside'])) : <String, dynamic>{};
    final cardIds = cards.map((c) => c.id).toSet();
    setAside.removeWhere((gid, cid) => !cardIds.contains(cid));
    stmt['setAside'] = setAside;

    final ui = Map<String, dynamic>.of(asMap(s['ui']));
    final ab = ui['autoBackup'];
    if (ab != null && ab != 'off' && ab != 'daily' && ab != 'sync') ui.remove('autoBackup');

    final meta = Map<String, dynamic>.of(asMap(s['meta']));
    meta['schema'] = kSchemaVersion;
    if (meta['lastBackup'] is! String) meta['lastBackup'] = '';
    final lab = meta['lastAutoBackup'];
    if (lab != null && !(lab is Map && lab['at'] is String && lab['name'] is String)) {
      meta.remove('lastAutoBackup');
    }

    final state = LedgerState(
      cards: cards,
      txns: txns,
      dues: dues,
      categories: categories,
      people: people,
      rcpts: rcpts,
      accts: accts,
      apps: apps,
      ui: ui,
      meta: meta,
      sync: sync,
      stmt: stmt,
      gmailMap: Map<String, dynamic>.of(asMap(s['gmailMap'])),
      extras: extrasOf(s, _known),
    );

    final parts = <String>[];
    if (fixed > 0) parts.add('${plural(fixed, 'malformed field')} repaired');
    if (dropped > 0) parts.add('${plural(dropped, 'unreadable record')} dropped');
    return NormalizeResult(state, parts.join(' · '));
  }
}

class NormalizeResult {
  const NormalizeResult(this.state, this.repairNote);
  final LedgerState state;

  /// Human-readable summary of what had to be repaired ('' when nothing).
  final String repairNote;
}

/// Checks a backup before it replaces the ledger. Returns null when it can be
/// loaded, otherwise the reason it cannot (the web app's `validateBackup`).
String? validateBackup(Object? b) {
  if (b is! Map) return 'the file is not a Card Ledger backup object';
  if (b['cards'] is! List || b['txns'] is! List) return 'it has no "cards" and "txns" lists';
  final meta = b['meta'];
  final ver = meta is Map ? asNum(meta['schema']) : null;
  if (ver != null && ver > kSchemaVersion) {
    return 'it was written by a newer version of Card Ledger (format ${ver.round()}; this copy reads $kSchemaVersion)';
  }
  String list(String name) => (b[name] == null || b[name] is List) ? '' : '"$name" should be a list';
  String obj(String name) => (b[name] == null || b[name] is Map) ? '' : '"$name" should be an object';
  for (final why in [
    list('people'), list('rcpts'), list('accts'), list('apps'), list('dues'), list('categories'),
    obj('sync'), obj('stmt'), obj('gmailMap'), obj('ui'), obj('meta'),
  ]) {
    if (why.isNotEmpty) return why;
  }
  final sync = b['sync'];
  if (sync is Map && sync['accounts'] != null && sync['accounts'] is! List) {
    return '"sync.accounts" should be a list';
  }
  return null;
}

/// "card-ledger-backup-2026-12-13-1240.json" — the newest is obvious in a list.
String backupFileName(DateTime d) {
  String p(int n) => n.toString().padLeft(2, '0');
  return 'card-ledger-backup-${d.year}-${p(d.month)}-${p(d.day)}-${p(d.hour)}${p(d.minute)}.json';
}
