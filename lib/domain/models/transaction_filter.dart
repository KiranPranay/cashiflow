import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// The set of narrowing rules the history screen and the Excel export share, so
/// what gets exported is exactly what the list showed.
class TransactionFilter {
  const TransactionFilter({
    this.range,
    this.accountId,
    this.categoryId,
    this.newestFirst = true,
  });

  /// `null` means no date bound.
  final ExportDateRange? range;
  final String? accountId;
  final String? categoryId;
  final bool newestFirst;

  bool get hasAccountOrCategory => accountId != null || categoryId != null;

  /// Only settled transactions are ever included; pending and needs-review
  /// entries are not real money movements yet.
  List<TransactionModel> apply(List<TransactionModel> all) {
    final result = all.where((t) {
      if (t.status != 'success') return false;
      if (range != null && !range!.contains(t.timestamp)) return false;
      if (accountId != null &&
          t.accountId != accountId &&
          !(t.type == 'Transfer' && t.destinationAccountId == accountId)) {
        return false;
      }
      if (categoryId != null && t.categoryId != categoryId) return false;
      return true;
    }).toList();

    result.sort((a, b) => newestFirst
        ? b.timestamp.compareTo(a.timestamp)
        : a.timestamp.compareTo(b.timestamp));
    return result;
  }
}
