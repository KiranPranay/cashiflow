import 'dart:math' as math;

import 'format.dart';
import 'ledger_state.dart';
import 'models.dart';

/// Within this many days a deadline is "due soon".
const int kDueSoonDays = 7;

/// Where a statement's dues stand.
enum DueBucket {
  overdue('Overdue'),
  soon('Due within $kDueSoonDays days'),
  later('Upcoming'),
  unknown('Due date or amount unavailable'),
  done('Paid or no payment required');

  const DueBucket(this.label);
  final String label;
}

/// The top-of-overview payment picture.
class PaymentPicture {
  const PaymentPicture({
    required this.payable,
    required this.known,
    required this.overdue,
    required this.overdueTotal,
    required this.nextDate,
    required this.nextGroup,
    required this.nextTotal,
    required this.undated,
    required this.unreadable,
    required this.noStatement,
    required this.anyStatements,
  });

  /// Latest statements with something left to pay.
  final List<Due> payable;

  /// What those add up to.
  final double known;
  final List<Due> overdue;
  final double overdueTotal;
  final String? nextDate;
  final List<Due> nextGroup;
  final double nextTotal;
  final int undated;

  /// Statements whose amount could not be read.
  final int unreadable;

  /// Held cards with no statement at all.
  final int noStatement;
  final bool anyStatements;

  bool get incomplete => unreadable > 0 || noStatement > 0;
}

/// Imported rows that do not add up to what the statement says.
class SpendCheck {
  const SpendCheck({
    this.read = 0,
    this.stated = 0,
    this.off = 0,
    this.rows = 0,
    this.none = false,
    this.withFees = false,
    this.spendOk = false,
    this.credit,
  });
  final double read;
  final double stated;
  final double off;
  final int rows;

  /// Nothing at all was read from a statement that says it spent.
  final bool none;
  final bool withFees;

  /// Purchases agree; only [credit] is off.
  final bool spendOk;
  final SpendCheck? credit;
}

/// A statement known to the ledger (from its dues or its rows).
class StatementRef {
  const StatementRef({
    required this.gid,
    required this.cardId,
    this.from,
    this.to,
    this.stmtDate = '',
    this.total,
    this.rows = 0,
  });
  final String gid;
  final String cardId;
  final String? from;
  final String? to;
  final String stmtDate;
  final double? total;
  final int rows;

  String get when => to ?? (stmtDate.isNotEmpty ? stmtDate : '');

  /// "12 Aug – 10 Sep '26 · 6 rows".
  String get label {
    final period = (from != null && to != null)
        ? '${fmtDate(from)} – ${fmtDate(to)}'
        : stmtDate.isNotEmpty
            ? 'statement of ${fmtDate(stmtDate)}'
            : 'period unknown';
    return '$period · ${plural(rows, 'row')}';
  }
}

/// One month of spending, as the Overview's spending strip shows it.
class SpendSummary {
  const SpendSummary({
    required this.month,
    required this.net,
    required this.purchases,
    required this.refunds,
    required this.payments,
    required this.earned,
    required this.grossEarned,
    required this.credited,
    required this.nBuy,
    required this.nRef,
    required this.prevMonth,
    required this.prevHasRows,
    required this.prev,
    required this.leftForOthers,
  });
  final String month;
  final double net;
  final double purchases;
  final double refunds;
  final double payments;
  final double earned;
  final double grossEarned;
  final double credited;
  final int nBuy;
  final int nRef;
  final String prevMonth;
  final bool prevHasRows;
  final double prev;

  /// Spent for other people this month (left out unless included).
  final double leftForOthers;

  /// Change vs the previous month in whole percent, when comparable.
  int? get changePct {
    if (net < 0 || !prevHasRows || prev <= 0) return null;
    return ((net - prev) / prev * 100).round();
  }
}

class TrendPoint {
  const TrendPoint(this.month, this.spend, this.cashback, this.count);
  final String month;
  final double spend;
  final double cashback;
  final int count;
}

class BreakdownRow {
  const BreakdownRow({required this.id, required this.label, required this.value, this.icon = '', this.color});
  final String id;
  final String label;
  final String icon;
  final String? color;
  final double value;
}

