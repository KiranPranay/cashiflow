/// Backup and restore through the user's own Google Drive.
///
/// This is the one part of Cashi Flow that reaches the network, and it exists
/// only because a copy that lives on the same phone as the original is not
/// really a backup. Everything else in the app — the figures, the screening,
/// the gateway other apps read — stays on the device.
///
/// Three things are deliberate about how it is scoped:
///
///  * **`drive.file` only.** The app can see the files it created and nothing
///    else in the user's Drive. It cannot read their documents, their photos or
///    anyone else's backups. It is also a non-sensitive scope, which means
///    publishing does not depend on a Google security assessment.
///  * **Their Drive, their account.** Nothing is hardcoded here. Whichever
///    account the user picks at the prompt is the account the copies live in,
///    and signing out leaves them there.
///  * **The same bytes as a local backup.** The payload comes from
///    [BackupService.buildBackupPayload], so a copy restored from Drive and one
///    restored from a file are the same copy.
library;

import 'dart:async';
import 'dart:convert';

import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'backup_service.dart';

/// The Web OAuth client id, supplied at build time.
///
/// Passed in rather than written down:
///
///     flutter build apk --dart-define=GOOGLE_SERVER_CLIENT_ID=...apps.googleusercontent.com
///
/// A client id is not a secret — it is published in every app that uses one —
/// but it is configuration, it differs between whoever builds this, and the
/// repository is not the place for it. Empty means Drive has not been set up,
/// and the app says so rather than failing at the sign-in prompt.
const String kDriveServerClientId =
    String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');

/// The folder copies are kept in, at the top of the user's Drive.
const String kDriveFolderName = 'Cashi Flow';

/// The assistant-readable summary, under a name that does not change.
///
/// Updated in place rather than added to, so a link to it, or an assistant
/// pointed at it, keeps working. A dated file would need re-pointing every day.
const String kDriveSummaryName = 'cashi-flow-summary.json';

const String kDriveBackupPrefix = 'cashi-flow-backup-';

/// How many dated copies are kept in Drive before the oldest is dropped.
const int kDriveKeep = 10;

/// What the Settings screen needs to know, without caring how it was found out.
enum DriveState {
  /// No client id was built in. Nothing can be done until there is one.
  notConfigured,

  /// Configured, but nobody has signed in.
  signedOut,

  /// Signed in, but the user has not granted access to their Drive files.
  needsPermission,

  /// Ready.
  ready,
}

/// One copy sitting in Drive.
@immutable
class DriveBackup {
  const DriveBackup({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.bytes,
  });

  final String id;
  final String name;
  final DateTime createdAt;
  final int bytes;

  /// True for the single rolling summary, which is not a restorable copy.
  bool get isSummary => name == kDriveSummaryName;
}

/// Raised when Drive refuses, so the screen can say what happened in English.
class DriveFailure implements Exception {
  const DriveFailure(this.message, {this.cancelled = false});

  final String message;

  /// The user closed the prompt. Not a fault, and not worth an error colour.
  final bool cancelled;

  @override
  String toString() => message;
}

class DriveBackupService {
  DriveBackupService(this._backups);

  final BackupService _backups;

  /// Only the one scope, and it is the narrow one.
  static const List<String> scopes = <String>[drive.DriveApi.driveFileScope];

  Future<void>? _initialising;
  GoogleSignInAccount? _account;
  String? _folderId;

  bool get isConfigured => kDriveServerClientId.isNotEmpty;

  GoogleSignInAccount? get account => _account;

  /// Runs the one-time set-up. Safe to await from anywhere, any number of times.
  Future<void> _ensureInitialised() {
    // initialize() may be called exactly once for the life of the process, so
    // the future is kept rather than the call repeated.
    return _initialising ??= GoogleSignIn.instance.initialize(
      serverClientId: kDriveServerClientId,
    );
  }

  /// Signs in again without a prompt, if the user already did once.
  ///
  /// Returns null when there is nobody to sign in silently, which is the
  /// ordinary case on a fresh install and is not an error.
  Future<GoogleSignInAccount?> restoreSession() async {
    if (!isConfigured) return null;
    try {
      await _ensureInitialised();
      _account = await GoogleSignIn.instance.attemptLightweightAuthentication();
      return _account;
    } on GoogleSignInException catch (error) {
      debugPrint('Drive: could not resume the last session: $error');
      return null;
    }
  }

