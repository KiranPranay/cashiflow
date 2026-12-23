import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';

import 'common.dart';
import 'large_title.dart';
import 'theme.dart';

/// How this device lets its owner prove who they are.
enum DeviceUnlock {
  /// No passcode is set: nothing to unlock with, so the lock cannot be used.
  none(''),
  passcode('Passcode'),
  faceId('Face ID'),
  touchId('Touch ID'),
  opticId('Optic ID'),
  faceUnlock('Face Unlock'),
  fingerprint('Fingerprint'),
  biometrics('Biometrics');

  const DeviceUnlock(this.label);
  final String label;

  IconData get icon => switch (this) {
    faceId || faceUnlock => Icons.face_unlock_outlined,
    touchId || fingerprint => Icons.fingerprint,
    _ => Icons.lock_outline,
  };
}

/// How an attempt to unlock ended.
enum AuthResult { success, failed, cancelled, lockedOut, unavailable }

/// The device's own owner check (Face ID, passcode…). Replace it in tests, or
/// to use a host app's own.
abstract class DeviceAuth {
  const DeviceAuth();

  Future<DeviceUnlock> available();

  /// Asks for Face ID (or Touch ID), falling back to the device passcode.
  Future<AuthResult> authenticate(String reason);
}

/// [DeviceAuth] through the local_auth plugin.
class LocalDeviceAuth extends DeviceAuth {
  LocalDeviceAuth([LocalAuthentication? auth]) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  Future<DeviceUnlock> available() async {
    try {
      if (!await _auth.isDeviceSupported()) return DeviceUnlock.none;
      final b = await _auth.getAvailableBiometrics();
      final apple = Platform.isIOS || Platform.isMacOS;
      if (b.contains(BiometricType.face)) return apple ? DeviceUnlock.faceId : DeviceUnlock.faceUnlock;
      if (b.contains(BiometricType.fingerprint)) return apple ? DeviceUnlock.touchId : DeviceUnlock.fingerprint;
      if (b.contains(BiometricType.iris)) return apple ? DeviceUnlock.opticId : DeviceUnlock.biometrics;
      if (b.isNotEmpty) return DeviceUnlock.biometrics;
      return DeviceUnlock.passcode;
    } catch (_) {
      return DeviceUnlock.none;
    }
  }

  @override
  Future<AuthResult> authenticate(String reason) async {
    try {
      // biometrics first; after failed tries iOS offers the passcode
      return await _auth.authenticate(localizedReason: reason) ? AuthResult.success : AuthResult.failed;
    } on LocalAuthException catch (e) {
      return switch (e.code) {
        LocalAuthExceptionCode.userCanceled ||
        LocalAuthExceptionCode.systemCanceled ||
        LocalAuthExceptionCode.timeout ||
        LocalAuthExceptionCode.userRequestedFallback ||
        LocalAuthExceptionCode.authInProgress ||
        LocalAuthExceptionCode.uiUnavailable => AuthResult.cancelled,
        LocalAuthExceptionCode.temporaryLockout || LocalAuthExceptionCode.biometricLockout => AuthResult.lockedOut,
        LocalAuthExceptionCode.noCredentialsSet ||
        LocalAuthExceptionCode.noBiometricsEnrolled ||
        LocalAuthExceptionCode.noBiometricHardware => AuthResult.unavailable,
        _ => AuthResult.failed,
      };
    } catch (_) {
      return AuthResult.failed;
    }
  }
}

/// Where the lock's setting is kept. It belongs to this device, not to the
/// ledger: it is not in backups, and restoring one does not change it.
abstract class AppLockStore {
  const AppLockStore();
  Future<String?> read();
  Future<void> write(String json);
}

/// The setting in a small file next to the ledger.
class FileAppLockStore extends AppLockStore {
  FileAppLockStore([this._file]);
  File? _file;

  Future<File> _f() async {
    if (_file != null) return _file!;
    final dir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    return _file = File('${dir.path}${sep}card_ledger${sep}app-lock.json');
  }

  @override
  Future<String?> read() async {
    final f = await _f();
    return await f.exists() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String json) async {
    final f = await _f();
    await f.parent.create(recursive: true);
    await f.writeAsString(json, flush: true);
  }
}

class MemoryAppLockStore extends AppLockStore {
  MemoryAppLockStore([this.data]);
  String? data;
  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String json) async => data = json;
}

