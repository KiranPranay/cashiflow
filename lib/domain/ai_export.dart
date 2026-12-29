/// One file, holding as much of the picture as was asked for and nothing else.
///
/// This exists because the backup cannot do this job. A backup's purpose is to
/// put the phone back exactly as it was, so it must carry the Gemini key, the
/// account holder's name and the raw text of every bank notification. Handing
/// that to an assistant hands over all three. They are different files with
/// opposite requirements, and trying to serve both from one of them is how the
/// wrong one gets shared.
///
/// Two sizes, because the two uses are different sizes:
///
///  - **Brief** is the picture: balances, what is owed, what is due, and the
///    last few months as totals. A few kilobytes — small enough to paste into
///    a chat window, which is how it will actually be used.
///  - **Full** adds the transactions themselves for the chosen window. Useful
///    when the question is about particular payments, and much larger; a year
///    of this ledger is thousands of rows.
///
/// Everything in either is built from [ai_queries], which is built from the
/// same functions the screens use. A figure in this file and the figure on the
/// dashboard are the same figure, because they came from the same line of code.
library;

import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/spending.dart';

/// How much of the ledger goes in.
enum AiExportDetail {
  /// Totals and standing figures only. Pasteable.
  brief('Summary only', 'Balances, debts and monthly totals'),

  /// Plus every transaction in the window.
  full('Include transactions', 'Every payment in the chosen period');

  const AiExportDetail(this.label, this.note);

  final String label;
  final String note;
}

/// What the user chose to export.
class AiExportOptions {
  const AiExportOptions({
    this.detail = AiExportDetail.brief,
    this.range,
    this.periodLabel = 'All time',
    this.accountIds = const <String>{},
    this.categoryIds = const <String>{},
    this.includeCards = true,
    this.includeLoans = true,
    this.includeCategories = true,
    this.includeHolderNames = true,
    this.monthsOfHistory = 6,
    this.maxTransactions = kRowCeiling,
  });

  final AiExportDetail detail;

  /// The window transactions are taken from. Null means no date bound.
  ///
  /// Standing figures — balances, what is owed, what is due — are always as at
  /// now regardless of this. A balance "for last March" is not a thing the app
  /// knows, and inventing one would be worse than ignoring the filter.
  final ExportDateRange? range;

  /// What the user tapped, written into the header so the file says what it is.
  final String periodLabel;

  /// Empty means every account. Narrowing applies to the transactions and to
  /// the accounts listed, not to the totals, which are always the real ones.
  final Set<String> accountIds;

  /// Empty means every category.
  final Set<String> categoryIds;

  final bool includeCards;
  final bool includeLoans;

  /// The category list itself, so an assistant can see which ones the user has
  /// marked as pass-through and which hold handling fees.
  final bool includeCategories;

  /// Whether to name the people whose cards are being rotated.
  final bool includeHolderNames;

  /// How many months of totals go in the trend.
  final int monthsOfHistory;

  /// A ceiling on transaction rows, separate from the window.
  final int maxTransactions;

  AiNamePolicy get names =>
      includeHolderNames ? AiNamePolicy.named : AiNamePolicy.anonymous;

  bool get narrowsAccounts => accountIds.isNotEmpty;
  bool get narrowsCategories => categoryIds.isNotEmpty;

  AiExportOptions copyWith({
    AiExportDetail? detail,
    ExportDateRange? range,
    bool clearRange = false,
    String? periodLabel,
    Set<String>? accountIds,
    Set<String>? categoryIds,
    bool? includeCards,
    bool? includeLoans,
    bool? includeCategories,
    bool? includeHolderNames,
    int? monthsOfHistory,
    int? maxTransactions,
  }) =>
      AiExportOptions(
        detail: detail ?? this.detail,
        range: clearRange ? null : (range ?? this.range),
        periodLabel: periodLabel ?? this.periodLabel,
        accountIds: accountIds ?? this.accountIds,
        categoryIds: categoryIds ?? this.categoryIds,
        includeCards: includeCards ?? this.includeCards,
        includeLoans: includeLoans ?? this.includeLoans,
        includeCategories: includeCategories ?? this.includeCategories,
        includeHolderNames: includeHolderNames ?? this.includeHolderNames,
        monthsOfHistory: monthsOfHistory ?? this.monthsOfHistory,
        maxTransactions: maxTransactions ?? this.maxTransactions,
      );
}

