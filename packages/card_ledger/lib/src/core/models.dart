import 'json_util.dart';

/// Transaction kinds, as the web app stores them in `txn.kind`.
/// A row with no kind is a hand-entered or legacy row and counts as a spend.
abstract final class TxnKind {
  static const spend = 'spend';
  static const refund = 'refund';
  static const payment = 'payment';
  static const cashback = 'cashback';

  static const labels = {
    spend: 'Purchase',
    refund: 'Refund',
    payment: 'Bill payment',
    cashback: 'Cashback credit',
  };
}

/// Card networks the ledger recognises.
abstract final class CardNetwork {
  static const keys = ['visa', 'mastercard', 'rupay', 'amex', 'diners'];
  static bool isKey(Object? k) => k is String && keys.contains(k);
  static String label(String k) =>
      const {
        'visa': 'Visa',
        'mastercard': 'Mastercard',
        'rupay': 'RuPay',
        'amex': 'American Express',
        'diners': 'Diners Club',
      }[k] ??
      '';
  static String mark(String k) =>
      const {
        'visa': 'VISA',
        'mastercard': 'Mastercard',
        'rupay': 'RuPay',
        'amex': 'AMEX',
        'diners': 'Diners Club',
      }[k] ??
      '';
}

/// A credit card. Field names match the web app's `state.cards[]`.
class LedgerCard {
  const LedgerCard({
    required this.id,
    required this.name,
    required this.color,
    this.bank,
    this.limit,
    this.limitSrc,
    this.rewardPoints,
    this.annualFee = 0,
    this.feeGst = true,
    this.waiverSpend = 0,
    this.feeMonth = 0,
    this.feeDay = 0,
    this.cbCap,
    this.cbCapFrom,
    this.cbCapDay,
    this.cbCapKeys = const [],
    this.network,
    this.networkAuto,
    this.closed,
    this.sample = false,
    this.extras = const {},
  });

  final String id;
  final String name;

  /// `#rrggbb`.
  final String color;
  final String? bank;

  /// Sanctioned credit limit, when known.
  final double? limit;

  /// `'manual'` when typed in by hand (statements then leave it alone).
  final String? limitSrc;
  final double? rewardPoints;
  final double annualFee;

  /// Whether 18% GST is added to [annualFee].
  final bool feeGst;

  /// Spend that waives the annual fee; 0 = no waiver.
  final double waiverSpend;

  /// Fee anniversary month 1–12; 0 = rolling 12 months.
  final int feeMonth;
  final int feeDay;

  /// Quarterly cashback cap, when the card has one.
  final double? cbCap;

  /// Months a cap quarter ENDS in: 3 = Mar/Jun/Sep/Dec, 1 = Jan/Apr/…, 2 = Feb/May/….
  final int? cbCapFrom;

  /// Statement day the cap quarter follows; null = whole calendar months.
  final int? cbCapDay;

  /// Merchants the cap applies to (lower case); empty = all cashback.
  final List<String> cbCapKeys;

  /// Network chosen by the user.
  final String? network;

  /// Network read from a statement's card number.
  final String? networkAuto;

  /// ISO date the card was marked closed.
  final String? closed;
  final bool sample;
  final JsonMap extras;

  bool get isClosed => closed != null && closed!.isNotEmpty;

  static const _known = {
    'id', 'name', 'color', 'bank', 'limit', 'limitSrc', 'rewardPoints',
    'annualFee', 'feeGst', 'waiverSpend', 'feeMonth', 'feeDay', 'cbCap',
    'cbCapFrom', 'cbCapDay', 'cbCapKeys', 'network', 'networkAuto', 'closed',
    'sample',
  };

