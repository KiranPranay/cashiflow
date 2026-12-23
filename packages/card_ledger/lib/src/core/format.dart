/// Indian-rupee and date formatting, matching the web app's `fmt`, `fmtShort`,
/// `fmtApprox` and `fmtDate` exactly (en-IN grouping, U+2212 minus sign).
library;

const List<String> kMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const List<String> kMonthsLong = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
  'September', 'October', 'November', 'December',
];

/// The true minus sign the web app prints in front of negative amounts.
const String kMinus = '−';

/// Groups an integer string the Indian way: 12,34,567.
String groupIndian(String digits) {
  if (digits.length <= 3) return digits;
  final last3 = digits.substring(digits.length - 3);
  var rest = digits.substring(0, digits.length - 3);
  final parts = <String>[];
  while (rest.length > 2) {
    parts.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) parts.insert(0, rest);
  return '${parts.join(',')},$last3';
}

/// A non-negative number with en-IN grouping and exactly [decimals] places.
String _grouped(double v, int decimals) {
  final s = v.toStringAsFixed(decimals);
  final dot = s.indexOf('.');
  final whole = dot < 0 ? s : s.substring(0, dot);
  final frac = dot < 0 ? '' : s.substring(dot);
  return groupIndian(whole) + frac;
}

/// Number with en-IN grouping and no decimals ("1,23,456").
String nfmt(num? n) {
  final x = (n ?? 0).toDouble();
  final r = x.isFinite ? x.round() : 0;
  return '${r < 0 ? '-' : ''}${groupIndian(r.abs().toString())}';
}

/// ₹18,432.50 — paise shown whenever they are material, dropped when zero.
String fmtInr(num? n) {
  final x = (n ?? 0).toDouble();
  final v = x.isFinite ? x.abs() : 0.0;
  final hasPaise = ((v * 100).round() % 100) != 0;
  return '${x < 0 ? '$kMinus₹' : '₹'}${_grouped(hasPaise ? v : v.roundToDouble(), hasPaise ? 2 : 0)}';
}

String _trimFixed(double v, int digits) => v.toStringAsFixed(digits);

/// Compact form for chart axes only — never for a payable amount.
String fmtShort(num? n) {
  final x = (n ?? 0).toDouble();
  final a = x.abs();
  final sign = x < 0 ? kMinus : '';
  if (a >= 1e5) return '$sign₹${_trimFixed(a / 1e5, a % 1e5 != 0 ? 1 : 0)}L';
  if (a >= 1000) return '$sign₹${_trimFixed(a / 1000, a % 1000 != 0 ? 1 : 0)}k';
  return '$sign₹${_grouped(a.roundToDouble(), 0)}';
}

/// ₹1.77L / ₹45k — for progress labels only.
String fmtApprox(num? n) {
  final x = (n ?? 0).toDouble();
  final a = x.abs();
  final sign = x < 0 ? kMinus : '';
  if (a >= 1e5) {
    final s = (a / 1e5).toStringAsFixed(a % 1e5 < 1000 ? 0 : 2);
    return '$sign₹${s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s}L';
  }
  if (a >= 1000) {
    final s = (a / 1000).toStringAsFixed(a % 1000 < 100 ? 0 : 1);
    return '$sign₹${s.replaceFirst(RegExp(r'\.0$'), '')}k';
  }
  return fmtInr(x);
}

/// "2.5%" — two decimals at most, trailing ".00" dropped.
String fmtPct(double v) {
  final s = ((v * 100).round() / 100).toStringAsFixed(2);
  return '${s.endsWith('.00') ? s.substring(0, s.length - 3) : s}%';
}

String _p2(int n) => n.toString().padLeft(2, '0');

/// Local calendar date as `yyyy-mm-dd`.
String isoOf(DateTime d) => '${d.year}-${_p2(d.month)}-${_p2(d.day)}';

/// Parses `yyyy-mm-dd` as a local date (null when malformed).
DateTime? parseIso(String? iso) {
  if (iso == null || iso.length < 10) return null;
  final y = int.tryParse(iso.substring(0, 4));
  final m = int.tryParse(iso.substring(5, 7));
  final d = int.tryParse(iso.substring(8, 10));
  if (y == null || m == null || d == null) return null;
  return DateTime(y, m, d);
}

/// "24 Dec ’25".
String fmtDate(String? iso) {
  if (iso == null || iso.length < 10) return '';
  final m = int.tryParse(iso.substring(5, 7)) ?? 1;
  return '${iso.substring(8, 10)} ${kMonths[(m - 1).clamp(0, 11)]} ’${iso.substring(2, 4)}';
}

/// `yyyy-mm` of an ISO date.
String monthKey(String iso) => iso.length >= 7 ? iso.substring(0, 7) : iso;

/// "Dec 2025".
String monthLabel(String mk) {
  final parts = mk.split('-');
  if (parts.length < 2) return mk;
  final m = int.tryParse(parts[1]) ?? 1;
  return '${kMonths[(m - 1).clamp(0, 11)]} ${parts[0]}';
}

/// "December 2025".
String monthLabelLong(String mk) {
  final parts = mk.split('-');
  if (parts.length < 2) return mk;
  final m = int.tryParse(parts[1]) ?? 1;
  return '${kMonthsLong[(m - 1).clamp(0, 11)]} ${parts[0]}';
}

/// Moves a `yyyy-mm` key by [delta] months.
String shiftMonth(String mk, int delta) {
  final parts = mk.split('-');
  var y = int.parse(parts[0]);
  var m = int.parse(parts[1]) + delta;
  while (m < 1) {
    m += 12;
    y--;
  }
  while (m > 12) {
    m -= 12;
    y++;
  }
  return '$y-${_p2(m)}';
}

/// Moves an ISO date by [n] days.
String shiftDays(String iso, int n) {
  final d = parseIso(iso)!;
  return isoOf(DateTime(d.year, d.month, d.day + n));
}

/// Whole days from [today] to [iso] (negative = in the past).
int daysBetween(String today, String iso) {
  final a = parseIso(today), b = parseIso(iso);
  if (a == null || b == null) return 0;
  return DateTime.utc(b.year, b.month, b.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;
}

/// "In 3 days", "Due today", "2 days overdue".
String relWhen(int n) {
  if (n < 0) return n == -1 ? '1 day overdue' : '${-n} days overdue';
  if (n == 0) return 'Due today';
  if (n == 1) return 'Tomorrow';
  return 'In $n days';
}

String plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : (many ?? '${one}s')}';