/// The optional lock: asks for Face ID (or the passcode) when the app opens,
/// and again when it comes back after [lockAfter] away. While the app is in
/// the background, or the app switcher shows it, its screen is covered.
///
/// Put an [AppLockGate] at the top of the app (MaterialApp.builder);
/// [CardLedgerApp] does. Settings shows the switch when a gate is present.
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock({DeviceAuth? auth, AppLockStore? store, DateTime Function()? clock})
    : auth = auth ?? LocalDeviceAuth(),
      store = store ?? FileAppLockStore(),
      _clock = clock ?? DateTime.now;

  final DeviceAuth auth;
  final AppLockStore store;
  final DateTime Function() _clock;

  /// The choices for [lockAfter].
  static const lockAfterChoices = [Duration.zero, Duration(minutes: 1), Duration(minutes: 5), Duration(minutes: 15)];

  bool _started = false;
  bool _disposed = false;
  bool _ready = false;
  bool _enabled = false;
  bool _locked = false;
  bool _busy = false;
  bool _covered = false;
  bool _promptOnResume = false;
  Duration _after = const Duration(minutes: 1);
  DeviceUnlock _unlock = DeviceUnlock.none;
  String _note = '';
  DateTime? _leftAt;

  /// The setting has been read; until then the app stays covered.
  bool get ready => _ready;
  bool get enabled => _enabled;

  /// The lock screen is up.
  bool get locked => _locked;

  /// Face ID (or the passcode) is being asked for.
  bool get busy => _busy;

  /// The app is in the background or the app switcher: its screen is hidden.
  bool get covered => _covered;
  Duration get lockAfter => _after;

  /// What this device unlocks with (known after [start]).
  DeviceUnlock get unlockWith => _unlock;

  /// Why the last unlock did not work ('' when there is nothing to say).
  String get note => _note;

  /// Reads the setting and starts watching the app come and go. The gate
  /// calls this; calling it again does nothing.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    try {
      final raw = await store.read();
      final j = raw == null ? null : jsonDecode(raw);
      if (j is Map) {
        _enabled = j['on'] == true;
        final s = j['afterSec'];
        if (s is int && s >= 0) _after = Duration(seconds: s);
      }
    } catch (_) {
      // an unreadable setting leaves the lock off rather than shutting the owner out
    }
    _locked = _enabled;
    _ready = true;
    _notify();
    unawaited(refreshDevice());
    if (_locked) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(unlock());
      } else {
        // Face ID can only be asked for once the app is in front
        _promptOnResume = true;
      }
    }
  }

  /// Looks again at what the device can unlock with.
  Future<DeviceUnlock> refreshDevice() async {
    final k = await auth.available();
    if (k != _unlock) {
      _unlock = k;
      _notify();
    }
    return k;
  }

  /// Asks for Face ID (or the passcode); true once unlocked.
  Future<bool> unlock() async {
    if (!_locked) return true;
    if (_busy) return false;
    _busy = true;
    _note = '';
    _notify();
    final r = await auth.authenticate('Unlock Card Ledger');
    _busy = false;
    switch (r) {
      case AuthResult.success:
        _locked = false;
      case AuthResult.unavailable:
        // the device no longer has a passcode: there is nothing to check against
        _locked = false;
      case AuthResult.lockedOut:
        _note = 'Too many attempts. Lock and unlock your ${_device()} with its passcode, then try again.';
      case AuthResult.failed:
        _note = 'Not recognised. Try again.';
      case AuthResult.cancelled:
        break;
    }
    _notify();
    return !_locked;
  }

  /// Turns the lock on or off, once the owner has proved it is them. Returns
  /// why nothing changed ('' when they cancelled), or null when it changed.
  Future<String?> setEnabled(bool on) async {
    if (on == _enabled) return null;
    final kind = await refreshDevice();
    if (on && kind == DeviceUnlock.none) return 'Set a passcode on this ${_device()} first, then turn the lock on.';
    _busy = true;
    _notify();
    final r = await auth.authenticate(on ? 'Turn on the lock for Card Ledger' : 'Turn off the lock for Card Ledger');
    _busy = false;
    if (r == AuthResult.success || (!on && r == AuthResult.unavailable)) {
      _enabled = on;
      _locked = false;
      _notify();
      await _save();
      return null;
    }
    _notify();
    return switch (r) {
      AuthResult.cancelled => '',
      AuthResult.lockedOut => 'Too many attempts — the lock was not changed.',
      AuthResult.unavailable => 'Set a passcode on this ${_device()} first, then turn the lock on.',
      _ => 'Not recognised — the lock was not changed.',
    };
  }

  Future<void> setLockAfter(Duration d) async {
    if (d == _after) return;
    _after = d;
    _notify();
    await _save();
  }

  /// Locks now (when the lock is on).
  void lockNow() {
    if (!_enabled || _locked) return;
    _locked = true;
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_enabled) {
      if (_covered) {
        _covered = false;
        _notify();
      }
      return;
    }
    switch (state) {
      case AppLifecycleState.inactive:
        // the app switcher's snapshot is taken after this: hide the ledger
        // (but not for our own Face ID prompt, which also makes the app inactive)
        if (!_busy && !_covered) {
          _covered = true;
          _notify();
        }
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _leftAt ??= _clock();
        if (!_covered) {
          _covered = true;
          _notify();
        }
      case AppLifecycleState.resumed:
        final left = _leftAt;
        _leftAt = null;
        var changed = _covered;
        _covered = false;
        if (!_locked && left != null && !_clock().difference(left).isNegative && _clock().difference(left) >= _after) {
          _locked = true;
          changed = true;
        }
        if (changed) _notify();
        if (_locked && (left != null || _promptOnResume)) {
          _promptOnResume = false;
          unawaited(unlock());
        }
        unawaited(refreshDevice());
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _save() async {
    try {
      await store.write(jsonEncode({'on': _enabled, 'afterSec': _after.inSeconds}));
    } catch (_) {}
  }

  String _device() => Platform.isIOS ? 'iPhone' : 'device';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_started) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Makes the [AppLock] reachable from Settings.