  factory LedgerCard.fromJson(JsonMap j) {
    List<String> keys = const [];
    final rawKeys = j['cbCapKeys'];
    if (rawKeys is List) {
      keys = rawKeys
          .map((k) => '$k'.trim().toLowerCase())
          .where((k) => k.isNotEmpty)
          .take(20)
          .toList();
    } else if (rawKeys is String) {
      keys = rawKeys
          .split(',')
          .map((k) => k.trim().toLowerCase())
          .where((k) => k.isNotEmpty)
          .take(20)
          .toList();
    }
    final cap = asNum(j['cbCap']);
    final from = asInt(j['cbCapFrom']);
    final day = asInt(j['cbCapDay']);
    final closedRaw = j['closed'];
    String? closed;
    if (closedRaw == true) {
      closed = ''; // a bare `true` — the date is filled in by normalisation
    } else if (closedRaw is String &&
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(closedRaw)) {
      closed = closedRaw;
    }
    return LedgerCard(
      id: asStr(j['id']) ?? '',
      name: asStr(j['name']) ?? '',
      color: asStr(j['color']) ?? '',
      bank: asStr(j['bank']),
      limit: asNum(j['limit']),
      limitSrc: asStr(j['limitSrc']),
      rewardPoints: asNum(j['rewardPoints']),
      annualFee: asNumOr(j['annualFee'], 0),
      feeGst: j['feeGst'] != false,
      waiverSpend: asNumOr(j['waiverSpend'], 0),
      feeMonth: asInt(j['feeMonth']) ?? 0,
      feeDay: asInt(j['feeDay']) ?? 0,
      cbCap: (cap != null && cap > 0) ? cap : null,
      cbCapFrom: from == null ? null : ((from >= 1 && from <= 3) ? from : 3),
      cbCapDay: (day != null && day >= 1 && day <= 31) ? day : null,
      cbCapKeys: keys,
      network: CardNetwork.isKey(j['network']) ? j['network'] as String : null,
      networkAuto:
          CardNetwork.isKey(j['networkAuto']) ? j['networkAuto'] as String : null,
      closed: closed,
      sample: asBool(j['sample']),
      extras: extrasOf(j, _known),
    );
  }

  JsonMap toJson() => {
        ...extras,
        'id': id,
        'name': name,
        'color': color,
        if (bank != null) 'bank': bank,
        if (limit != null) 'limit': wnum(limit!),
        if (limitSrc != null) 'limitSrc': limitSrc,
        if (rewardPoints != null) 'rewardPoints': wnum(rewardPoints!),
        'annualFee': wnum(annualFee),
        'feeGst': feeGst,
        'waiverSpend': wnum(waiverSpend),
        'feeMonth': feeMonth,
        'feeDay': feeDay,
        if (cbCap != null) 'cbCap': wnum(cbCap!),
        if (cbCapFrom != null) 'cbCapFrom': cbCapFrom,
        if (cbCapDay != null) 'cbCapDay': cbCapDay,
        if (cbCapKeys.isNotEmpty) 'cbCapKeys': cbCapKeys,
        if (network != null) 'network': network,
        if (networkAuto != null) 'networkAuto': networkAuto,
        if (isClosed) 'closed': closed,
        if (sample) 'sample': true,
      };