/// What the file is, said in the file.
///
/// An assistant reading this has no idea what Cashi Flow is, what a "pool" is,
/// or that a card's balance means headroom rather than money. Two sentences at
/// the top are cheaper than every answer afterwards being wrong.
const String kAiExportPurpose =
    'A read-only snapshot of one person\'s personal finances, exported from '
    'Cashi Flow for analysis. All amounts are in INR. It holds no credentials, '
    'no account or card numbers, no bank statement text and no reference '
    'numbers. Figures are derived from the payments the app recorded.';

/// Things an assistant will otherwise get wrong, stated once.
const Map<String, String> kAiExportConventions = {
  'card_balance':
      'For a credit card, balance_available is the credit left to spend, not '
          'money held. What is owed is credit_limit minus that.',
  'cash_and_bank':
      'Money actually held. Card headroom is deliberately not added into it.',
  'spending':
      'Self transfers, credit card payments, money that only passed through '
          'and reconciliation entries are excluded from spending and income '
          'totals, but still move balances.',
  'borrowed_cards':
      'A card held by somebody else carries the user\'s debt but not the '
          'user\'s limit, so its headroom is excluded from own_credit_limit.',
  'limit_pools':
      'Cards sharing one sanctioned limit each keep their own outstanding, but '
          'there is one limit and one lot of headroom between them.',
  'unconfirmed':
      'Captures nobody has confirmed yet are listed with status needs_review '
          'and are excluded from every total.',
  'card_statements': kDerivedCardNote,
};

/// Builds the export.
///
/// Pure: a map in, a map out, no files and no clock. [snapshot] carries the
/// instant, so the same ledger exported twice gives the same file apart from
/// [generatedAt].
Map<String, dynamic> buildAiExport(
  FinancialSnapshot snapshot, {
  required AiExportOptions options,
  required DateTime generatedAt,
}) {
  final filtered = _narrow(snapshot, options);

  final export = <String, dynamic>{
    'schema_version': kAiSchemaVersion,
    'generated_at': generatedAt.toIso8601String(),
    'as_of': snapshot.asOf.toIso8601String(),
    'currency': kCurrency,
    'source': 'Cashi Flow',
    'purpose': kAiExportPurpose,
    'detail': options.detail.name,
    'scope': {
      'period': options.periodLabel,
      'from': options.range?.start.toIso8601String(),
      'to': options.range?.end.toIso8601String(),
      'accounts': options.narrowsAccounts ? options.accountIds.length : 'all',
      'categories':
          options.narrowsCategories ? options.categoryIds.length : 'all',
      'holder_names_included': options.includeHolderNames,
    },
    'conventions': kAiExportConventions,
    'balances': getAccountBalances(snapshot, names: options.names).toJson(),
    'months': _monthlyTotals(snapshot, options),
    'this_month':
        getMonthlyExpenses(snapshot, snapshot.asOf).toJson(),
  };

  if (options.includeCards) {
    export['cards'] = getCreditCardDues(snapshot, names: options.names).toJson();
    export['upcoming'] =
        getUpcomingEmis(snapshot, withinDays: 45, names: options.names).toJson();
  }
  if (options.includeLoans) {
    export['loans'] = loanRows(snapshot);
  }
  if (options.includeCategories) {
    export['categories'] = [
      for (final c in snapshot.categories)
        {
          'id': c.id,
          'name': maskFreeText(c.name),
          'type': c.type,
          'passes_through': c.isPassThrough,
          'is_service_charge': c.isServiceCharge,
          'handling_group': maskOptional(c.handlingGroup),
          'expected_rate': c.expectedRate,
        }
    ];
  }
  if (options.detail == AiExportDetail.full) {
    final rules = snapshot.rules;
    final accounts = snapshot.accountsById;
    final categories = snapshot.categoriesById;
    final rows = filtered.take(options.maxTransactions).toList();
    export['transactions'] = {
      'total_matching': filtered.length,
      'returned': rows.length,
      'truncated': rows.length < filtered.length,
      'rows': [
        for (final tx in rows)
          transactionRow(tx,
              accounts: accounts, categories: categories, rules: rules)
      ],
    };
  }

  return export;
}

/// The transactions the chosen window and filters leave, newest first.
List<TransactionModel> _narrow(
  FinancialSnapshot snapshot,
  AiExportOptions options,
) {
  final range = options.range;
  final rows = <TransactionModel>[];
  for (final tx in snapshot.transactions) {
    if (!isVisible(tx)) continue;
    if (range != null && !range.contains(tx.timestamp)) continue;
    if (options.narrowsAccounts &&
        !options.accountIds.contains(tx.accountId) &&
        !(tx.destinationAccountId != null &&
            options.accountIds.contains(tx.destinationAccountId))) {
      continue;
    }
    if (options.narrowsCategories &&
        !options.categoryIds.contains(tx.categoryId)) {
      continue;
    }
    rows.add(tx);
  }
  rows.sort((a, b) => b.timestamp.compareTo(a.timestamp));
  return rows;
}

