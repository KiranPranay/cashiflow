import 'package:hive/hive.dart';

part 'category_model.g.dart';

@HiveType(typeId: 2)
class CategoryModel extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final String name;

  @HiveField(2)
  final String type; // 'Expense', 'Income', 'Transfer'

  @HiveField(3)
  final int colorHex;

  @HiveField(4)
  final String iconName;

  /// True when money in this category only passes through: handled for
  /// somebody else, or routed through one account to reach another.
  ///
  /// It still moves balances. It is left out of spending and income totals,
  /// because counting it reports money as spent or earned that never was.
  @HiveField(5, defaultValue: false)
  final bool isPassThrough;

  /// True when this category holds fees charged by a third party for handling
  /// money — a commission, convenience fee or service charge.
  ///
  /// A charge is real spending and stays in the totals. Marking it only means
  /// it is also reported on its own, so the cost of an arrangement is visible
  /// next to the sums it moved.
  @HiveField(6, defaultValue: false)
  final bool isServiceCharge;

  /// Which arrangement this category belongs to, when there is more than one.
  ///
  /// Somebody who moves money this way usually has several routes running at
  /// once, each with its own counterparty and its own rate. Pooling them gives
  /// a figure that describes none of them. Categories sharing a name here are
  /// reported together; those without one fall into a single unnamed pool.
  @HiveField(7)
  final String? handlingGroup;

  /// The rate that was agreed for this arrangement, as a percentage.
  ///
  /// Two jobs. It is the measure a charge is checked against, and where the
  /// fee is deducted before the money comes back — so there is no payment to
  /// record anywhere — it is the only way the cost can be known at all.
  @HiveField(8)
  final double? expectedRate;

  CategoryModel({
    required this.id,
    required this.name,
    required this.type,
    this.colorHex = 0xFFAAAAAA,
    this.iconName = 'category',
    this.isPassThrough = false,
    this.isServiceCharge = false,
    this.handlingGroup,
    this.expectedRate,
  });

  /// Sets — or with null clears — the arrangement and its rate.
  ///
  /// [copyWith] reads null as "leave it alone", so without this a rate typed
  /// by mistake could never be taken back out again.
  CategoryModel withHandling({
    required bool passesThrough,
    required bool holdsCharges,
    required String? group,
    required double? rate,
  }) =>
      CategoryModel(
        id: id,
        name: name,
        type: type,
        colorHex: colorHex,
        iconName: iconName,
        isPassThrough: passesThrough,
        isServiceCharge: holdsCharges,
        handlingGroup: (passesThrough || holdsCharges) ? group : null,
        expectedRate: (passesThrough || holdsCharges) ? rate : null,
      );

  CategoryModel copyWith({
    String? id,
    String? name,
    String? type,
    int? colorHex,
    String? iconName,
    bool? isPassThrough,
    bool? isServiceCharge,
    String? handlingGroup,
    double? expectedRate,
  }) {
    return CategoryModel(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      colorHex: colorHex ?? this.colorHex,
      iconName: iconName ?? this.iconName,
      isPassThrough: isPassThrough ?? this.isPassThrough,
      isServiceCharge: isServiceCharge ?? this.isServiceCharge,
      handlingGroup: handlingGroup ?? this.handlingGroup,
      expectedRate: expectedRate ?? this.expectedRate,
    );
  }
}