  LedgerCard copyWith({
    String? id,
    String? name,
    String? color,
    Object? bank = _keep,
    Object? limit = _keep,
    Object? limitSrc = _keep,
    Object? rewardPoints = _keep,
    double? annualFee,
    bool? feeGst,
    double? waiverSpend,
    int? feeMonth,
    int? feeDay,
    Object? cbCap = _keep,
    Object? cbCapFrom = _keep,
    Object? cbCapDay = _keep,
    List<String>? cbCapKeys,
    Object? network = _keep,
    Object? networkAuto = _keep,
    Object? closed = _keep,
    bool? sample,
  }) =>
      LedgerCard(
        id: id ?? this.id,
        name: name ?? this.name,
        color: color ?? this.color,
        bank: bank == _keep ? this.bank : bank as String?,
        limit: limit == _keep ? this.limit : limit as double?,
        limitSrc: limitSrc == _keep ? this.limitSrc : limitSrc as String?,
        rewardPoints:
            rewardPoints == _keep ? this.rewardPoints : rewardPoints as double?,
        annualFee: annualFee ?? this.annualFee,
        feeGst: feeGst ?? this.feeGst,
        waiverSpend: waiverSpend ?? this.waiverSpend,
        feeMonth: feeMonth ?? this.feeMonth,
        feeDay: feeDay ?? this.feeDay,
        cbCap: cbCap == _keep ? this.cbCap : cbCap as double?,
        cbCapFrom: cbCapFrom == _keep ? this.cbCapFrom : cbCapFrom as int?,
        cbCapDay: cbCapDay == _keep ? this.cbCapDay : cbCapDay as int?,
        cbCapKeys: cbCapKeys ?? this.cbCapKeys,
        network: network == _keep ? this.network : network as String?,
        networkAuto:
            networkAuto == _keep ? this.networkAuto : networkAuto as String?,
        closed: closed == _keep ? this.closed : closed as String?,
        sample: sample ?? this.sample,
        extras: extras,
      );
}

/// Sentinel for "leave this nullable field as it is" in copyWith.
const Object _keep = _Keep();

class _Keep {
  const _Keep();
}

/// One ledger row. Field names match the web app's `state.txns[]`.
///
/// Amounts are in rupees: a purchase is positive, a refund or bill payment
/// negative. A cashback credit is stored with amount 0 and its value in
/// [cashback].
class Txn {
  const Txn({
    required this.id,
    required this.cardId,
    required this.date,
    required this.amount,
    this.desc = '',
    this.cashback = 0,
    this.kind,
    this.categoryId,
    this.stmtGid,
    this.gmailId,
    this.created,
    this.forId = '',
    this.rcptId = '',
    this.sample = false,
    this.extras = const {},
  });

  final String id;
  final String cardId;

  /// ISO `yyyy-mm-dd`.
  final String date;
  final double amount;
  final String desc;
  final double cashback;

  /// One of [TxnKind]; null on hand-entered legacy rows (treated as spend).
  final String? kind;
  final String? categoryId;

  /// The statement this row was read from.
  final String? stmtGid;
  final String? gmailId;

  /// Creation time in ms since epoch.
  final int? created;

  /// Person this spend was made for ('' = yourself).
  final String forId;

  /// Receipt that settled it ('' = not settled).
  final String rcptId;
  final bool sample;
  final JsonMap extras;

  String get kindOrSpend => kind ?? TxnKind.spend;

  /// Bill payments and cashback credits are not spending.
  bool get countsAsSpend => kind != TxnKind.payment && kind != TxnKind.cashback;
  bool get isShared => forId.isNotEmpty;
  bool get isSettled => rcptId.isNotEmpty;

  static const _known = {
    'id', 'cardId', 'date', 'amount', 'desc', 'cashback', 'kind', 'categoryId',
    'stmtGid', 'gmailId', 'created', 'forId', 'rcptId', 'sample',
  };

  factory Txn.fromJson(JsonMap j) => Txn(
        id: asStr(j['id']) ?? '',
        cardId: asStr(j['cardId']) ?? '',
        date: asStr(j['date']) ?? '',
        amount: asNumOr(j['amount'], double.nan),
        desc: asStr(j['desc']) ?? '',
        cashback: asNumOr(j['cashback'], 0),
        kind: asStr(j['kind']),
        categoryId: asStr(j['categoryId']),
        stmtGid: asStr(j['stmtGid']),
        gmailId: asStr(j['gmailId']),
        created: asInt(j['created']),
        forId: asStr(j['forId']) ?? '',
        rcptId: asStr(j['rcptId']) ?? '',
        sample: asBool(j['sample']),
        extras: extrasOf(j, _known),
      );