class PersonOwed {
  const PersonOwed({
    required this.person,
    required this.amount,
    required this.count,
    required this.oldest,
    required this.total,
    required this.settled,
  });
  final Person person;

  /// Still to come back (a refund subtracts).
  final double amount;
  final int count;
  final String oldest;
  final int total;
  final double settled;
}

class Coverage {
  const Coverage({required this.recorded, required this.missing, required this.never, required this.closed});
  final List<LedgerCard> recorded;
  final List<(LedgerCard, Due)> missing;
  final List<LedgerCard> never;
  final int closed;
  int get held => recorded.length + missing.length + never.length;
}

/// A cashback-cap quarter.
class CapWindow {
  const CapWindow({required this.from, required this.to, required this.label, required this.endsOn, required this.day});

  /// First day (inclusive).
  final String from;

  /// Day after the last (exclusive).
  final String to;
  final String label;

  /// Last day (inclusive).
  final String endsOn;
  final int day;
}

class CapStatus {
  const CapStatus({
    required this.window,
    required this.counted,
    required this.outside,
    required this.rows,
    required this.cap,
    required this.keys,
    required this.left,
    required this.pct,
    required this.reached,
    required this.daysLeft,
  });
  final CapWindow window;
  final double counted;
  final double outside;
  final int rows;
  final double cap;
  final List<String> keys;
  final double left;
  final double pct;
  final bool reached;
  final int daysLeft;
}

/// Filters for the transactions ledger. String values match the web app's.
class TxnFilter {
  const TxnFilter({
    this.month = 'all',
    this.card = 'all',
    this.status = 'all',
    this.cat = 'all',
    this.who = 'all',
    this.q = '',
    this.stmt = '',
  });

  /// 'all' or `yyyy-mm`.
  final String month;

  /// 'all' or a card id.
  final String card;

  /// 'all' or a [TxnKind].
  final String status;

  /// 'all', 'none' (uncategorised) or a category id.
  final String cat;

  /// `all` | `me` | `others` | `open` | `p:<personId>`.
  final String who;
  final String q;

  /// '' or a statement gid.
  final String stmt;

  static const all = TxnFilter();

  bool get isDefault =>
      month == 'all' && card == 'all' && status == 'all' && cat == 'all' && who == 'all' && q.isEmpty && stmt.isEmpty;

  TxnFilter copyWith({String? month, String? card, String? status, String? cat, String? who, String? q, String? stmt}) =>
      TxnFilter(
        month: month ?? this.month,
        card: card ?? this.card,
        status: status ?? this.status,
        cat: cat ?? this.cat,
        who: who ?? this.who,
        q: q ?? this.q,
        stmt: stmt ?? this.stmt,
      );
}

enum TxnSortKey { date, amount, desc }

/// Read-only questions about a ledger as of [today]. Cheap to build; the
/// controller makes a fresh one after every change.
class LedgerView {
  LedgerView(this.s, this.today);

  final LedgerState s;

  /// `yyyy-mm-dd`, local.
  final String today;

  String get currentMonth => monthKey(today);

  late final Map<String, LedgerCard> _cards = {for (final c in s.cards) c.id: c};
  late final Map<String, SpendCategory> _cats = {for (final c in s.categories) c.id: c};
  late final Map<String, Person> _people = {for (final p in s.people) p.id: p};
  late final Map<String, Receipt> _rcpts = {for (final r in s.rcpts) r.id: r};
  late final Map<String, SavingsAccount> _accts = {for (final a in s.accts) a.id: a};

  LedgerCard? cardById(String? id) => id == null ? null : _cards[id];
  SpendCategory? catById(String? id) => id == null ? null : _cats[id];
  Person? personById(String? id) => id == null ? null : _people[id];
  Receipt? rcptById(String? id) => id == null ? null : _rcpts[id];
  SavingsAccount? acctById(String? id) => id == null ? null : _accts[id];
  String personName(String id) => personById(id)?.name ?? 'Someone';

  /// Cards you still hold (not marked closed).
  late final List<LedgerCard> activeCards = s.cards.where((c) => !c.isClosed).toList();
  bool isClosedCard(String? id) => cardById(id)?.isClosed ?? false;

