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

  /// Name of the folder the user chose for copies that outlive an uninstall,
  /// or empty when they have not chosen one.
  final String folderName;

  /// Whether a folder is on record at all, writable or not.
  final bool folderChosen;

  /// Whether that folder can still be written to.
  ///
  /// Separate from [folderChosen] because the two came apart in practice: the
  /// app keeps the folder's address itself, while permission to write there is
  /// held by the system and can be withdrawn without the app hearing about it.
  /// When that happens the address still reads back perfectly well, so the only
  /// honest answer to "are copies going there?" needs this as well.
  final bool folderWritable;

  const BackupStatus({
    this.lastBackup,
    this.snapshots = const [],
    this.location = '',
    this.folderName = '',
    this.folderChosen = false,
    this.folderWritable = false,
  });

  /// A folder that is both set and still writable — the only case in which a
  /// copy actually reaches it.
  bool get hasDurableFolder => folderName.isNotEmpty && folderWritable;

  /// A folder is on record but cannot be written to. Worth saying out loud:
  /// nothing is reaching it, and the user chose it precisely so that something
  /// would survive losing this phone.
  bool get folderUnreachable => folderChosen && !folderWritable;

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
        folderName: (raw['folderName'] ?? '').toString(),
        folderChosen: raw['folderChosen'] == true,
        folderWritable: raw['folderWritable'] == true,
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

  /// Asks the user for a folder to keep copies in. Returns its name, or null
  /// if they backed out.
  ///
  /// A copy in the app's own storage goes with an uninstall; one in a folder
  /// the user picked does not. The permission is taken persistably so the daily
  /// job can still write there after a reboot.
  static Future<String?> pickFolder() async {
    try {
      return await _channel.invokeMethod<String>('pickBackupFolder');
    } catch (_) {
      return null;
    }
  }

  /// Stops copying to the chosen folder and gives up access to it.
  static Future<void> clearFolder() async {
    try {
      await _channel.invokeMethod('clearBackupFolder');
    } catch (_) {}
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
