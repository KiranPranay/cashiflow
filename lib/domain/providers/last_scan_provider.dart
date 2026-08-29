import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key holding the epoch millis of the last successful sync.
const String kLastScanPrefKey = 'last_scan_epoch';

/// Exposes the last time the notification sync ran successfully.
///
/// Seeded from SharedPreferences on creation and updated live by
/// [NotificationService] (which persists the value and pushes it here via its
/// onScanTimestampUpdated callback).
class LastScanNotifier extends StateNotifier<DateTime?> {
  LastScanNotifier() : super(null) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(kLastScanPrefKey);
    if (ms != null) state = DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Update the in-memory value (persistence is handled by the service).
  void set(DateTime time) => state = time;
}

final lastScanProvider =
    StateNotifierProvider<LastScanNotifier, DateTime?>((ref) => LastScanNotifier());

/// Emits every 30s so relative-time labels ("2 min ago") stay current without
/// any manual refresh. Watchers use it only to trigger a rebuild.
final clockTickProvider = StreamProvider<DateTime>(
  (ref) => Stream.periodic(const Duration(seconds: 30), (_) => DateTime.now()),
);