  JsonMap toJson() => {
        ...extras,
        'id': id,
        'cardId': cardId,
        'date': date,
        'amount': wnum(amount),
        'desc': desc,
        'cashback': wnum(cashback),
        if (kind != null) 'kind': kind,
        if (categoryId != null) 'categoryId': categoryId,
        if (stmtGid != null) 'stmtGid': stmtGid,
        if (gmailId != null) 'gmailId': gmailId,
        if (created != null) 'created': created,
        if (forId.isNotEmpty) 'forId': forId,
        if (rcptId.isNotEmpty) 'rcptId': rcptId,
        if (sample) 'sample': true,
      };

  Txn copyWith({
    String? cardId,
    String? date,
    double? amount,
    String? desc,
    double? cashback,
    Object? kind = _keep,
    Object? categoryId = _keep,
    Object? stmtGid = _keep,
    String? forId,
    String? rcptId,
  }) =>
      Txn(
        id: id,
        cardId: cardId ?? this.cardId,
        date: date ?? this.date,
        amount: amount ?? this.amount,
        desc: desc ?? this.desc,
        cashback: cashback ?? this.cashback,
        kind: kind == _keep ? this.kind : kind as String?,
        categoryId:
            categoryId == _keep ? this.categoryId : categoryId as String?,
        stmtGid: stmtGid == _keep ? this.stmtGid : stmtGid as String?,
        gmailId: gmailId,
        created: created,
        forId: forId ?? this.forId,
        rcptId: rcptId ?? this.rcptId,
        sample: sample,
        extras: extras,
      );
}

/// How a statement's total due was reached, when it could be read and it
/// added up.
class DueSummary {
  const DueSummary({
    required this.prevBalance,
    required this.payments,
    required this.credits,
    required this.purchases,
    this.extras = const {},
  });

  final double prevBalance;
  final double payments;
  final double credits;
  final double purchases;
  final JsonMap extras;

  static DueSummary? fromJson(Object? v) {
    if (v is! Map) return null;
    final j = asMap(v);
    final payments = asNum(j['payments']);
    if (payments == null) return null;
    return DueSummary(
      prevBalance: asNumOr(j['prevBalance'], 0),
      payments: payments,
      credits: asNumOr(j['credits'], 0),
      purchases: asNumOr(j['purchases'], 0),
      extras: extrasOf(j, const {'prevBalance', 'payments', 'credits', 'purchases'}),
    );
  }

  JsonMap toJson() => {
        ...extras,
        'prevBalance': wnum(prevBalance),
        'payments': wnum(payments),
        if (credits != 0) 'credits': wnum(credits),
        'purchases': wnum(purchases),
      };
}

/// One statement's dues. Field names match the web app's `state.dues[]`.
class Due {
  const Due({
    required this.id,
    required this.gid,
    required this.cardId,
    this.bank,
    this.totalDue,
    this.minDue,
    this.dueDate,
    this.from,
    this.to,
    this.stmtDate = '',
    this.paid = false,
    this.summary,
    this.cashback,
    this.points,
    this.pointsTotal,
    this.spends,
    this.spendsSrc,
    this.fees,
    this.sample = false,
    this.extras = const {},
  });

  final String id;

  /// The statement's id (Gmail message id, `upload:…` or `sample:…`).
  final String gid;
  final String cardId;
  final String? bank;

  /// Null when the amount could not be read. Negative = in credit.
  final double? totalDue;
  final double? minDue;
  final String? dueDate;
  final String? from;
  final String? to;
  final String stmtDate;

  /// Marked paid in this ledger (it does not pay the bank).
  final bool paid;
  final DueSummary? summary;

  /// The statement's own "cashback earned" figure, when it printed one.
  final double? cashback;
  final double? points;
  final double? pointsTotal;

  /// What the statement says was spent this cycle.
  final double? spends;

  /// Where [spends] came from: 'spends' | 'summary' | other (a guess).
  final String? spendsSrc;
  final double? fees;
  final bool sample;
  final JsonMap extras;

  bool get hasAmount => totalDue != null;

