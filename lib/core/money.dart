/// Indian-format currency and date helpers shared by the ledger views.
library;

const List<String> kMonthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

const List<String> kShortMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Groups digits the Indian way: last three, then pairs. 1234567 -> 12,34,567.
String groupIndian(String digits) {
  if (digits.length <= 3) return digits;
  final head = digits.substring(0, digits.length - 3);
  final tail = digits.substring(digits.length - 3);
  final buf = StringBuffer();
  for (var i = 0; i < head.length; i++) {
    if (i > 0 && (head.length - i).isEven) buf.write(',');
    buf.write(head[i]);
  }
  return '$buf,$tail';
}

/// "₹12,34,567.89", with a leading minus outside the symbol for negatives.
String formatMoney(double value, {bool withPaise = true, bool signed = false}) {
  final negative = value < 0;
  final abs = value.abs();
  final text = abs.toStringAsFixed(withPaise ? 2 : 0);
  final parts = text.split('.');
  final grouped = groupIndian(parts[0]);
  final body = parts.length > 1 ? '$grouped.${parts[1]}' : grouped;
  final sign = negative ? '-' : (signed ? '+' : '');
  return '$sign₹$body';
}

/// "29 Aug 2026"
String formatDay(DateTime d) => '${d.day} ${kShortMonths[d.month - 1]} ${d.year}';

/// "August 2026"
String formatMonth(DateTime d) => '${kMonthNames[d.month - 1]} ${d.year}';

/// "3:45 PM"
String formatTime(DateTime d) {
  final h24 = d.hour;
  final h = h24 % 12 == 0 ? 12 : h24 % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${h24 < 12 ? 'AM' : 'PM'}';
}
