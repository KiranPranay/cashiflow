import 'format.dart';

/// One row parsed from a paste (Excel / CSV).
class ImportRow {
  const ImportRow({required this.date, required this.amount, required this.desc, this.cashback = 0});
  final String date;
  final double amount;
  final String desc;
  final double cashback;
}

class ImportResult {
  const ImportResult(this.good, this.bad);
  final List<ImportRow> good;

  /// Lines that could not be read.
  final List<String> bad;
  double get total => good.fold(0, (a, r) => a + r.amount);
}

String? _iso(String y, Object mo, Object d) {
  final m = mo is int ? mo : int.tryParse('$mo') ?? 0;
  final day = d is int ? d : int.tryParse('$d') ?? 0;
  if (m < 1 || m > 12 || day < 1 || day > 31) return null;
  return '$y-${m.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
}

int _monthIndex(String name) {
  final k = name.length >= 3 ? name.substring(0, 3).toLowerCase() : name.toLowerCase();
  return kMonths.indexWhere((x) => x.toLowerCase() == k) + 1;
}

/// Reads `2025-12-24`, `24/12/2025`, `24/12/25`, `11-Dec`, `11 Dec 25`,
/// `Dec 11, 2025`. Day-first, as Indian statements write it.
String? parseLooseDate(String raw, int fallbackYear) {
  final s = raw.trim();
  RegExpMatch? m;
  if ((m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(s)) != null) {
    return _iso(m!.group(1)!, m.group(2)!, m.group(3)!);
  }
  if ((m = RegExp(r'^(\d{1,2})[\/\-.](\d{1,2})[\/\-.](\d{4})$').firstMatch(s)) != null) {
    return _iso(m!.group(3)!, m.group(2)!, m.group(1)!);
  }
  if ((m = RegExp(r'^(\d{1,2})[\/\-.](\d{1,2})[\/\-.](\d{2})$').firstMatch(s)) != null) {
    return _iso('20${m!.group(3)}', m.group(2)!, m.group(1)!);
  }
  if ((m = RegExp(r'^(\d{1,2})[ \-\/]([A-Za-z]{3,9})[ \-\/]?(\d{2,4})?$').firstMatch(s)) != null) {
    final mo = _monthIndex(m!.group(2)!);
    if (mo == 0) return null;
    final yRaw = m.group(3);
    final y = yRaw == null ? '$fallbackYear' : (yRaw.length == 2 ? '20$yRaw' : yRaw);
    return _iso(y, mo, m.group(1)!);
  }
  if ((m = RegExp(r'^([A-Za-z]{3,9})[ \-\/](\d{1,2})[ ,\-\/]+(\d{2,4})?$').firstMatch(s)) != null) {
    final mo = _monthIndex(m!.group(1)!);
    if (mo == 0) return null;
    final yRaw = m.group(3);
    final y = yRaw == null ? '$fallbackYear' : (yRaw.length == 2 ? '20$yRaw' : yRaw);
    return _iso(y, mo, m.group(2)!);
  }
  return null;
}

/// "₹1,068.00" → 1068; "(500)" → -500; unreadable → null.
double? parseAmount(String s) {
  var t = s.replaceAll(RegExp(r'[₹,\s]'), '');
  final paren = RegExp(r'^\((.*)\)$').firstMatch(t);
  if (paren != null) t = '-${paren.group(1)}';
  final m = RegExp(r'^[+-]?(\d+\.?\d*|\.\d+)').firstMatch(t);
  if (m == null) return null;
  return double.tryParse(m.group(0)!);
}

/// Rows of `Date ⇥ Amount ⇥ Description [⇥ Cashback]`, tab- or comma-separated.
ImportResult parsePaste(String text, int year) {
  final lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty);
  final good = <ImportRow>[], bad = <String>[];
  for (final line in lines) {
    final tabbed = line.contains('\t');
    final parts = tabbed ? line.split('\t') : line.split(',');
    final cells = <String>[];
    for (var i = 0; i < parts.length; i++) {
      final p = parts[i].trim();
      if (p.isNotEmpty || i < 3) cells.add(p);
    }
    if (cells.length < 2) {
      bad.add(line);
      continue;
    }
    final date = parseLooseDate(cells[0], year);
    var amount = parseAmount(cells[1]);
    var descStart = 2;
    // "1,068.00" split on its comma: join the numeric neighbours back up
    if (date != null && amount != null && !tabbed && cells.length > 2 && RegExp(r'^\d{3}(\.\d+)?$').hasMatch(cells[2])) {
      final joined = parseAmount(cells[1] + cells[2]);
      if (joined != null) {
        amount = joined;
        descStart = 3;
      }
    }
    if (date == null || amount == null) {
      bad.add(line);
      continue;
    }
    final rest = cells.sublist(descStart);
    var cashback = 0.0;
    if (rest.length > 1) {
      final last = parseAmount(rest.last);
      if (last != null) {
        cashback = last;
        rest.removeLast();
      }
    }
    good.add(ImportRow(date: date, amount: amount, desc: rest.join(' ').trim(), cashback: cashback));
  }
  return ImportResult(good, bad);
}
