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

  AccountModel({
    required this.id,
    required this.name,
    required this.type,
    required this.balance,
    this.openingBalance = 0.0,
    this.openingBalanceDate,
    this.creditLimit = 0.0,
    this.limitGroup,
    this.colorHex = 0xFFAAAAAA,
    this.iconName = 'account_balance',
  });

  AccountModel copyWith({
    String? id,
    String? name,
    String? type,
    double? balance,
    double? openingBalance,
    DateTime? openingBalanceDate,
    double? creditLimit,
    String? limitGroup,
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
      colorHex: colorHex ?? this.colorHex,
      iconName: iconName ?? this.iconName,
    );
  }

  /// Sets — or with null clears — the shared-limit label.
  ///
  /// [copyWith] cannot do this: it reads null as "leave it alone", so there
  /// would be no way to take a card back out of a pool.
  AccountModel copyWithLimitGroup(String? group) => AccountModel(
        id: id,
        name: name,
        type: type,
        // ignore: deprecated_member_use_from_same_package
        balance: balance,
        openingBalance: openingBalance,
        openingBalanceDate: openingBalanceDate,
        creditLimit: creditLimit,
        limitGroup: group,
        colorHex: colorHex,
        iconName: iconName,
      );
}
