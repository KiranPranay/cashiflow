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

  CategoryModel({
    required this.id,
    required this.name,
    required this.type,
    this.colorHex = 0xFFAAAAAA,
    this.iconName = 'category',
    this.isPassThrough = false,
    this.isServiceCharge = false,
  });

  CategoryModel copyWith({
    String? id,
    String? name,
    String? type,
    int? colorHex,
    String? iconName,
    bool? isPassThrough,
    bool? isServiceCharge,
  }) {
    return CategoryModel(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      colorHex: colorHex ?? this.colorHex,
      iconName: iconName ?? this.iconName,
      isPassThrough: isPassThrough ?? this.isPassThrough,
      isServiceCharge: isServiceCharge ?? this.isServiceCharge,
    );
  }
}
