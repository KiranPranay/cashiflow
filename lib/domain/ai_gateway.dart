/// The figures, worked out in advance, for another app on this phone to read.
///
/// The content provider that serves other apps is Kotlin, and Kotlin must never
/// open Hive: the boxes already have a writer in the Dart isolate, and a second
/// reader holding the same lock file is how a ledger gets corrupted. The daily
/// backup makes the same choice for the same reason.
///
/// So the app works the answers out while it is open and leaves them in a file.
/// The provider reads that file and serves it. Nothing is recomputed on the
/// Kotlin side, which means there is exactly one implementation of every figure
/// in this app, and it is the one the screens use.
///
/// The cost of that choice is honest and bounded: an answer is as fresh as the
/// last time the app ran. Every answer carries [kAsOf] so a caller can see
/// exactly how old its figures are rather than having to trust them.
library;

import 'ai_mcp.dart' show mcpTools;
import 'ai_queries.dart';

/// Bumped when the shape of the file changes in a way a reader would notice.
const int kGatewaySchemaVersion = 1;

/// The key every answer carries: the instant its figures were true.
const String kAsOf = 'as_of';

/// How far ahead the dues answer is worked out, in days.
///
/// Three rather than any number the caller likes, because each one is a whole
/// answer computed in advance. A caller asking for 45 days is served the 90-day
/// answer, and the answer says 90, so nothing is silently mislabelled.
const List<int> kEmiHorizons = [7, 30, 90];

/// How many months of spending are held, counting the current one.
const int kGatewayMonths = 12;

/// The answers a granted app can read, worked out from one snapshot.
///
/// [names] is the whole of the privacy choice here. Passed in rather than
/// defaulted so the caller has to have an opinion: the figures are the user's,
/// but the names on the rotated cards belong to other people.
Map<String, dynamic> buildGatewayAnswers(
  FinancialSnapshot snapshot, {
  required AiNamePolicy names,
  DateTime? generatedAt,
}) {
  final now = generatedAt ?? snapshot.asOf;

  final months = <String, dynamic>{};
  for (var back = 0; back < kGatewayMonths; back++) {
    final month = DateTime(snapshot.asOf.year, snapshot.asOf.month - back);
    months[monthKey(month)] = getMonthlyExpenses(snapshot, month).toJson();
  }

  final emis = <String, dynamic>{};
  for (final days in kEmiHorizons) {
    emis['$days'] =
        getUpcomingEmis(snapshot, withinDays: days, names: names).toJson();
  }

  // The most recent page, at the ceiling. A caller narrowing by date or account
  // filters inside this set; one reaching past its oldest row is told so by
  // `truncated` rather than being handed a short answer that looks complete.
  final recent = searchTransactions(snapshot, limit: kRowCeiling).toJson();
  final total = recent['total_matching'] as int;
  final returned = recent['returned'] as int;

  return {
    'schema_version': kGatewaySchemaVersion,
    'gateway_version': kGatewaySchemaVersion,
    'generated_at': now.toIso8601String(),
    kAsOf: snapshot.asOf.toIso8601String(),
    'currency': kCurrency,
    'source': 'Cashi Flow, on this phone',
    'months_held': months.keys.toList(),
    'emi_horizons': kEmiHorizons,
    'tools': [for (final tool in mcpTools()) tool.toJson()],
    'answers': {
      'get_account_balances': getAccountBalances(snapshot, names: names).toJson(),
      'get_credit_card_dues': getCreditCardDues(snapshot, names: names).toJson(),
      'get_upcoming_emis': emis,
      'get_monthly_expenses': months,
      'search_transactions': {
        ...recent,
        // What the Kotlin side needs in order to answer a filtered query
        // without ever claiming to have seen rows it does not hold.
        'rows_held': returned,
        'source_total': total,
        'truncated': returned < total,
      },
    },
  };
}

/// The key a month is held under: `2026-12`.
String monthKey(DateTime month) =>
    '${month.year.toString().padLeft(4, '0')}-'
    '${month.month.toString().padLeft(2, '0')}';

/// The published horizon a caller's [days] is served from.
///
/// The smallest horizon that covers what was asked, falling back to the largest
/// held. Asking for less than the smallest gets the smallest, which is the only
/// honest direction to round: an answer must never leave out something due.
int horizonFor(int days) {
  for (final horizon in kEmiHorizons) {
    if (days <= horizon) return horizon;
  }
  return kEmiHorizons.last;
}
