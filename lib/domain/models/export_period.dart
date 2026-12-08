/// User-facing time windows offered by the transaction Excel export.
///
/// Kept free of Flutter and `package:excel` imports so both the UI layer and
/// the export service can share it: `package:excel` exports its own `Border`
/// and `TextSpan`, which collide with Material's if both are imported together.
enum ExportPeriod {
  thisMonth('This Month'),
  lastMonth('Last Month'),
  last3Months('Last 3 Months'),
  thisYear('This Year'),
  thisFinancialYear('This FY'),
  allTime('All Time'),
  custom('Custom Range');

  const ExportPeriod(this.label);

  /// Short label shown on the period chip.
  final String label;
}

/// An inclusive [start]..[end] window. [end] is the last microsecond of its
/// day, so a transaction stamped 23:59 on the closing day is still included.
class ExportDateRange {
  const ExportDateRange(this.start, this.end);

  final DateTime start;
  final DateTime end;

  bool contains(DateTime timestamp) =>
      !timestamp.isBefore(start) && !timestamp.isAfter(end);

  /// e.g. "01 Apr 2026 – 31 Mar 2027"
  String get label => '${formatDay(start)} – ${formatDay(end)}';
}

DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime _endOfDay(DateTime d) =>
    DateTime(d.year, d.month, d.day, 23, 59, 59, 999, 999);

/// Last day of the month containing [year]/[month]. Day 0 of the following
/// month is the last day of this one, and Dart normalises a month of 13.
DateTime _endOfMonth(int year, int month) =>
    _endOfDay(DateTime(year, month + 1, 0));

const List<String> _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String monthName(int month) => _monthNames[month - 1];

/// "16 Jul 2026" — unambiguous across the dd/mm vs mm/dd divide.
String formatDay(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')} ${monthName(d.month)} ${d.year}';

/// "16 Jul 2026, 2:32 PM"
String formatDayTime(DateTime d) {
  final hour12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final minute = d.minute.toString().padLeft(2, '0');
  final meridiem = d.hour < 12 ? 'AM' : 'PM';
  return '${formatDay(d)}, $hour12:$minute $meridiem';
}

/// The Indian financial year (1 April – 31 March) containing [now].
ExportDateRange financialYearOf(DateTime now) {
  final startYear = now.month >= 4 ? now.year : now.year - 1;
  return ExportDateRange(
    DateTime(startYear, 4, 1),
    _endOfMonth(startYear + 1, 3),
  );
}

/// "FY 2026-27"
String financialYearLabel(DateTime now) {
  final startYear = now.month >= 4 ? now.year : now.year - 1;
  final endShort = (startYear + 1) % 100;
  return 'FY $startYear-${endShort.toString().padLeft(2, '0')}';
}

/// Resolves [period] into a concrete window, or `null` for [ExportPeriod.allTime]
/// (and for [ExportPeriod.custom] before the user has picked dates), meaning
/// "no date bound".
///
/// Calendar periods run to the end of their final month rather than to [now],
/// so the range matches the label the user tapped.
ExportDateRange? resolveExportRange(
  ExportPeriod period,
  DateTime now, {
  DateTime? customStart,
  DateTime? customEnd,
}) {
  switch (period) {
    case ExportPeriod.thisMonth:
      return ExportDateRange(
        DateTime(now.year, now.month, 1),
        _endOfMonth(now.year, now.month),
      );
    case ExportPeriod.lastMonth:
      return ExportDateRange(
        DateTime(now.year, now.month - 1, 1),
        _endOfMonth(now.year, now.month - 1),
      );
    case ExportPeriod.last3Months:
      return ExportDateRange(
        DateTime(now.year, now.month - 2, 1),
        _endOfMonth(now.year, now.month),
      );
    case ExportPeriod.thisYear:
      return ExportDateRange(DateTime(now.year, 1, 1), _endOfMonth(now.year, 12));
    case ExportPeriod.thisFinancialYear:
      return financialYearOf(now);
    case ExportPeriod.allTime:
      return null;
    case ExportPeriod.custom:
      if (customStart == null || customEnd == null) return null;
      return ExportDateRange(_startOfDay(customStart), _endOfDay(customEnd));
  }
}

/// The label shown on the chip and written into the report header.
String exportPeriodLabel(
  ExportPeriod period,
  DateTime now, {
  DateTime? customStart,
  DateTime? customEnd,
}) {
  switch (period) {
    case ExportPeriod.thisMonth:
      return '${monthName(now.month)} ${now.year}';
    case ExportPeriod.lastMonth:
      final prev = DateTime(now.year, now.month - 1, 1);
      return '${monthName(prev.month)} ${prev.year}';
    case ExportPeriod.thisYear:
      return '${now.year}';
    case ExportPeriod.thisFinancialYear:
      return financialYearLabel(now);
    case ExportPeriod.allTime:
      return 'All time';
    case ExportPeriod.last3Months:
    case ExportPeriod.custom:
      final range =
          resolveExportRange(period, now, customStart: customStart, customEnd: customEnd);
      return range?.label ?? period.label;
  }
}