  bool get isFreshInstall => s.cards.isEmpty && s.txns.isEmpty && s.dues.isEmpty;
  bool get hasSampleData => s.cards.any((c) => c.sample) || s.txns.any((t) => t.sample) || s.dues.any((d) => d.sample);
  bool get hasRealData =>
      s.cards.any((c) => !c.sample) ||
      s.txns.any((t) => !t.sample) ||
      s.dues.any((d) => !d.sample) ||
      ((s.sync['accounts'] as List?) ?? const []).any((a) => a is Map && (a['url'] ?? '') != '') ||
      ((s.stmt['pass'] as Map?) ?? const {}).isNotEmpty ||
      ((s.stmt['since'] as String?) ?? '').isNotEmpty;

  /// Auto-tag: the first category whose keyword appears in [desc].
  String categorize(String desc) {
    final d = desc.toLowerCase();
    for (final c in s.categories) {
      if (c.keywords.any((k) => k.isNotEmpty && d.contains(k.toLowerCase()))) return c.id;
    }
    return '';
  }

  // ------------------------------------------------------------------ dues --

  int daysUntil(String iso) => daysBetween(today, iso);

  /// The latest statement per card, whether or not its amount was read.
  late final Map<String, Due> latestStmtByCard = () {
    final m = <String, Due>{};
    for (final d in s.dues) {
      final cur = m[d.cardId];
      if (cur == null || d.stmtDate.compareTo(cur.stmtDate) > 0) m[d.cardId] = d;
    }
    return m;
  }();

  /// The latest statement per card whose amount was read.
  late final Map<String, Due> latestDueByCard = () {
    final m = <String, Due>{};
    for (final d in s.dues) {
      if (d.totalDue == null) continue;
      final cur = m[d.cardId];
      if (cur == null || d.stmtDate.compareTo(cur.stmtDate) > 0) m[d.cardId] = d;
    }
    return m;
  }();

  /// What a statement asks you to pay: 0 when settled, in credit or unread.
  static double owedOf(Due? d) =>
      (d != null && !d.paid && d.totalDue != null && d.totalDue! > 0) ? d.totalDue! : 0;

  DueBucket dueBucket(Due d) {
    if (d.paid || (d.totalDue != null && d.totalDue! <= 0)) return DueBucket.done;
    if (d.totalDue == null || d.dueDate == null) return DueBucket.unknown;
    final n = daysUntil(d.dueDate!);
    return n < 0 ? DueBucket.overdue : n <= kDueSoonDays ? DueBucket.soon : DueBucket.later;
  }

  PaymentPicture paymentPicture() {
    final stmts = latestStmtByCard.values.toList();
    final payable = stmts.where((d) => owedOf(d) > 0).toList();
    final known = payable.fold<double>(0, (a, d) => a + d.totalDue!);
    final dated = payable.where((d) => d.dueDate != null).toList()..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
    final overdue = dated.where((d) => d.dueDate!.compareTo(today) < 0).toList();
    final ahead = dated.where((d) => d.dueDate!.compareTo(today) >= 0).toList();
    final nextDate = ahead.isEmpty ? null : ahead.first.dueDate;
    final nextGroup = nextDate == null ? <Due>[] : ahead.where((d) => d.dueDate == nextDate).toList();
    return PaymentPicture(
      payable: payable,
      known: known,
      overdue: overdue,
      overdueTotal: overdue.fold(0, (a, d) => a + d.totalDue!),
      nextDate: nextDate,
      nextGroup: nextGroup,
      nextTotal: nextGroup.fold(0, (a, d) => a + d.totalDue!),
      undated: payable.length - dated.length,
      unreadable: stmts.where((d) => !d.paid && d.totalDue == null).length,
      noStatement: activeCards.where((c) => !latestStmtByCard.containsKey(c.id)).length,
      anyStatements: s.dues.isNotEmpty,
    );
  }

