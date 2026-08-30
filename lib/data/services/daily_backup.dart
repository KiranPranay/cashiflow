/// The automatic daily copy of the user's data.
///
/// The copy itself is taken natively: it is a file copy of the Hive boxes, made
/// while the phone is idle, and it never opens the database. See DailyBackup.kt
/// for why that matters. This is only the app's window onto it.
library;

import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('com.weberq.cashiflow/upi');

/// One day's saved copy.
class BackupSnapshot {
  /// Folder name, `yyyy-MM-dd`, which is also the day it was taken.
  final String day;

  const BackupSnapshot(this.day);

  DateTime? get date => DateTime.tryParse(day);
}

/// What is on disk and when it was last written.
class BackupStatus {
  final DateTime? lastBackup;
  final List<BackupSnapshot> snapshots;

  /// Where the copies live, so Settings can tell the user where to look.
  final String location;

  const BackupStatus({
    this.lastBackup,
    this.snapshots = const [],
    this.location = '',
  });

  bool get hasAny => snapshots.isNotEmpty;

  /// True when today's copy has already been taken.
  bool get isCurrent {
    final last = lastBackup;
    if (last == null) return false;
    final now = DateTime.now();
    return last.year == now.year && last.month == now.month && last.day == now.day;
  }
}

class DailyBackup {
  /// Reads what is saved. Never throws; an unreachable platform reads as empty.
  static Future<BackupStatus> status() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('backupStatus');
      if (raw == null) return const BackupStatus();
      final millis = (raw['lastBackupAt'] as num?)?.toInt() ?? 0;
      return BackupStatus(
        lastBackup:
            millis > 0 ? DateTime.fromMillisecondsSinceEpoch(millis) : null,
        snapshots: [
          for (final d in (raw['days'] as List? ?? const []))
            BackupSnapshot(d.toString())
        ],
        location: (raw['location'] ?? '').toString(),
      );
    } catch (_) {
      return const BackupStatus();
    }
  }

  /// Takes a copy right now.
  static Future<bool> backupNow() async {
    try {
      return await _channel.invokeMethod<bool>('backupNow') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Puts a saved copy back. The app must be restarted afterwards: Hive has the
  /// old boxes open and mapped, so the replaced files are not picked up until
  /// it opens them again.
  static Future<bool> restore(String day) async {
    try {
      return await _channel.invokeMethod<bool>('restoreBackup', {'day': day}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