  /// Asks the user to pick an account, then to allow access to their files.
  ///
  /// Two prompts, because they are two different questions: who you are, and
  /// what this app may touch. Call it from a tap.
  Future<GoogleSignInAccount> signIn() async {
    if (!isConfigured) {
      throw const DriveFailure(
          'Drive has not been set up in this build of the app.');
    }
    await _ensureInitialised();
    debugPrint('CashiDrive: initialised with '
        'serverClientId=${kDriveServerClientId.isEmpty ? "(none)" : "set"}');
    try {
      _account = await GoogleSignIn.instance.authenticate(scopeHint: scopes);
      // Deliberately not the address. Whether an account came back is the
      // whole diagnostic; which account it was is on the screen already, and
      // a log line outlives the screen.
      debugPrint('CashiDrive: authenticated (${_account == null ? "no" : "an"} '
          'account came back)');
      await _authorize();
      return _account!;
    } on GoogleSignInException catch (error) {
      throw _translate(error);
    } catch (error, stack) {
      debugPrint('CashiDrive: sign-in threw $error\n$stack');
      rethrow;
    }
  }

  /// Forgets the account on this phone. The copies stay in their Drive.
  Future<void> signOut() async {
    if (!isConfigured) return;
    await _ensureInitialised();
    await GoogleSignIn.instance.signOut();
    _account = null;
    _folderId = null;
  }

  /// Signs out and withdraws the permission entirely.
  Future<void> disconnect() async {
    if (!isConfigured) return;
    await _ensureInitialised();
    await GoogleSignIn.instance.disconnect();
    _account = null;
    _folderId = null;
  }

  Future<DriveState> state() async {
    if (!isConfigured) return DriveState.notConfigured;
    final user = _account ?? await restoreSession();
    if (user == null) return DriveState.signedOut;
    final granted =
        await user.authorizationClient.authorizationForScopes(scopes);
    return granted == null ? DriveState.needsPermission : DriveState.ready;
  }

  Future<GoogleSignInClientAuthorization> _authorize() async {
    final user = _account;
    if (user == null) {
      throw const DriveFailure('Sign in to Google first.');
    }
    final existing =
        await user.authorizationClient.authorizationForScopes(scopes);
    if (existing != null) {
      debugPrint('CashiDrive: already authorised for $scopes');
      return existing;
    }
    debugPrint('CashiDrive: asking for $scopes');
    try {
      final granted = await user.authorizationClient.authorizeScopes(scopes);
      debugPrint('CashiDrive: authorised');
      return granted;
    } on GoogleSignInException catch (error) {
      throw _translate(error);
    } catch (error, stack) {
      // Anything that is not a GoogleSignInException still has to be legible:
      // a platform exception here reads as "login failed" and says nothing.
      debugPrint('CashiDrive: authorisation threw $error\n$stack');
      rethrow;
    }
  }

  Future<drive.DriveApi> _api() async {
    final authorization = await _authorize();
    return drive.DriveApi(authorization.authClient(scopes: scopes));
  }

  /// Finds the app's folder, making it the first time.
  Future<String> _folder(drive.DriveApi api) async {
    final known = _folderId;
    if (known != null) return known;

    final found = await api.files.list(
      q: "name = '$kDriveFolderName' and "
          "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      $fields: 'files(id)',
      spaces: 'drive',
    );
    final existing = found.files;
    if (existing != null && existing.isNotEmpty) {
      return _folderId = existing.first.id!;
    }

    final made = await api.files.create(
      drive.File()
        ..name = kDriveFolderName
        ..mimeType = 'application/vnd.google-apps.folder',
      $fields: 'id',
    );
    return _folderId = made.id!;
  }

  /// Sends a copy up, and refreshes the summary beside it.
  ///
  /// [summary] is the masked export — the file an assistant is pointed at. It
  /// is optional because a backup is still a backup without one.
  Future<DriveBackup> backUp({Map<String, dynamic>? summary}) async {
    final api = await _api();
    final folder = await _folder(api);
    final now = DateTime.now();

    final uploaded = await _put(
      api,
      folder,
      '$kDriveBackupPrefix${_stamp(now)}.json',
      _backups.buildBackupPayload(),
    );

    debugPrint('CashiDrive: uploaded ${uploaded.name} '
        '(${uploaded.bytes} bytes, id=${uploaded.id})');

    if (summary != null) {
      final written =
          await _put(api, folder, kDriveSummaryName, summary, replaceInPlace: true);
      debugPrint('CashiDrive: refreshed ${written.name} '
          '(${written.bytes} bytes, id=${written.id})');
    }

    await _prune(api, folder);
    return uploaded;
  }

  /// Uploads [body], replacing a file of the same name when asked to.
  Future<DriveBackup> _put(
    drive.DriveApi api,
    String folder,
    String name,
    Map<String, dynamic> body, {
    bool replaceInPlace = false,
  }) async {
    final bytes = utf8.encode(jsonEncode(body));
    final media = drive.Media(
      Stream<List<int>>.value(bytes),
      bytes.length,
      contentType: 'application/json',
    );

    if (replaceInPlace) {
      final existing = await api.files.list(
        q: "name = '$name' and '$folder' in parents and trashed = false",
        $fields: 'files(id)',
        spaces: 'drive',
      );
      final first = existing.files;
      if (first != null && first.isNotEmpty) {
        final updated = await api.files.update(
          drive.File(),
          first.first.id!,
          uploadMedia: media,
          $fields: 'id,name,createdTime,size',
        );
        return _entry(updated, fallbackBytes: bytes.length);
      }
    }

    final created = await api.files.create(
      drive.File()
        ..name = name
        ..parents = <String>[folder],
      uploadMedia: media,
      $fields: 'id,name,createdTime,size',
    );
    return _entry(created, fallbackBytes: bytes.length);
  }

