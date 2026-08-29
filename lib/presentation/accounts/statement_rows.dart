/// Turns an account's ledger into the rows a statement screen draws.
///
/// Kept separate from the widget so the ordering and paging rules — the parts
/// that are easy to get subtly wrong — can be tested directly.
library;

import 'package:cashi_flow/domain/balance.dart';

/// How many transactions to show before offering to load more. Long histories
/// stay quick to open because only this many rows are ever built at once.
const int kLedgerPageSize = 40;

sealed class StatementRow {
  const StatementRow();
}

/// The balance before the oldest item shown. Only appears once everything has
/// been loaded, so it always sits at the true bottom of the history.
class OpeningRow extends StatementRow {
  final double balance;
  final DateTime? asOf;
  const OpeningRow(this.balance, this.asOf);
}

/// Stands in for the older items not built yet.
class LoadMoreRow extends StatementRow {
  final int remaining;
  const LoadMoreRow(this.remaining);
}

class DayHeaderRow extends StatementRow {
  final DateTime day;
  const DayHeaderRow(this.day);
}

class EntryRow extends StatementRow {
  final LedgerEntry entry;
  const EntryRow(this.entry);
}

/// An end-of-day or end-of-month balance the user can match to their bank.
class ClosingRow extends StatementRow {
  final DateTime cutoff;
  final double balance;
  final bool isMonth;
  const ClosingRow(this.cutoff, this.balance, this.isMonth);
}

/// Builds the visible rows newest-first.
///
/// [ledger] must be oldest-first, because that is the only order a running
/// balance can be worked out in; the reversal here is purely for display. Only
/// the newest [pageSize] entries become rows, so a long history costs the same
/// to open as a short one.
///
/// Within a day the end-of-day balance sits directly under the date, which puts
/// it beside that day's latest transaction instead of its earliest.
List<StatementRow> buildStatementRows({
  required List<LedgerEntry> ledger,
  required double openingBalance,
  DateTime? openingBalanceDate,
  int pageSize = kLedgerPageSize,
}) {
  final hiddenOlder = ledger.length > pageSize;
  final visible = hiddenOlder ? ledger.sublist(ledger.length - pageSize) : ledger;

  final rows = <StatementRow>[];
  for (var i = visible.length - 1; i >= 0; i--) {
    final entry = visible[i];
    final day = entry.tx.timestamp;
    final isNewestOfDay =
        i == visible.length - 1 || !isSameDay(visible[i + 1].tx.timestamp, day);

    if (isNewestOfDay) {
      final isNewestOfMonth =
          i == visible.length - 1 || !isSameMonth(visible[i + 1].tx.timestamp, day);
      if (isNewestOfMonth) {
        rows.add(ClosingRow(endOfMonth(day), entry.balanceAfter, true));
      }
      rows.add(DayHeaderRow(day));
      rows.add(ClosingRow(endOfDay(day), entry.balanceAfter, false));
    }
    rows.add(EntryRow(entry));
  }

  rows.add(hiddenOlder
      ? LoadMoreRow(ledger.length - pageSize)
      : OpeningRow(openingBalance, openingBalanceDate));
  return rows;
}