  /// The dues board: latest statement per card, grouped, soonest first.
  /// Settled statements drop off about a month after their statement date.
  Map<DueBucket, List<Due>> duesBoard() {
    final groups = {for (final b in DueBucket.values) b: <Due>[]};
    for (final d in latestStmtByCard.values) {
      final b = dueBucket(d);
      if (b == DueBucket.done && d.stmtDate.isNotEmpty && daysUntil(d.stmtDate) <= -35) continue;
      groups[b]!.add(d);
    }
    for (final list in groups.values) {
      list.sort((a, b) => (a.dueDate ?? '9999').compareTo(b.dueDate ?? '9999'));
    }
    return groups;
  }

  /// Cashback EARNED on a statement: its own printed figure, else the sum of
  /// per-row earned cashback (credited payout lines excluded).
  double stmtCashback(Due d) {
    if (d.cashback != null) return d.cashback!;
    if (d.gid.isEmpty) return 0;
    return s.txns.where((t) => t.stmtGid == d.gid && t.kind != TxnKind.cashback).fold(0, (a, t) => a + t.cashback);
  }

  /// Do the rows read from a statement add up to what it says? Null when it
  /// never said, or when it agrees.
  SpendCheck? stmtSpendCheck(Due due) {
    if (due.gid.isEmpty) return null;
    final mine = s.txns.where((t) => t.stmtGid == due.gid).toList();
    final spends = due.spends ?? 0;
    if (spends > 0 && mine.isEmpty) {
      return SpendCheck(read: 0, stated: spends, off: -spends, rows: 0, none: true);
    }
    SpendCheck? out;
    if (spends > 0 && (due.spendsSrc == 'spends' || due.spendsSrc == 'summary')) {
      final rows = mine.where((t) => t.countsAsSpend && t.amount > 0).toList();
      final withFees = due.spendsSrc == 'spends' && (due.fees ?? 0) > 0;
      final stated = spends + (withFees ? due.fees! : 0);
      final read = rows.fold<double>(0, (a, t) => a + t.amount);
      final off = read - stated;
      if (off.abs() > 1) out = SpendCheck(read: read, stated: stated, off: off, rows: rows.length, withFees: withFees);
    }
    final sm = due.summary;
    if (sm != null) {
      final stated = sm.payments + sm.credits;
      final rows = mine.where((t) => t.kind == TxnKind.cashback ? t.cashback > 0 : t.amount < 0).toList();
      final read = rows.fold<double>(0, (a, t) => a + (t.kind == TxnKind.cashback ? t.cashback : -t.amount));
      final off = read - stated;
      if (off.abs() > 1) {
        final credit = SpendCheck(read: read, stated: stated, off: off, rows: rows.length);
        out = out == null
            ? SpendCheck(spendOk: true, credit: credit)
            : SpendCheck(read: out.read, stated: out.stated, off: out.off, rows: out.rows, withFees: out.withFees, credit: credit);
      }
    }
    return out;
  }

  /// Every statement the ledger knows, newest first.
  late final List<StatementRef> statementList = () {
    final seen = <String, StatementRef>{};
    for (final d in s.dues) {
      if (d.gid.isEmpty) continue;
      seen[d.gid] = StatementRef(gid: d.gid, cardId: d.cardId, from: d.from, to: d.to, stmtDate: d.stmtDate, total: d.totalDue);
    }
    for (final t in s.txns) {
      final g = t.stmtGid;
      if (g == null || g.isEmpty || seen.containsKey(g)) continue;
      seen[g] = StatementRef(gid: g, cardId: t.cardId);
    }
    final counts = <String, int>{};
    for (final t in s.txns) {
      final g = t.stmtGid;
      if (g != null && g.isNotEmpty) counts[g] = (counts[g] ?? 0) + 1;
    }
    final list = seen.values
        .map((x) => StatementRef(gid: x.gid, cardId: x.cardId, from: x.from, to: x.to, stmtDate: x.stmtDate, total: x.total, rows: counts[x.gid] ?? 0))
        .toList()
      ..sort((a, b) => b.when.compareTo(a.when));
    return list;
  }();

