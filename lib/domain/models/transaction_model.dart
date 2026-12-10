import 'package:hive/hive.dart';

part 'transaction_model.g.dart';

@HiveType(typeId: 0)
class TransactionModel extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final double amount;

  @HiveField(2)
  final DateTime timestamp;

  @HiveField(3)
  final String title; // What it was for, e.g., "Grocery", "HDFC Debit"

  @HiveField(4)
  final String type; // 'Expense', 'Income', 'Transfer'
  
  @HiveField(5)
  final String accountId; // The bank/credit card where this occurred

  @HiveField(6)
  final String? categoryId; // The category it belongs to (e.g. food)

  @HiveField(7)
  final String? description; // Optional notes

  @HiveField(8)
  final String status; // 'pending' (intent triggered), 'needs_review' (from notification), 'success' (verified), 'cancelled'

  @HiveField(9)
  final String? rawNotificationText; // For debugging and matching logic

  @HiveField(10)
  final String? destinationAccountId; // Only used when type is 'Transfer'

  @HiveField(11)
  final String? referenceNumber; // e.g. UTR, UPI Ref, receipt number

  /// A payment between the user's own accounts, captured from only one side
  /// (e.g. "Received Rs.500 ... from <your own name>"). [type] still carries
  /// the real direction so balances stay correct; this flag keeps it out of
  /// the income and expense totals, where it would double-count.
  @HiveField(12, defaultValue: false)
  final bool isSelfTransfer;

  /// True when the category was not settled with certainty — an on-device model
  /// chose it, or it disagreed with the keyword list. Such a row waits in the
  /// review inbox with the category pre-filled rather than being filed, because
  /// a guess presented as a fact is worse than an obvious question.
  @HiveField(13, defaultValue: false)
  final bool categoryGuessed;

  /// What the on-device model made of the notification, when it was asked.
  ///
  /// Kept because the review inbox shows the reasoning behind a row, not just
  /// the row. A capture the rules could not settle and the model read as a real
  /// payment is a different thing to answer than one nobody has an opinion
  /// about, and the user cannot tell the two apart unless it is written down.
  @HiveField(14)
  final String? screeningNote;

  TransactionModel({
    required this.id,
    required this.amount,
    required this.timestamp,
    required this.title,
    required this.type,
    required this.accountId,
    this.categoryId,
    this.destinationAccountId,
    this.referenceNumber,
    this.description,
    this.status = 'success',
    this.rawNotificationText,
    this.isSelfTransfer = false,
    this.categoryGuessed = false,
    this.screeningNote,
  });

  TransactionModel copyWith({
    String? id,
    double? amount,
    DateTime? timestamp,
    String? title,
    String? type,
    String? accountId,
    String? categoryId,
    String? destinationAccountId,
    String? referenceNumber,
    String? description,
    String? status,
    String? rawNotificationText,
    bool? isSelfTransfer,
    bool? categoryGuessed,
    String? screeningNote,
  }) {
    return TransactionModel(
      id: id ?? this.id,
      amount: amount ?? this.amount,
      timestamp: timestamp ?? this.timestamp,
      title: title ?? this.title,
      type: type ?? this.type,
      accountId: accountId ?? this.accountId,
      categoryId: categoryId ?? this.categoryId,
      destinationAccountId: destinationAccountId ?? this.destinationAccountId,
      referenceNumber: referenceNumber ?? this.referenceNumber,
      description: description ?? this.description,
      status: status ?? this.status,
      rawNotificationText: rawNotificationText ?? this.rawNotificationText,
      isSelfTransfer: isSelfTransfer ?? this.isSelfTransfer,
      categoryGuessed: categoryGuessed ?? this.categoryGuessed,
      screeningNote: screeningNote ?? this.screeningNote,
    );
  }
}