class AppLockScope extends InheritedNotifier<AppLock> {
  const AppLockScope({super.key, required AppLock lock, required super.child}) : super(notifier: lock);

  static AppLock? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppLockScope>()?.notifier;
}

/// Covers [child] (the whole app) with the lock screen while [lock] is
/// locked, and with a plain cover while the app is in the background.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.lock, required this.child});
  final AppLock lock;
  final Widget child;
  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> {
  @override
  void initState() {
    super.initState();
    widget.lock.start();
  }

  @override
  Widget build(BuildContext context) {
    final lock = widget.lock;
    return AppLockScope(
      lock: lock,
      child: ListenableBuilder(
        listenable: lock,
        builder: (context, child) {
          final hide = !lock.ready || lock.locked;
          return Stack(
            fit: StackFit.expand,
            children: [
              // the app keeps running underneath, unseen, unheard and untouchable
              TickerMode(
                enabled: !hide,
                child: ExcludeSemantics(
                  excluding: hide,
                  child: IgnorePointer(ignoring: hide, child: child),
                ),
              ),
              // covers appear at once (the app switcher may be taking its
              // snapshot) and fade away
              AnimatedSwitcher(
                duration: Duration.zero,
                reverseDuration: const Duration(milliseconds: 220),
                child: lock.ready && lock.locked
                    ? _LockScreen(key: const ValueKey('lock'), lock: lock)
                    : !lock.ready || lock.covered
                    ? const _Cover(key: ValueKey('cover'))
                    : const SizedBox.shrink(key: ValueKey('open')),
              ),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _AppMark extends StatelessWidget {
  const _AppMark();
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(18),
    child: Image.asset(
      'packages/card_ledger/assets/brand/app_icon.png',
      width: 76,
      height: 76,
      errorBuilder: (_, _, _) => Container(
        width: 76,
        height: 76,
        color: Theme.of(context).colorScheme.primary,
        child: Icon(Icons.credit_card, size: 40, color: Theme.of(context).colorScheme.onPrimary),
      ),
    ),
  );
}

/// What the app switcher shows while the lock is on.
class _Cover extends StatelessWidget {
  const _Cover({super.key});
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: const Center(child: _AppMark()),
  );
}

class _LockScreen extends StatefulWidget {
  const _LockScreen({super.key, required this.lock});
  final AppLock lock;
  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  @override
  void initState() {
    super.initState();
    // a keyboard left open would otherwise sit on top of the lock screen
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final lock = widget.lock;
    final pal = LedgerPalette.of(context);
    final how = lock.unlockWith;
    final label = how == DeviceUnlock.none ? 'Unlock' : 'Unlock with ${how.label}';
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            children: [
              const Spacer(flex: 3),
              const _AppMark(),
              const SizedBox(height: 22),
              Semantics(
                header: true,
                child: const Text(
                  'Card Ledger is locked',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                how == DeviceUnlock.none || how == DeviceUnlock.passcode
                    ? 'Unlock to see your cards.'
                    : 'Unlock with ${how.label} or your passcode to see your cards.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, color: pal.muted),
              ),
              const Spacer(flex: 4),
              if (lock.note.isNotEmpty) ...[
                Text(
                  lock.note,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: pal.badInk, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 14),
              ],
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  onPressed: lock.busy ? null : lock.unlock,
                  icon: Icon(how.icon),
                  label: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}

/// The lock's settings, for the Settings screen: nothing when no
/// [AppLockGate] is above.
class AppLockSettings extends StatelessWidget {
  const AppLockSettings({super.key});

  static String afterLabel(Duration d) => d == Duration.zero
      ? 'Immediately'
      : d.inMinutes == 1
      ? 'After 1 minute'
      : 'After ${d.inMinutes} minutes';

  @override
  Widget build(BuildContext context) {
    final lock = AppLockScope.maybeOf(context);
    if (lock == null) return const SizedBox.shrink();
    final pal = LedgerPalette.of(context);
    final how = lock.unlockWith;
    final name = switch (how) {
      DeviceUnlock.none || DeviceUnlock.passcode => 'App lock',
      _ => '${how.label} lock',
    };
    final can = how != DeviceUnlock.none || lock.enabled;
    final children = <Widget>[
      SwitchListTile.adaptive(
        secondary: Icon(how.icon),
        title: Text(name),
        subtitle: Text(
          !can
              ? 'Set a passcode on this device to use the lock.'
              : lock.enabled
              ? 'Card Ledger asks for ${how == DeviceUnlock.none || how == DeviceUnlock.passcode ? 'your passcode' : '${how.label} (or your passcode)'} when it opens.'
              : 'Ask for ${how == DeviceUnlock.passcode ? 'your passcode' : how.label} when Card Ledger opens. Hides the app in the app switcher too.',
        ),
        value: lock.enabled,
        onChanged: !can || lock.busy
            ? null
            : (on) async {
                final why = await lock.setEnabled(on);
                if (why != null && why.isNotEmpty && context.mounted) toast(context, why);
              },
      ),
      if (lock.enabled)
        ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: const Text('Require unlock'),
          subtitle: Text(
            lock.lockAfter == Duration.zero
                ? 'Every time you come back to the app'
                : 'When you come back after ${lock.lockAfter.inMinutes == 1 ? 'a minute' : '${lock.lockAfter.inMinutes} minutes'} or more',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(afterLabel(lock.lockAfter), style: TextStyle(color: pal.muted)),
              const Icon(Icons.chevron_right),
            ],
          ),
          onTap: () => _pickAfter(context, lock),
        ),
    ];
    return Card(
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) const Divider(indent: 56), children[i]],
        ],
      ),
    );
  }

  Future<void> _pickAfter(BuildContext context, AppLock lock) async {
    Duration? picked;
    if (LargeTitlePage.isApple(context)) {
      picked = await showCupertinoModalPopup<Duration>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: const Text('Require unlock'),
          message: const Text('How long Card Ledger can be away before it asks again. It always asks when it is opened afresh.'),
          actions: [
            for (final d in AppLock.lockAfterChoices)
              CupertinoActionSheetAction(
                isDefaultAction: d == lock.lockAfter,
                onPressed: () => Navigator.pop(ctx, d),
                child: Text(afterLabel(d)),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ),
      );
    } else {
      picked = await showDialog<Duration>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Require unlock'),
          children: [
            for (final d in AppLock.lockAfterChoices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, d),
                child: Row(
                  children: [
                    Expanded(child: Text(afterLabel(d))),
                    if (d == lock.lockAfter) const Icon(Icons.check, size: 20),
                  ],
                ),
              ),
          ],
        ),
      );
    }
    if (picked != null) await lock.setLockAfter(picked);
  }
}
