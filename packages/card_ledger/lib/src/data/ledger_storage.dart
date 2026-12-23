import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// A backup (or any JSON file) the user can restore from.
class BackupFile {
  const BackupFile({required this.name, required this.path, required this.modified, required this.bytes});
  final String name;
  final String path;
  final DateTime modified;
  final int bytes;
}

/// Where the ledger lives. Swap in your own (e.g. an encrypted store, or a
/// host app's database) by implementing this and passing it to
/// `CardLedgerController(storage: …)`.
abstract class LedgerStorage {
  /// The stored ledger JSON, or null when there is none yet.
  Future<String?> read();

  /// Replaces the stored ledger. Must be atomic: a crash mid-write may never
  /// leave a half-written ledger behind.
  Future<void> write(String json);

  /// Keeps an unreadable stored value aside instead of overwriting it.
  Future<void> keepRecovery(String raw);

  /// Saves a backup file; returns where it went (shown to the user).
  Future<String> writeBackup(String fileName, String json);

  /// Backups and other JSON files available to restore from, newest first.
  Future<List<BackupFile>> listBackups();

  Future<String> readFile(String path);

  /// Files with this extension (e.g. `.pdf`) the user put where they can reach
  /// them (Files → On My iPhone → the app), newest first.
  Future<List<BackupFile>> listUserFiles(String extension) async => const [];

  Future<Uint8List> readBytes(String path);

  /// Saves an export (CSV); returns where it went.
  Future<String> writeExport(String fileName, String content);

  /// Removes automatic backups beyond the newest [keep].
  Future<void> pruneAutoBackups(int keep) async {}

  /// A short description of where backups are, for the UI.
  String get backupLocationHint;

  /// The user can open the backups folder in another app and put files in it
  /// (Files on iPhone). Not on Android, where an app's folder is private.
  bool get userCanBrowse => true;
}

/// Files on the device.
///
/// * The ledger itself goes in [dataDir] (Application Support on iOS — not
///   visible in the Files app, so it cannot be deleted by accident).
/// * Backups and exports go in [userDir] (the app's Documents folder). With
///   `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` in the host
///   app's Info.plist, that folder shows up in Files → On My iPhone, which is
///   how a web-app backup gets onto the phone and how phone backups get off it.
class FileLedgerStorage extends LedgerStorage {
  FileLedgerStorage({
    required this.dataDir,
    required this.userDir,
    this.locationHint = 'Files → On My iPhone → this app',
    bool? userCanBrowse,
  }) : userCanBrowse = userCanBrowse ?? !Platform.isAndroid;

  /// Default folders for the platform, via path_provider.
  static Future<FileLedgerStorage> standard({String folder = 'Card Ledger'}) async {
    final support = await getApplicationSupportDirectory();
    final docs = await getApplicationDocumentsDirectory();
    return FileLedgerStorage(
      dataDir: Directory('${support.path}${Platform.pathSeparator}card_ledger'),
      userDir: Directory('${docs.path}${Platform.pathSeparator}$folder'),
    );
  }

  final Directory dataDir;
  final Directory userDir;
  final String locationHint;

  @override
  final bool userCanBrowse;

  static const _ledgerName = 'card-ledger.v1.json';
  String _p(Directory d, String name) => '${d.path}${Platform.pathSeparator}$name';
  Directory get _backupDir => Directory(_p(userDir, 'Backups'));
  Directory get _exportDir => Directory(_p(userDir, 'Exports'));

  @override
  String get backupLocationHint => userCanBrowse
      ? '$locationHint → ${userDir.uri.pathSegments.where((s) => s.isNotEmpty).last}'
      : 'Inside this app, and removed if you uninstall it';

  @override
  Future<String?> read() async {
    final f = File(_p(dataDir, _ledgerName));
    if (!await f.exists()) return null;
    return f.readAsString();
  }

  Future<void> _atomicWrite(File f, String content) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> write(String json) => _atomicWrite(File(_p(dataDir, _ledgerName)), json);

