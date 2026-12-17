import 'package:hive/hive.dart';

import 'package:cashi_flow/domain/amortisation.dart';

part 'loan_model.g.dart';

/// A debt with a schedule: a home loan, a car loan, a personal loan, an EMI on
/// a purchase.
///
/// Only the terms are stored. What is owed today, how many instalments are
/// left and what the next one costs are all worked out from them in
/// [amortisation], because a stored outstanding balance is a number that goes
/// stale the moment it is written — which is exactly what went wrong with
/// account balances before they were derived from the ledger.
@HiveType(typeId: 4)
class LoanModel extends HiveObject {
  @HiveField(0)
  final String id;

  /// What the user calls it: "Car loan", "Flat".
  @HiveField(1)
  final String name;

  /// Who it is owed to.
  @HiveField(2)
  final String lender;

  /// What was borrowed.
  @HiveField(3)
  final double principal;

  /// The yearly rate as a percentage: 9.25 means 9.25%.
  @HiveField(4)
  final double annualInterestRate;

  /// What the lender actually takes each month, when it is known. Zero means
  /// "work it out from the terms".
  @HiveField(5, defaultValue: 0.0)
  final double emiAmount;

  /// The full term, in instalments.
  @HiveField(6, defaultValue: 0)
  final int tenureMonths;

  /// When the first instalment was or is due.
  @HiveField(7)
  final DateTime startDate;

  /// The account the instalment is debited from, when the user has said.
  /// Only used to show where the money leaves from.
  @HiveField(8)
  final String? accountId;

  /// What was owed on [outstandingAsOf], for a loan that was already running
  /// before the app knew about it. Null means the schedule runs from the start.
  @HiveField(9)
  final double? outstandingOverride;

  @HiveField(10)
  final DateTime? outstandingAsOf;

  /// Settled, refinanced or otherwise done with. Kept rather than deleted, so
  /// a loan that has been paid off does not take its history with it.
  @HiveField(11, defaultValue: false)
  final bool closed;

  @HiveField(12)
  final String? notes;

  LoanModel({
    required this.id,
    required this.name,
    required this.lender,
    required this.principal,
    required this.annualInterestRate,
    required this.startDate,
    this.emiAmount = 0,
    this.tenureMonths = 0,
    this.accountId,
    this.outstandingOverride,
    this.outstandingAsOf,
    this.closed = false,
    this.notes,
  });

  /// The terms, in the form the arithmetic takes them.
  LoanTerms get terms => LoanTerms(
        principal: principal,
        annualRate: annualInterestRate,
        months: tenureMonths,
        start: startDate,
        emi: emiAmount > 0 ? emiAmount : null,
        outstandingOverride: outstandingOverride,
        outstandingAsOf: outstandingAsOf,
      );

  /// Where this loan stands on [asOf].
  LoanStanding standing(DateTime asOf) => standingAt(terms, asOf);

  LoanModel copyWith({
    String? id,
    String? name,
    String? lender,
    double? principal,
    double? annualInterestRate,
    double? emiAmount,
    int? tenureMonths,
    DateTime? startDate,
    String? accountId,
    double? outstandingOverride,
    DateTime? outstandingAsOf,
    bool? closed,
    String? notes,
  }) =>
      LoanModel(
        id: id ?? this.id,
        name: name ?? this.name,
        lender: lender ?? this.lender,
        principal: principal ?? this.principal,
        annualInterestRate: annualInterestRate ?? this.annualInterestRate,
        emiAmount: emiAmount ?? this.emiAmount,
        tenureMonths: tenureMonths ?? this.tenureMonths,
        startDate: startDate ?? this.startDate,
        accountId: accountId ?? this.accountId,
        outstandingOverride: outstandingOverride ?? this.outstandingOverride,
        outstandingAsOf: outstandingAsOf ?? this.outstandingAsOf,
        closed: closed ?? this.closed,
        notes: notes ?? this.notes,
      );
}
