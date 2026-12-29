/// Backing up to the user's own Google Drive, and getting it back.
///
/// The one screen in the app that reaches the network. It says so, says what
/// goes up, and says what cannot be restored — a summary is not a backup, and
/// somebody will try.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/ai_export_service.dart';
import '../../data/services/ai_gateway_service.dart';
import '../../data/services/drive_backup_service.dart';
import '../shared/confirm_delete.dart';

class DriveBackupScreen extends ConsumerStatefulWidget {
  const DriveBackupScreen({super.key});

  @override
  ConsumerState<DriveBackupScreen> createState() => _DriveBackupScreenState();
}

class _DriveBackupScreenState extends ConsumerState<DriveBackupScreen> {
  DriveState _state = DriveState.signedOut;
  List<DriveBackup> _copies = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  DriveBackupService get _drive => ref.read(driveBackupServiceProvider);

  Future<void> _reload() async {
    setState(() => _loading = true);
    try {
      final state = await _drive.state();
      final copies =
          state == DriveState.ready ? await _drive.list() : <DriveBackup>[];
      if (!mounted) return;
      setState(() {
        _state = state;
        _copies = copies;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _say(_readable(error));
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String _readable(Object error) =>
      error is DriveFailure ? error.message : 'Drive could not be reached.';

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } on DriveFailure catch (failure) {
      debugPrint('CashiDrive: ${failure.message}');
      if (!failure.cancelled) _say(failure.message);
    } catch (error, stack) {
      debugPrint('CashiDrive: unexpected $error\n$stack');
      _say(_readable(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signIn() => _run(() async {
        await _drive.signIn();
        await _reload();
      });

  Future<void> _backUpNow() => _run(() async {
        final snapshot = ref.read(financialSnapshotProvider);
        final summary =
            await ref.read(aiGatewayServiceProvider).summaryFor(snapshot);
        final written = await _drive.backUp(summary: summary);
        await _reload();
        _say('Saved ${written.name} to Drive.');
      });

  Future<void> _restore(DriveBackup copy) async {
    final sure = await confirmDelete(
      context,
      title: 'Replace everything with this copy?',
      message: 'Every transaction, account, category and loan in the app is '
          'replaced by the copy saved on ${_when(copy.createdAt)}. Anything '
          'recorded since then is lost.',
      confirmLabel: 'Restore',
      permanent: true,
    );
    if (!sure) return;
    await _run(() async {
      await _drive.restore(copy);
      _say('Restored from ${copy.name}.');
    });
  }

  Future<void> _delete(DriveBackup copy) async {
    final sure = await confirmDelete(
      context,
      title: 'Delete this copy from Drive?',
      message: 'It is removed from your Google Drive. Other copies are left '
          'alone.',
      confirmLabel: 'Delete',
      permanent: true,
    );
    if (!sure) return;
    await _run(() async {
      await _drive.delete(copy);
      await _reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Google Drive backup'),
        actions: [
          if (_state == DriveState.ready)
            IconButton(
              tooltip: 'Check again',
              onPressed: _busy ? null : _reload,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
              children: [
                _explainer(theme),
                const SizedBox(height: 16),
                if (_busy) const LinearProgressIndicator(),
                ..._forState(theme),
              ],
            ),
    );
  }

  List<Widget> _forState(ThemeData theme) {
    switch (_state) {
      case DriveState.notConfigured:
        return [
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.errorContainer,
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Drive is not set up in this build. It needs a Google OAuth '
                'client id, supplied when the app is built. Nothing can be '
                'backed up or restored until then.',
              ),
            ),
          ),
        ];
      case DriveState.signedOut:
      case DriveState.needsPermission:
        return [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _state == DriveState.signedOut
                        ? 'Not connected to Drive.'
                        : 'Signed in, but Cashi Flow has not been allowed to '
                            'touch your Drive files yet.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _busy ? null : _signIn,
                    icon: const Icon(Icons.cloud_outlined),
                    label: Text(_state == DriveState.signedOut
                        ? 'Connect Google Drive'
                        : 'Allow access'),
                  ),
                ],
              ),
            ),
          ),
        ];
      case DriveState.ready:
        return _connected(theme);
    }
  }

  List<Widget> _connected(ThemeData theme) {
    final dated = _copies.where((c) => !c.isSummary).toList();
    final summary = _copies.where((c) => c.isSummary).toList();
    return [
      Card(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            ListTile(
              leading:
                  Icon(Icons.cloud_done_outlined, color: theme.colorScheme.primary),
              title: Text(_drive.account?.email ?? 'Connected'),
              subtitle: Text('Copies are kept in a "$kDriveFolderName" folder '
                  'in this account\'s Drive'),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _backUpNow,
                    icon: const Icon(Icons.backup_outlined),
                    label: const Text('Back up now'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await _drive.signOut();
                              await _reload();
                            }),
                    child: const Text('Disconnect'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 24),
      _header(theme, 'COPIES IN DRIVE', dated.length),
      if (dated.isEmpty)
        Padding(
          padding: const EdgeInsets.all(4),
          child: Text('Nothing saved yet.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.outline)),
        ),
      for (final copy in dated)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: const Icon(Icons.description_outlined),
            title: Text(_when(copy.createdAt)),
            subtitle: Text(_size(copy.bytes)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _restore(copy),
                  child: const Text('Restore'),
                ),
                IconButton(
                  tooltip: 'Delete',
                  onPressed: _busy ? null : () => _delete(copy),
                  icon: Icon(Icons.delete_outline,
                      color: theme.colorScheme.error),
                ),
              ],
            ),
          ),
        ),
      if (summary.isNotEmpty) ...[
        const SizedBox(height: 16),
        _header(theme, 'FOR AN ASSISTANT', null),
        Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            leading: Icon(Icons.auto_awesome_outlined,
                color: theme.colorScheme.tertiary),
            title: Text(summary.first.name),
            subtitle: Text(
                '${_size(summary.first.bytes)} · your figures with the secrets '
                'left out. Point an assistant at this one. It is not a backup '
                'and nothing can be restored from it'),
            isThreeLine: true,
          ),
        ),
      ],
    ];
  }

  Widget _explainer(ThemeData theme) => Card(
        margin: EdgeInsets.zero,
        color: theme.colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.cloud_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('A copy that is not on this phone',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ]),
              const SizedBox(height: 10),
              Text(
                'Two files go up, into a folder in your own Drive:\n\n'
                '· The backup. Everything, so it can be restored — which means '
                'it also holds your saved keys and the text of the payment '
                'notifications the app read.\n'
                '· The summary. The same figures with the secrets stripped out, '
                'under a name that does not change.\n\n'
                'Cashi Flow can only see the files it put there. It cannot '
                'read anything else in your Drive.',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      );

  Widget _header(ThemeData theme, String text, int? count) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          count == null ? text : '$text · $count',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.outline,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w700,
          ),
        ),
      );

  String _when(DateTime at) {
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} '
        'at ${two(local.hour)}:${two(local.minute)}';
  }

  String _size(int bytes) {
    if (bytes <= 0) return 'size unknown';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