  /// Every copy in the folder, newest first.
  Future<List<DriveBackup>> list() async {
    final api = await _api();
    final folder = await _folder(api);
    final found = await api.files.list(
      q: "'$folder' in parents and trashed = false",
      orderBy: 'createdTime desc',
      $fields: 'files(id,name,createdTime,size)',
      spaces: 'drive',
      pageSize: 100,
    );
    return [for (final file in found.files ?? const <drive.File>[]) _entry(file)];
  }

  /// Brings a copy back down and puts it in place.
  ///
  /// The payload is parsed and checked before a single box is cleared, by the
  /// same code that restores from a file. A damaged download leaves the data
  /// on the phone untouched.
  Future<void> restore(DriveBackup backup) async {
    if (backup.isSummary) {
      throw const DriveFailure(
          'That is the summary, not a backup. Nothing can be restored from it.');
    }
    final api = await _api();
    final media = await api.files.get(
      backup.id,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final buffer = <int>[];
    await for (final chunk in media.stream) {
      buffer.addAll(chunk);
    }
    final payload = jsonDecode(utf8.decode(buffer));
    if (payload is! Map<String, dynamic>) {
      throw const DriveFailure('That file is not a Cashi Flow backup.');
    }
    await _backups.applyBackupPayload(payload);
  }

  Future<void> delete(DriveBackup backup) async {
    final api = await _api();
    await api.files.delete(backup.id);
  }

  /// Drops the oldest dated copies past [kDriveKeep]. The summary is not one.
  Future<void> _prune(drive.DriveApi api, String folder) async {
    final all = await list();
    final dated = all.where((f) => !f.isSummary).toList();
    if (dated.length <= kDriveKeep) return;
    for (final old in dated.sublist(kDriveKeep)) {
      try {
        await api.files.delete(old.id);
      } catch (error) {
        // One that will not delete is not a reason to fail a backup that has
        // already been written.
        debugPrint('Drive: could not drop ${old.name}: $error');
      }
    }
  }

  DriveBackup _entry(drive.File file, {int fallbackBytes = 0}) => DriveBackup(
        id: file.id ?? '',
        name: file.name ?? '(unnamed)',
        createdAt: file.createdTime ?? DateTime.now(),
        bytes: int.tryParse(file.size ?? '') ?? fallbackBytes,
      );

  /// `2026-12-29T15-30-00`, which sorts and survives a file system.
  String _stamp(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)}'
        'T${two(at.hour)}-${two(at.minute)}-${two(at.second)}';
  }

  DriveFailure _translate(GoogleSignInException error) {
    // Logged in full before it is turned into something a person can read.
    // The readable version deliberately drops the detail; when sign-in fails
    // on a real phone that detail is the only thing that says why.
    debugPrint('CashiDrive: sign-in failed. code=${error.code} '
        'description=${error.description} details=${error.details}');
    switch (error.code) {
      case GoogleSignInExceptionCode.canceled:
        // Not every "cancelled" is a person closing a dialog. Google reports
        // an account that needs re-authentication as a cancellation too, with
        // the real cause only in the description — and a silent failure is the
        // worst thing to show someone who just tapped a button. Anything
        // carrying a reason is reported as one.
        final reason = error.description;
        if (reason == null || reason.isEmpty) {
          return const DriveFailure('Cancelled.', cancelled: true);
        }
        if (reason.contains('reauth')) {
          return const DriveFailure(
              'Google needs you to sign in to that account again. Open the '
              'Google app or your phone settings, sign in there, then try '
              'this once more.');
        }
        return DriveFailure('Google stopped the sign-in: $reason');
      case GoogleSignInExceptionCode.interrupted:
      case GoogleSignInExceptionCode.uiUnavailable:
        return const DriveFailure(
            'Google could not show the sign-in prompt. Try again.');
      case GoogleSignInExceptionCode.clientConfigurationError:
        return const DriveFailure(
            'This build is not registered with Google. Check the OAuth client '
            'id and the signing certificate.');
      case GoogleSignInExceptionCode.providerConfigurationError:
        return const DriveFailure(
            'Google Play services could not be reached on this phone.');
      case GoogleSignInExceptionCode.userMismatch:
        return const DriveFailure('That was a different account. Try again.');
      case GoogleSignInExceptionCode.unknownError:
        return DriveFailure('Google refused: ${error.description ?? error.code}');
    }
  }
}

final driveBackupServiceProvider = Provider<DriveBackupService>(
  (ref) => DriveBackupService(ref.read(backupServiceProvider)),
);
