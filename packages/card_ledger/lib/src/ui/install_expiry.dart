import 'package:flutter/material.dart';

import '../core/format.dart';
import 'common.dart';
import 'theme.dart';

/// How long before the install runs out the Overview starts to warn.
const installWarning = Duration(days: 2);

/// When this install of the app runs out, for the widgets below. Only
/// [CardLedgerApp] provides it: a host app's signing is the host's business.
class InstallExpiryScope extends InheritedWidget {
  const InstallExpiryScope({super.key, required this.expires, required this.now, required super.child});

  /// Null when it is not known, or the install does not run out.
  final DateTime? expires;

  /// The time the app was last opened or came back to the front.
  final DateTime now;

  static InstallExpiryScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<InstallExpiryScope>();

  @override
  bool updateShouldNotify(InstallExpiryScope old) => old.expires != expires || old.now != now;
}

/// "9:40 AM", or "09:40" on a phone set to 24-hour time.
String _time(BuildContext context, DateTime d) => MaterialLocalizations.of(
  context,
).formatTimeOfDay(TimeOfDay.fromDateTime(d), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

/// "Sat, 26 Dec", with the year only when it is months away.
String _day(DateTime now, DateTime d) {
  final full = fmtDayHeading(isoOf(d));
  return _daysTo(now, d) > 60 ? full : full.substring(0, full.lastIndexOf(' '));
}

/// Calendar days from [now] to [d]: 0 is today, 1 is tomorrow.
int _daysTo(DateTime now, DateTime d) => DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;

/// On the Overview, from two days before the install runs out.
class InstallExpiryAlert extends StatelessWidget {
  const InstallExpiryAlert({super.key});

  @override
  Widget build(BuildContext context) {
    final s = InstallExpiryScope.maybeOf(context);
    final expires = s?.expires?.toLocal();
    if (s == null || expires == null) return const SizedBox.shrink();
    final now = s.now.toLocal();
    final left = expires.difference(now);
    if (left > installWarning) return const SizedBox.shrink();

    final pal = LedgerPalette.of(context);
    final over = left <= Duration.zero;
    final urgent = left <= const Duration(days: 1);
    final ink = urgent ? pal.badInk : pal.warnInk;
    final day = switch (_daysTo(now, expires)) {
      0 => 'today',
      1 => 'tomorrow',
      _ => 'on ${_day(now, expires)}',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: urgent ? pal.badWash : pal.warnWash, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.event_busy_outlined, color: ink, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    over ? 'This install of Card Ledger has run out' : 'Card Ledger stops opening $day at ${_time(context, expires)}',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${over ? 'Reinstall it from your computer' : 'Reinstall it from your computer before then'}. '
                    'Install over the app without deleting it, and your data stays.',
                    style: TextStyle(fontSize: 13, color: ink),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// In Settings: until when this install works.
class InstallExpiryTile extends StatelessWidget {
  const InstallExpiryTile({super.key});

  @override
  Widget build(BuildContext context) {
    final s = InstallExpiryScope.maybeOf(context);
    final expires = s?.expires?.toLocal();
    if (s == null || expires == null) return const SizedBox.shrink();
    final now = s.now.toLocal();
    final left = expires.difference(now);
    final days = _daysTo(now, expires);
    final soon = left <= installWarning;
    final pal = LedgerPalette.of(context);
    final when = left <= Duration.zero
        ? 'Run out'
        : days == 0
        ? 'Runs out today'
        : days == 1
        ? 'Runs out tomorrow'
        : '$days days left';
    return Card(
      child: ListTile(
        leading: Icon(soon ? Icons.event_busy_outlined : Icons.event_available_outlined, color: soon ? pal.warnInk : null),
        title: Text('Works until ${_day(now, expires)}, ${_time(context, expires)}'),
        subtitle: Text('$when. Reinstall from your computer to renew it. Your data stays if you install over the app.'),
      ),
    );
  }
}