/// Month-by-month totals, oldest first.
///
/// Always the real totals across every account, never narrowed: a trend built
/// from a subset of accounts describes nothing a person would recognise.
List<Map<String, dynamic>> _monthlyTotals(
  FinancialSnapshot snapshot,
  AiExportOptions options,
) {
  final months = options.monthsOfHistory <= 0 ? 6 : options.monthsOfHistory;
  return [
    for (final row in monthlySpend(snapshot.transactions,
        upTo: snapshot.asOf, months: months, rules: snapshot.rules))
      {
        'month':
            '${row.month.year}-${row.month.month.toString().padLeft(2, '0')}',
        'spent': (row.spent * 100).roundToDouble() / 100,
        'earned': (row.earned * 100).roundToDouble() / 100,
        'net': (row.net * 100).roundToDouble() / 100,
      }
  ];
}

/// The export's transaction rows as CSV, for a spreadsheet or an assistant
/// that reads tables better than it reads nested JSON.
///
/// Only the transactions: the standing figures are a shape CSV cannot hold
/// without flattening it into something nobody can read.
String aiTransactionsCsv(Map<String, dynamic> export) {
  final section = export['transactions'];
  final rows = section is Map ? section['rows'] : null;
  const columns = [
    'date',
    'amount',
    'title',
    'type',
    'account',
    'category',
    'status',
    'counts_as_spending',
    'counts_as_earning',
    'is_self_transfer',
    'passes_through',
    'note',
  ];
  final buffer = StringBuffer()..writeln(columns.join(','));
  if (rows is! List) return buffer.toString();
  for (final row in rows) {
    if (row is! Map) continue;
    buffer.writeln([
      for (final column in columns) _csvCell(row[column]),
    ].join(','));
  }
  return buffer.toString();
}

/// One CSV cell, quoted when it has to be.
///
/// A merchant name with a comma in it ("SWIGGY, BENGALURU") is the normal case,
/// not the edge case, so this is not optional.
String _csvCell(Object? value) {
  if (value == null) return '';
  final text = value.toString();
  if (!text.contains(RegExp('[,"\n\r]'))) return text;
  return '"${text.replaceAll('"', '""')}"';
}

/// A short, human-readable account of what is in the file.
///
/// Shown in the sheet before anything is shared. Nobody reads 40 KB of JSON to
/// check what they are about to hand over, so the thing they will actually
/// read has to say the parts that matter: how many rows, which window, and
/// what is deliberately not in there.
String describeAiExport(Map<String, dynamic> export) {
  final lines = <String>[];
  final balances = export['balances'];
  final accounts =
      balances is Map && balances['accounts'] is List ? balances['accounts'] as List : const [];
  lines.add('${accounts.length} accounts, balances as at now');

  final months = export['months'];
  if (months is List && months.isNotEmpty) {
    lines.add('${months.length} months of totals '
        '(${(months.first as Map)['month']} to ${(months.last as Map)['month']})');
  }
  if (export['cards'] != null) {
    final cards = (export['cards'] as Map)['cards'];
    if (cards is List) lines.add('${cards.length} cards, with limits and due dates');
  }
  if (export['loans'] is List) {
    final loans = export['loans'] as List;
    lines.add('${loans.length} running ${loans.length == 1 ? 'loan' : 'loans'}');
  }
  final transactions = export['transactions'];
  if (transactions is Map) {
    final returned = transactions['returned'];
    final total = transactions['total_matching'];
    lines.add(returned == total
        ? '$returned transactions (${export['scope']?['period']})'
        : '$returned of $total transactions (${export['scope']?['period']})');
  } else {
    lines.add('No individual transactions');
  }
  lines.add('No keys, card numbers, statement text or reference numbers');
  return lines.join('\n');
}

/// `cashi_flow_for_ai_20261229.json`
String aiExportFileName(DateTime generatedAt, {required String extension}) {
  final stamp = '${generatedAt.year}'
      '${generatedAt.month.toString().padLeft(2, '0')}'
      '${generatedAt.day.toString().padLeft(2, '0')}';
  return 'cashi_flow_for_ai_$stamp.$extension';
}