  /// Statement coverage for the current calendar month.
  Coverage coverage() {
    final cur = currentMonth;
    final recorded = <LedgerCard>[], never = <LedgerCard>[];
    final missing = <(LedgerCard, Due)>[];
    for (final c in activeCards) {
      final d = latestStmtByCard[c.id];
      if (d == null) {
        never.add(c);
      } else if (monthKey(d.stmtDate) == cur) {
        recorded.add(c);
      } else {
        missing.add((c, d));
      }
    }
    return Coverage(recorded: recorded, missing: missing, never: never, closed: s.cards.length - activeCards.length);
  }

  // -------------------------------------------------------------- spending --

  /// Whether the spending analysis includes spends made for other people.
  bool get inclOthers => s.ui['inclOthers'] == true;
  List<Txn> mySpends(Iterable<Txn> rows, {bool? includeOthers}) =>
      (includeOthers ?? inclOthers) ? rows.toList() : rows.where((t) => !t.isShared).toList();

  List<Txn> txnsInMonth(String mk) => s.txns.where((t) => monthKey(t.date) == mk).toList();

  static double cashbackEarned(Iterable<Txn> rows) =>
      rows.where((t) => t.kind != TxnKind.cashback).fold(0, (a, t) => a + t.cashback);
  static double cashbackCredited(Iterable<Txn> rows) =>
      rows.where((t) => t.kind == TxnKind.cashback).fold(0, (a, t) => a + t.cashback);

  SpendSummary spendSummary(String month) {
    final monthAll = txnsInMonth(month);
    final monthTx = mySpends(monthAll);
    final left = monthAll.where((t) => t.isShared && t.countsAsSpend).fold<double>(0, (a, t) => a + t.amount);
    final spendTx = monthTx.where((t) => t.countsAsSpend).toList();
    final purchases = spendTx.where((t) => t.amount > 0).fold<double>(0, (a, t) => a + t.amount);
    final refunds = spendTx.where((t) => t.amount < 0).fold<double>(0, (a, t) => a + t.amount);
    final prevKey = shiftMonth(month, -1);
    final prevTx = mySpends(txnsInMonth(prevKey)).where((t) => t.countsAsSpend).toList();
    return SpendSummary(
      month: month,
      net: purchases + refunds,
      purchases: purchases,
      refunds: refunds,
      payments: monthTx.where((t) => t.kind == TxnKind.payment).fold(0, (a, t) => a + t.amount),
      earned: cashbackEarned(monthTx),
      grossEarned: monthTx.where((t) => t.kind != TxnKind.cashback).fold(0, (a, t) => a + math.max(0, t.cashback)),
      credited: cashbackCredited(monthTx),
      nBuy: spendTx.where((t) => t.amount > 0).length,
      nRef: spendTx.where((t) => t.amount < 0).length,
      prevMonth: prevKey,
      prevHasRows: prevTx.isNotEmpty,
      prev: prevTx.fold(0, (a, t) => a + t.amount),
      leftForOthers: left,
    );
  }

  /// Net spend for the 12 months ending at [endMonth]. Not clamped at zero.
  List<TrendPoint> trend(String endMonth) {
    return [
      for (var i = 11; i >= 0; i--)
        () {
          final mk = shiftMonth(endMonth, -i);
          final tx = mySpends(txnsInMonth(mk));
          final spendTx = tx.where((t) => t.countsAsSpend);
          return TrendPoint(mk, spendTx.fold(0, (a, t) => a + t.amount), cashbackEarned(tx), spendTx.length);
        }(),
    ];
  }

  List<BreakdownRow> byCategory(String month) {
    final m = <String, double>{};
    for (final t in mySpends(txnsInMonth(month)).where((t) => t.countsAsSpend)) {
      final k = (t.categoryId != null && catById(t.categoryId) != null) ? t.categoryId! : 'none';
      m[k] = (m[k] ?? 0) + t.amount;
    }
    final rows = m.entries.map((e) {
      final c = e.key == 'none' ? null : catById(e.key);
      return BreakdownRow(id: e.key, label: c?.name ?? 'Uncategorised', icon: c?.icon ?? '•', value: e.value);
    }).toList()
      ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
    return rows;
  }

