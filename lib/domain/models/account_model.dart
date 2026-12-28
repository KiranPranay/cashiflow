import 'package:hive/hive.dart';

part 'account_model.g.dart';

@HiveType(typeId: 1)
class AccountModel extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final String name;

  @HiveField(2)
  final String type; // 'Bank', 'Credit', 'Wallet', 'Cash'

  /// LEGACY: a stored running total that six different call sites used to
  /// patch by hand, while notification-captured transactions never touched it
  /// at all — so it silently drifted from the ledger. It is migrated into
  /// [openingBalance] on first launch and is no longer read anywhere. Use
  /// `currentBalanceOf(account, transactions)` from domain/balance.dart.
  @Deprecated('Balances are derived from the ledger; see openingBalance')
  @HiveField(3)
  final double balance;

  @HiveField(4)
  final double creditLimit; // Only applicable for 'Credit' type

  @HiveField(5)
  final int colorHex;

  @HiveField(6)
  final String iconName;

  /// The account's balance before any transaction in the ledger is applied.
  /// Every displayed balance is this plus the signed sum of the account's
  /// transactions, so a balance can always be reconciled against a statement.
  @HiveField(7, defaultValue: 0.0)
  final double openingBalance;

  /// When [openingBalance] was true. Transactions at or before this instant are
  /// assumed to be already reflected in it. Null means "before all time".
  @HiveField(8)
  final DateTime? openingBalanceDate;

  /// Cards issued against ONE sanctioned limit carry the same label here.
  ///
  /// A Flipkart Axis card opened beside an Axis Privilege card does not get a
  /// limit of its own: both draw on the same pool, and spending on either
  /// leaves less for both. Each card still keeps its own ledger, so each has
  /// its own outstanding; it is the limit, and therefore the headroom, that is
  /// shared. Null or blank means the card's limit is its own.
  @HiveField(9)
  final String? limitGroup;

  /// The day of the month the card's bill is generated, 1–31.
  ///
  /// Not the payment due date: this is the day the statement is cut, which is
  /// what decides which bill a purchase lands on. Null on a card whose cycle
  /// has not been recorded, and on everything that is not a card.
  @HiveField(10)
  final int? statementDay;

  /// Whose card this is, when it is not the user's own.
  ///
  /// Somebody who rotates a friend's cards owes real money on them and must
  /// see it in what they owe — but the limits on those cards are not theirs.
  /// Counting that headroom as the user's own would overstate what they can
  /// still spend, which is the one figure a person in that position must not
  /// get wrong.
  ///
  /// Null, or blank, means the card is the user's. A name here means the debt
  /// is still the user's but the card, and its limit, belong to that person.
  @HiveField(11)
  final String? heldBy;

  /// The day of the month the card's payment is due, 1–31.
  ///
  /// The other date a card has. [statementDay] decides which bill a purchase
  /// lands on; this one is the date money must actually leave by, and it is
  /// the one that costs money to miss. Null on a card whose due day has not
  /// been recorded, and on everything that is not a card.
  @HiveField(12)
  final int? dueDay;

  AccountModel({
    required this.id,
    required this.name,
    required this.type,
    required this.balance,
    this.openingBalance = 0.0,
    this.openingBalanceDate,
    this.creditLimit = 0.0,
    this.limitGroup,
    this.statementDay,
    this.heldBy,
    this.dueDay,
    this.colorHex = 0xFFAAAAAA,
    this.iconName = 'account_balance',
  });

  /// Whether the card is the user's own, rather than one they borrow.
  bool get isOwnCard => (heldBy ?? '').trim().isEmpty;

  AccountModel copyWith({
    String? id,
    String? name,
    String? type,
    double? balance,
    double? openingBalance,
    DateTime? openingBalanceDate,
    double? creditLimit,
    String? limitGroup,
    int? statementDay,
    String? heldBy,
    int? dueDay,
    int? colorHex,
    String? iconName,
  }) {
    return AccountModel(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      balance: balance ?? this.balance,
      openingBalance: openingBalance ?? this.openingBalance,
      openingBalanceDate: openingBalanceDate ?? this.openingBalanceDate,
      creditLimit: creditLimit ?? this.creditLimit,
      limitGroup: limitGroup ?? this.limitGroup,
      statementDay: statementDay ?? this.statementDay,
      heldBy: heldBy ?? this.heldBy,
      dueDay: dueDay ?? this.dueDay,
      colorHex: colorHex ?? this.colorHex,
      iconName: iconName ?? this.iconName,
    );
  }

  /// Sets — or with null clears — the shared-limit label.
  AccountModel copyWithLimitGroup(String? group) =>
      _copyExactly(limitGroup: group, statementDay: statementDay, heldBy: heldBy, dueDay: dueDay);

  /// Sets — or with null clears — the day the card's bill is generated.
  AccountModel copyWithStatementDay(int? day) =>
      _copyExactly(limitGroup: limitGroup, statementDay: day, heldBy: heldBy, dueDay: dueDay);

  /// Sets — or with null clears — whose card this is.
  AccountModel copyWithHeldBy(String? who) =>
      _copyExactly(limitGroup: limitGroup, statementDay: statementDay, heldBy: who, dueDay: dueDay);

  /// Sets — or with null clears — the day the card's payment is due.
  AccountModel copyWithDueDay(int? day) =>
      _copyExactly(limitGroup: limitGroup, statementDay: statementDay, heldBy: heldBy, dueDay: day);

  /// A copy in which the nullable card fields are stated outright.
  ///
  /// [copyWith] cannot clear any of them: it reads null as "leave it alone",
  /// so there would be no way to take a card back out of a pool, to forget a
  /// billing day once it had been recorded, or to hand a borrowed card back.
  /// All are required here so that a caller has to say what happens to each.
  AccountModel _copyExactly({
    required String? limitGroup,
    required int? statementDay,
    required String? heldBy,
    required int? dueDay,
  }) =>
      AccountModel(
        id: id,
        name: name,
        type: type,
        // ignore: deprecated_member_use_from_same_package
        balance: balance,
        openingBalance: openingBalance,
        openingBalanceDate: openingBalanceDate,
        creditLimit: creditLimit,
        limitGroup: limitGroup,
        statementDay: statementDay,
        heldBy: heldBy,
        dueDay: dueDay,
        colorHex: colorHex,
        iconName: iconName,
      );
}