  static const _known = {
    'id', 'gid', 'cardId', 'bank', 'totalDue', 'minDue', 'dueDate', 'from',
    'to', 'stmtDate', 'paid', 'summary', 'cashback', 'points', 'pointsTotal',
    'spends', 'spendsSrc', 'fees', 'sample',
  };

  factory Due.fromJson(JsonMap j) {
    String? date(Object? v) => (v is String && v.isNotEmpty) ? v : null;
    return Due(
      id: asStr(j['id']) ?? '',
      gid: asStr(j['gid']) ?? '',
      cardId: asStr(j['cardId']) ?? '',
      bank: asStr(j['bank']),
      totalDue: asNum(j['totalDue']),
      minDue: asNum(j['minDue']),
      dueDate: date(j['dueDate']),
      from: date(j['from']),
      to: date(j['to']),
      stmtDate: asStr(j['stmtDate']) ?? '',
      paid: asBool(j['paid']),
      summary: DueSummary.fromJson(j['summary']),
      cashback: asNum(j['cashback']),
      points: asNum(j['points']),
      pointsTotal: asNum(j['pointsTotal']),
      spends: asNum(j['spends']),
      spendsSrc: asStr(j['spendsSrc']),
      fees: asNum(j['fees']),
      sample: asBool(j['sample']),
      extras: extrasOf(j, _known),
    );
  }

  JsonMap toJson() => {
        ...extras,
        'id': id,
        'gid': gid,
        'cardId': cardId,
        if (bank != null) 'bank': bank,
        'totalDue': totalDue == null ? null : wnum(totalDue!),
        if (minDue != null) 'minDue': wnum(minDue!),
        if (dueDate != null) 'dueDate': dueDate,
        if (from != null) 'from': from,
        if (to != null) 'to': to,
        'stmtDate': stmtDate,
        'paid': paid,
        if (summary != null) 'summary': summary!.toJson(),
        if (cashback != null) 'cashback': wnum(cashback!),
        if (points != null) 'points': wnum(points!),
        if (pointsTotal != null) 'pointsTotal': wnum(pointsTotal!),
        if (spends != null) 'spends': wnum(spends!),
        if (spendsSrc != null) 'spendsSrc': spendsSrc,
        if (fees != null) 'fees': wnum(fees!),
        if (sample) 'sample': true,
      };

  Due copyWith({bool? paid, String? cardId}) => Due(
        id: id,
        gid: gid,
        cardId: cardId ?? this.cardId,
        bank: bank,
        totalDue: totalDue,
        minDue: minDue,
        dueDate: dueDate,
        from: from,
        to: to,
        stmtDate: stmtDate,
        paid: paid ?? this.paid,
        summary: summary,
        cashback: cashback,
        points: points,
        pointsTotal: pointsTotal,
        spends: spends,
        spendsSrc: spendsSrc,
        fees: fees,
        sample: sample,
        extras: extras,
      );
}

/// A spend category. Keywords auto-tag rows by their description.
class SpendCategory {
  const SpendCategory({
    required this.id,
    required this.name,
    this.icon = '🏷️',
    this.keywords = const [],
    this.extras = const {},
  });

  final String id;
  final String name;
  final String icon;
  final List<String> keywords;
  final JsonMap extras;

  factory SpendCategory.fromJson(JsonMap j) => SpendCategory(
        id: asStr(j['id']) ?? '',
        name: asStr(j['name']) ?? '',
        icon: asStr(j['icon']) ?? '🏷️',
        keywords: j['keywords'] is List
            ? (j['keywords'] as List).map((k) => '$k').toList()
            : const [],
        extras: extrasOf(j, const {'id', 'name', 'icon', 'keywords'}),
      );

  JsonMap toJson() =>
      {...extras, 'id': id, 'icon': icon, 'name': name, 'keywords': keywords};

  SpendCategory copyWith({String? name, String? icon, List<String>? keywords}) =>
      SpendCategory(
        id: id,
        name: name ?? this.name,
        icon: icon ?? this.icon,
        keywords: keywords ?? this.keywords,
        extras: extras,
      );
}