  List<BreakdownRow> byCard(String month) {
    final m = <String, double>{};
    for (final t in mySpends(txnsInMonth(month)).where((t) => t.countsAsSpend)) {
      m[t.cardId] = (m[t.cardId] ?? 0) + t.amount;
    }
    final rows = <BreakdownRow>[];
    m.forEach((id, v) {
      final c = cardById(id);
      if (c != null) rows.add(BreakdownRow(id: id, label: c.name, color: c.color, value: v));
    });
    rows.sort((a, b) => b.value.abs().compareTo(a.value.abs()));
    return rows;
  }

  // ---------------------------------------------------------------- people --

  List<PersonOwed> owedByPerson() {
    final out = <PersonOwed>[];
    for (final p in s.people) {
      final rows = s.txns.where((t) => t.forId == p.id && t.countsAsSpend).toList();
      final open = rows.where((t) => !t.isSettled).toList();
      final dates = open.map((t) => t.date).toList()..sort();
      out.add(PersonOwed(
        person: p,
        amount: open.fold(0, (a, t) => a + t.amount),
        count: open.length,
        oldest: dates.isEmpty ? '' : dates.first,
        total: rows.length,
        settled: rows.where((t) => t.isSettled).fold(0, (a, t) => a + t.amount),
      ));
    }
    out.sort((a, b) {
      final c = b.amount.compareTo(a.amount);
      return c != 0 ? c : a.person.name.compareTo(b.person.name);
    });
    return out;
  }

  bool get anySharing => s.people.isNotEmpty || s.txns.any((t) => t.isShared);

  /// Unsettled spends for one person, oldest first.
  List<Txn> openSpendsFor(String personId) =>
      s.txns.where((t) => t.forId == personId && t.countsAsSpend && !t.isSettled).toList()
        ..sort((a, b) => a.date.compareTo(b.date));

  // ----------------------------------------------------------------- cards --

  late final double totalCreditLimit = () {
    final seen = <String>{};
    var sum = 0.0;
    for (final c in activeCards) {
      final l = c.limit ?? 0;
      if (l <= 0) continue;
      final key = '${c.bank ?? c.id}|$l';
      if (!seen.add(key)) continue;
      sum += l;
    }
    return sum;
  }();

  bool limitIsShared(LedgerCard card) =>
      (card.bank ?? '').isNotEmpty &&
      (card.limit ?? 0) > 0 &&
      activeCards.any((o) => o.id != card.id && o.bank == card.bank && o.limit == card.limit);

  static double feeWithGst(LedgerCard c) => (c.annualFee * (c.feeGst ? 1.18 : 1)).roundToDouble();

  /// The current fee year: anniversary-based, or the last 12 months.
  ({String from, String to}) feeYearWindow(LedgerCard c) {
    if (c.feeMonth == 0) {
      final d = parseIso(today)!;
      return (from: isoOf(DateTime(d.year - 1, d.month, d.day)), to: today);
    }
    final mm = c.feeMonth.toString().padLeft(2, '0');
    final dd = math.min(28, math.max(1, c.feeDay == 0 ? 1 : c.feeDay)).toString().padLeft(2, '0');
    final y = int.parse(today.substring(0, 4));
    var startY = y;
    if (today.compareTo('$y-$mm-$dd') < 0) startY--;
    return (from: '$startY-$mm-$dd', to: '${startY + 1}-$mm-$dd');
  }

  /// Next renewal date ("15 Mar ’27"), or '' for a rolling fee year.
  String feeRenewalText(LedgerCard c) => c.feeMonth == 0 ? '' : fmtDate(feeYearWindow(c).to);

  /// Spend recorded toward the fee waiver this fee year.
  double feeYearSpend(LedgerCard c) {
    final w = feeYearWindow(c);
    return s.txns
        .where((t) => t.cardId == c.id && t.countsAsSpend && t.date.compareTo(w.from) >= 0 && t.date.compareTo(w.to) < 0)
        .fold(0, (a, t) => a + math.max(0, t.amount));
  }

  static String _dayIn(int y, int m0, int day) {
    final last = DateTime(y, m0 + 2, 0).day;
    return '$y-${(m0 + 1).toString().padLeft(2, '0')}-${math.min(day, last).toString().padLeft(2, '0')}';
  }