  @override
  Future<void> keepRecovery(String raw) => _atomicWrite(File(_p(dataDir, 'card-ledger.v1.recovery.json')), raw);

  @override
  Future<String> writeBackup(String fileName, String json) async {
    final f = File(_p(_backupDir, fileName));
    await _atomicWrite(f, json);
    return f.path;
  }

  @override
  Future<String> writeExport(String fileName, String content) async {
    final f = File(_p(_exportDir, fileName));
    await _atomicWrite(f, content);
    return f.path;
  }

  @override
  Future<List<BackupFile>> listBackups() async {
    final out = <BackupFile>[];
    final seen = <String>{};
    // the Backups folder, the app folder itself, and the top of Documents —
    // wherever a person is likely to drop a web-app backup in the Files app
    for (final dir in [_backupDir, userDir, userDir.parent]) {
      if (!await dir.exists()) continue;
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File || !e.path.toLowerCase().endsWith('.json')) continue;
        if (!seen.add(e.absolute.path)) continue;
        final st = await e.stat();
        out.add(BackupFile(name: e.uri.pathSegments.last, path: e.path, modified: st.modified, bytes: st.size));
      }
    }
    out.sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  @override
  Future<String> readFile(String path) => File(path).readAsString();

  @override
  Future<Uint8List> readBytes(String path) => File(path).readAsBytes();

  @override
  Future<List<BackupFile>> listUserFiles(String extension) async {
    final ext = extension.toLowerCase();
    final out = <BackupFile>[];
    final seen = <String>{};
    for (final dir in [userDir, userDir.parent, _exportDir]) {
      if (!await dir.exists()) continue;
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File || !e.path.toLowerCase().endsWith(ext)) continue;
        if (!seen.add(e.absolute.path)) continue;
        final st = await e.stat();
        out.add(BackupFile(name: e.uri.pathSegments.last, path: e.path, modified: st.modified, bytes: st.size));
      }
    }
    out.sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  @override
  Future<void> pruneAutoBackups(int keep) async {
    if (!await _backupDir.exists()) return;
    final autos = <File>[];
    await for (final e in _backupDir.list()) {
      if (e is File && e.uri.pathSegments.last.startsWith('card-ledger-autobackup-')) autos.add(e);
    }
    autos.sort((a, b) => b.path.compareTo(a.path)); // names sort by time
    for (final f in autos.skip(keep)) {
      try {
        await f.delete();
      } catch (_) {}
    }
  }
}

/// Keeps everything in memory — for tests, previews and demos.
class MemoryLedgerStorage extends LedgerStorage {
  MemoryLedgerStorage([this.data]);
  String? data;

  @override
  bool userCanBrowse = true;
  final Map<String, String> files = {};
  String? recovery;

  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String json) async => data = json;
  @override
  Future<void> keepRecovery(String raw) async => recovery = raw;
  @override
  Future<String> writeBackup(String fileName, String json) async {
    files['Backups/$fileName'] = json;
    return 'Backups/$fileName';
  }

  @override
  Future<String> writeExport(String fileName, String content) async {
    files['Exports/$fileName'] = content;
    return 'Exports/$fileName';
  }

  @override
  Future<List<BackupFile>> listBackups() async => [
        for (final e in files.entries.where((e) => e.key.endsWith('.json')))
          BackupFile(name: e.key.split('/').last, path: e.key, modified: DateTime.now(), bytes: e.value.length),
      ];
  @override
  Future<String> readFile(String path) async => files[path] ?? '';

  /// Binary files (e.g. PDFs) by path, for tests.
  final Map<String, Uint8List> binaries = {};

  @override
  Future<Uint8List> readBytes(String path) async => binaries[path] ?? Uint8List(0);

  @override
  Future<List<BackupFile>> listUserFiles(String extension) async => [
        for (final e in binaries.entries.where((e) => e.key.toLowerCase().endsWith(extension.toLowerCase())))
          BackupFile(name: e.key.split('/').last, path: e.key, modified: DateTime.now(), bytes: e.value.length),
      ];
  @override
  String get backupLocationHint => 'memory';
}