/// Someone you put spends on your card for.
class Person {
  const Person({required this.id, required this.name, this.created, this.extras = const {}});
  final String id;
  final String name;
  final int? created;
  final JsonMap extras;

  factory Person.fromJson(JsonMap j) => Person(
        id: asStr(j['id']) ?? '',
        name: (asStr(j['name']) ?? '').length > 60
            ? (asStr(j['name']) ?? '').substring(0, 60)
            : (asStr(j['name']) ?? ''),
        created: asInt(j['created']),
        extras: extrasOf(j, const {'id', 'name', 'created'}),
      );

  JsonMap toJson() =>
      {...extras, 'id': id, 'name': name, if (created != null) 'created': created};
}

/// Money received back from a person for spends made on their behalf.
class Receipt {
  const Receipt({
    required this.id,
    required this.personId,
    required this.date,
    required this.amount,
    required this.settles,
    this.acctId = '',
    this.app = '',
    this.note = '',
    this.txnIds = const [],
    this.created,
    this.extras = const {},
  });

  final String id;
  final String personId;
  final String date;

  /// What actually arrived.
  final double amount;

  /// What the ticked spends add up to.
  final double settles;
  final String acctId;
  final String app;
  final String note;
  final List<String> txnIds;
  final int? created;
  final JsonMap extras;

  static const _known = {
    'id', 'personId', 'date', 'amount', 'settles', 'acctId', 'app', 'note',
    'txnIds', 'created',
  };

  factory Receipt.fromJson(JsonMap j) => Receipt(
        id: asStr(j['id']) ?? '',
        personId: asStr(j['personId']) ?? '',
        date: asStr(j['date']) ?? '',
        amount: asNumOr(j['amount'], 0),
        settles: asNumOr(j['settles'], asNumOr(j['amount'], 0)),
        acctId: asStr(j['acctId']) ?? '',
        app: asStr(j['app']) ?? '',
        note: asStr(j['note']) ?? '',
        txnIds: j['txnIds'] is List
            ? (j['txnIds'] as List).map((e) => '$e').toList()
            : const [],
        created: asInt(j['created']),
        extras: extrasOf(j, _known),
      );

  JsonMap toJson() => {
        ...extras,
        'id': id,
        'personId': personId,
        'date': date,
        'amount': wnum(amount),
        'settles': wnum(settles),
        'acctId': acctId,
        'app': app,
        'note': note,
        'txnIds': txnIds,
        if (created != null) 'created': created,
      };
}

/// A savings account money comes back into.
class SavingsAccount {
  const SavingsAccount({
    required this.id,
    this.bank = '',
    this.last4 = '',
    this.nick = '',
    this.extras = const {},
  });

  final String id;
  final String bank;
  final String last4;
  final String nick;
  final JsonMap extras;

  /// "HDFC ••1234", or the nickname first when there is one.
  String get label {
    final lead = nick.isNotEmpty ? nick : (bank.isNotEmpty ? bank : 'Account');
    return last4.isNotEmpty ? '$lead ••$last4' : lead;
  }

  factory SavingsAccount.fromJson(JsonMap j) {
    final digits = (asStr(j['last4']) ?? '${j['last4'] ?? ''}').replaceAll(RegExp(r'\D'), '');
    return SavingsAccount(
      id: asStr(j['id']) ?? '',
      bank: asStr(j['bank']) ?? '',
      last4: digits.length > 4 ? digits.substring(digits.length - 4) : digits,
      nick: asStr(j['nick']) ?? '',
      extras: extrasOf(j, const {'id', 'bank', 'last4', 'nick'}),
    );
  }

  JsonMap toJson() => {
        ...extras,
        'id': id,
        'bank': bank,
        'last4': last4,
        if (nick.isNotEmpty) 'nick': nick,
      };
}