  static String _dayAfter(String iso) => shiftDays(iso, 1);

  /// The cashback-cap quarter [iso] (default today) falls in.
  CapWindow capQuarter(LedgerCard card, [String? iso]) {
    final res = (((card.cbCapFrom ?? 3) - 1) % 3 + 3) % 3;
    final day = math.min(31, math.max(0, card.cbCapDay ?? 0));
    final t = iso ?? today;
    final y = int.parse(t.substring(0, 4)), m = int.parse(t.substring(5, 7)) - 1;
    var ey = y, em = m;
    for (var i = 0; i < 4; i++) {
      final endIso = day > 0 ? _dayIn(ey, em, day) : _dayIn(ey, em, 31);
      if (em % 3 == res && t.compareTo(endIso) <= 0) break;
      em++;
      if (em > 11) {
        em -= 12;
        ey++;
      }
    }
    final endsOn = day > 0 ? _dayIn(ey, em, day) : _dayIn(ey, em, 31);
    var sy = ey, sm = em - 3;
    if (sm < 0) {
      sm += 12;
      sy--;
    }
    var cy = ey, cm = em - 2;
    if (cm < 0) {
      cm += 12;
      cy--;
    }
    final from = day > 0 ? _dayAfter(_dayIn(sy, sm, day)) : '$cy-${(cm + 1).toString().padLeft(2, '0')}-01';
    final to = _dayAfter(endsOn);
    String label;
    if (day > 0) {
      label = '${fmtDate(from)} – ${fmtDate(endsOn)}';
    } else {
      final s0 = (em + 10) % 12;
      final sY = em - 2 < 0 ? ey - 1 : ey;
      label = sY == ey ? '${kMonths[s0]}–${kMonths[em]} $ey' : '${kMonths[s0]} $sY–${kMonths[em]} $ey';
    }
    return CapWindow(from: from, to: to, label: label, endsOn: endsOn, day: day);
  }

  /// What has gone against the card's cashback cap this quarter.
  CapStatus capCashback(LedgerCard card, [String? iso]) {
    final w = capQuarter(card, iso);
    final keys = card.cbCapKeys.map((k) => k.toLowerCase()).where((k) => k.isNotEmpty).toList();
    var counted = 0.0, outside = 0.0;
    var rows = 0;
    for (final t in s.txns) {
      if (t.cardId != card.id || t.kind == TxnKind.cashback || t.cashback == 0) continue;
      if (t.date.compareTo(w.from) < 0 || t.date.compareTo(w.to) >= 0) continue;
      final hit = keys.isEmpty || keys.any((k) => t.desc.toLowerCase().contains(k));
      if (hit) {
        counted += t.cashback;
        rows++;
      } else {
        outside += t.cashback;
      }
    }
    final cap = (card.cbCap ?? 0) > 0 ? card.cbCap! : 0.0;
    return CapStatus(
      window: w,
      counted: counted,
      outside: outside,
      rows: rows,
      cap: cap,
      keys: keys,
      left: math.max(0, cap - counted),
      pct: cap > 0 ? math.min(100, counted / cap * 100) : 0,
      reached: cap > 0 && counted >= cap - 0.005,
      daysLeft: math.max(0, daysBetween(iso ?? today, w.to)),
    );
  }

  /// Rows on a card, and the spend they add up to.
  ({int rows, double lifetime}) cardTotals(String cardId) {
    var rows = 0;
    var life = 0.0;
    for (final t in s.txns) {
      if (t.cardId != cardId) continue;
      rows++;
      if (t.countsAsSpend) life += t.amount;
    }
    return (rows: rows, lifetime: life);
  }

  /// Cards sorted for the Cards page: 'due' (unpaid first, soonest due),
  /// 'owed' (most owed first), 'name' or 'bank'.
  List<LedgerCard> sortedCards(String key) {
    Comparable v(LedgerCard c) {
      final d = latestStmtByCard[c.id];
      switch (key) {
        case 'name':
          return c.name.toLowerCase();
        case 'bank':
          return '${c.bank ?? 'zzz'} ${c.name}'.toLowerCase();
        case 'owed':
          return -owedOf(d);
        default:
          return (d != null && !d.paid && d.dueDate != null && owedOf(d) > 0) ? d.dueDate! : '9999-99-99';
      }
    }

    final list = List.of(s.cards);
    list.sort((a, b) {
      final c = v(a).compareTo(v(b));
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return list;
  }

  // ------------------------------------------------------------- the ledger --

  /// Months that have rows, newest first.
  late final List<String> monthsWithTxns = (s.txns.map((t) => monthKey(t.date)).toSet().toList()..sort()).reversed.toList();

  bool _whoMatches(Txn t, String w) {
    switch (w) {
      case 'all':
        return true;
      case 'me':
        return !t.isShared;
      case 'others':
        return t.isShared;
      case 'open':
        return t.isShared && !t.isSettled;
      default:
        return w.startsWith('p:') && t.forId == w.substring(2);
    }
  }

  List<Txn> filterTxns(TxnFilter f, {TxnSortKey sort = TxnSortKey.date, bool ascending = false}) {
    final q = f.q.trim().toLowerCase();
    final rows = s.txns.where((t) {
      if (f.stmt.isNotEmpty && t.stmtGid != f.stmt) return false;
      if (f.month != 'all' && monthKey(t.date) != f.month) return false;
      if (f.card != 'all' && t.cardId != f.card) return false;
      if (f.status != 'all' && t.kindOrSpend != f.status) return false;
      if (f.cat != 'all') {
        final has = t.categoryId != null && catById(t.categoryId) != null;
        if (f.cat == 'none' ? has : t.categoryId != f.cat) return false;
      }
      if (!_whoMatches(t, f.who)) return false;
      if (q.isNotEmpty && !t.desc.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    final dir = ascending ? 1 : -1;
    rows.sort((a, b) {
      int r;
      switch (sort) {
        case TxnSortKey.amount:
          r = a.amount.compareTo(b.amount);
        case TxnSortKey.desc:
          r = a.desc.toLowerCase().compareTo(b.desc.toLowerCase());
        case TxnSortKey.date:
          r = a.date.compareTo(b.date);
          if (r == 0) r = (a.created ?? 0).compareTo(b.created ?? 0);
      }
      final v = r * dir;
      return v != 0 ? v : b.date.compareTo(a.date);
    });
    return rows;
  }

  /// Every transaction as CSV, oldest first (the web app's export columns).
  String exportCsv() {
    String q(String? s) => '"${(s ?? '').replaceAll('"', '""')}"';
    String n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    final rows = ['Date,Card,Description,Amount,Cashback,Type,Spent for,Received on,Received in,Received via'];
    final sorted = List.of(s.txns)..sort((a, b) => a.date.compareTo(b.date));
    for (final t in sorted) {
      final r = t.rcptId.isNotEmpty ? rcptById(t.rcptId) : null;
      rows.add([
        t.date,
        q(cardById(t.cardId)?.name),
        q(t.desc),
        n(t.amount),
        n(t.cashback),
        t.kindOrSpend,
        q(t.forId.isNotEmpty ? personName(t.forId) : 'Me'),
        r?.date ?? '',
        q(r == null ? '' : (acctById(r.acctId)?.label ?? '')),
        q(r?.app ?? ''),
      ].join(','));
    }
    return rows.join('\n');
  }
}

/// Nice axis bounds for the trend chart (the web app's `trendScale`).
({double yMin, double yMax, List<double> ticks}) trendScale(List<double> values) {
  double nice(double v) {
    if (v == 0) return 0;
    final p = math.pow(10, (math.log(v.abs()) / math.ln10).floor()).toDouble();
    return v.sign * (v.abs() / p).ceil() * p;
  }

  var yMax = nice(values.fold<double>(0, math.max));
  final yMin = nice(values.fold<double>(0, math.min));
  if (yMax == 0 && yMin == 0) yMax = 1;
  final ticks = yMin < 0 ? (yMax > 0 ? [yMax, 0.0, yMin] : [0.0, yMin / 2, yMin]) : [yMax, yMax / 2, 0.0];
  return (yMin: yMin, yMax: yMax, ticks: ticks);
}
