import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/format.dart';
import '../data/ledger_controller.dart';
import '../data/ledger_storage.dart';
import '../statements/statement_sync.dart';
import '../statements/webview_engine.dart';
import 'common.dart';
import 'pdf_upload.dart';
import 'scope.dart';
import 'theme.dart';

/// Runs a sync (or a re-read of [only]) and reports the outcome in a toast.
Future<void> runStatementSync(BuildContext context, {Set<String>? only}) async {
  final c = CardLedgerScope.read(context);
  if (!c.hasSyncConnection) {
    toast(context, 'Add your Gmail connection first');
    pushLedgerPage(context, const StatementsPage());
    return;
  }
  if (c.syncing) {
    toast(context, 'A statement sync is already running');
    return;
  }
  // progress shows in the bar across the top of the app; only the outcome is a toast
  final messenger = ScaffoldMessenger.maybeOf(context);
  final r = await c.syncStatements(only: only);
  if (r.ok) HapticFeedback.lightImpact(); // a tap in the hand when it is done
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(content: Text(r.headline), duration: const Duration(seconds: 5)));
}

/// What pulling a page down does: read new statements from Gmail (the iOS
/// gesture for "check for new"). Null — no pull to refresh — without a Gmail
/// connection.
Future<void> Function()? syncOnPull(BuildContext context) {
  final c = CardLedgerScope.of(context);
  if (!c.hasSyncConnection) return null;
  return () async {
    HapticFeedback.selectionClick();
    await runStatementSync(context);
  };
}

/// "Last synced 2 hours ago".
String syncedAgo(DateTime? when, DateTime now) {
  if (when == null) return 'Never synced';
  final d = now.difference(when);
  if (d.inMinutes < 1) return 'Synced just now';
  if (d.inMinutes < 60) return 'Synced ${plural(d.inMinutes, 'minute')} ago';
  if (d.inHours < 24) return 'Synced ${plural(d.inHours, 'hour')} ago';
  return 'Synced ${plural(d.inDays, 'day')} ago';
}

/// Keeps the statement engine's (invisible) WebView in the widget tree while
/// it exists — iOS can throttle a web view that is not on screen.
class StatementEngineHost extends StatelessWidget {
  const StatementEngineHost({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<WebViewController?>(
    valueListenable: WebViewStatementEngine.active,
    builder: (context, c, _) => c == null
        ? const SizedBox.shrink()
        : Positioned(
            left: 0,
            top: 0,
            width: 2,
            height: 2,
            child: IgnorePointer(
              child: Opacity(opacity: 0.01, child: WebViewWidget(controller: c)),
            ),
          ),
  );
}

/// A sync button that shows progress while a sync runs.
class SyncStatementsButton extends StatelessWidget {
  const SyncStatementsButton({super.key, this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final c = CardLedgerScope.of(context);
    if (compact) {
      return IconButton(
        tooltip: c.syncing ? 'Syncing statements…' : 'Sync statements',
        onPressed: c.syncing ? null : () => runStatementSync(context),
        icon: c.syncing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.sync),
      );
    }
    return FilledButton.icon(
      onPressed: c.syncing ? null : () => runStatementSync(context),
      icon: c.syncing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.sync),
      label: Text(c.syncing ? 'Syncing…' : 'Sync statements'),
    );
  }
}

/// Everything about reading statements: connections, passwords, sync.
class StatementsPage extends StatelessWidget {
  const StatementsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final c = CardLedgerScope.of(context);
    final pal = LedgerPalette.of(context);
    final cs = Theme.of(context).colorScheme;
    final accounts = c.syncAccounts;
    final banks = c.statementBanks;
    final report = c.lastSyncReport;

    Widget group(List<Widget> children) => Card(
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) const Divider(indent: 16), children[i]],
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Statement sync')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
        children: [
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Your banks’ monthly statement PDFs are read from Gmail through a small script in your own Google account, '
                  'then decrypted and read on this phone. Passwords never leave it.',
                  style: TextStyle(color: pal.muted, fontSize: 13),
                ),
                const SizedBox(height: 12),
                const Align(alignment: Alignment.centerLeft, child: SyncStatementsButton()),
                const SizedBox(height: 8),
                Hint(c.syncing ? c.syncProgress : syncedAgo(c.lastSync, c.now)),
                if (!c.syncing && report != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: report.ok ? pal.goodWash : (report.failed ? pal.badWash : pal.warnWash),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${report.ok
                          ? '✓'
                          : report.failed
                          ? '⚠'
                          : '🔑'} ${report.summary}',
                      style: TextStyle(fontSize: 13, color: report.ok ? pal.goodInk : (report.failed ? pal.badInk : pal.warnInk)),
                    ),
                  ),
                ],
                if (!c.syncing && c.lastUploadMessage.isNotEmpty) ...[const SizedBox(height: 8), Hint(c.lastUploadMessage)],
              ],
            ),
          ),
          SectionHeader(
            'Gmail connections',
            trailing: TextButton.icon(
              onPressed: () => editSyncAccount(context, null),
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            ),
          ),
          if (accounts.isEmpty)
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('No connection yet', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  const Hint(
                    'Restore a backup from the Card Ledger web app to bring its connections across, or add one: '
                    'deploy gmail-sync/Code.gs as a web app in your Google account (see SETUP.md in the web app), then paste its /exec URL and your TOKEN here.',
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => editSyncAccount(context, null),
                    icon: const Icon(Icons.add_link),
                    label: const Text('Add a Gmail connection'),
                  ),
                ],
              ),
            )
          else
            group([
              for (var i = 0; i < accounts.length; i++)
                ListTile(
                  leading: const Icon(Icons.mark_email_read_outlined),
                  title: Text(accounts[i].displayName(i)),
                  subtitle: Text(shortScriptUrl(accounts[i].url), maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => editSyncAccount(context, i),
                ),
            ]),
          SectionHeader(
            'Statement PDF passwords',
            trailing: TextButton.icon(
              onPressed: () => editStatementPassword(context, null),
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            ),
          ),
          if (banks.isEmpty)
            const Panel(
              child: Hint(
                'No banks yet. Sync once and the banks found in your inbox appear here — or tap Add to save a bank’s password now.',
              ),
            )
          else
            group([for (final b in banks) _PasswordRow(bank: b)]),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Hint(
              'Banks print the password formula in the statement email (e.g. first 4 letters of your name in capitals + DDMM of birth). '
              'Tap a bank to change its password. Bank changed it? Keep the old one and add the new after a comma (OLDpass, NEWpass) — '
              'each statement is opened with whichever works, so older statements still read.',
            ),
          ),
          const SectionHeader('Options'),
          group([
            ListTile(
              leading: const Icon(Icons.event_outlined),
              title: const Text('Read statements from'),
              subtitle: const Text('Older statement emails are ignored'),
              trailing: DropdownButton<String>(
                value: c.stmtSinceMonth,
                underline: const SizedBox.shrink(),
                items: [for (final m in _sinceOptions(c)) DropdownMenuItem(value: m, child: Text(monthLabel(m)))],
                onChanged: c.syncing ? null : (m) => m == null ? null : c.setStmtSinceMonth(m),
              ),
            ),
            if (c.storage?.userCanBrowse ?? true)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: const Text('PDFs in the app’s folder'),
                subtitle: const Text('Statements saved to Files → On My iPhone → Card Ledger'),
                trailing: const Icon(Icons.chevron_right),
                onTap: c.syncing ? null : () => pushLedgerPage(context, const StatementPdfFilesPage()),
              ),
            ListTile(
              leading: const Icon(Icons.bug_report_outlined),
              title: const Text('Save extracted text (debug)'),
              subtitle: Text(
                c.statementDebug.isEmpty
                    ? 'Available after a sync — for reporting a statement that reads wrong'
                    : 'Text of ${plural(c.statementDebug.length, 'statement')} read this session',
              ),
              enabled: c.statementDebug.isNotEmpty,
              onTap: () async {
                try {
                  final where = await c.exportStatementDebug();
                  if (context.mounted) toast(context, 'Saved ${where.split(RegExp(r'[\\/]')).last} next to your exports');
                } catch (e) {
                  if (context.mounted) toast(context, 'Could not save it: $e');
                }
              },
            ),
          ]),
          const SizedBox(height: 8),
          Hint('The extracted text can hold card numbers and amounts — share it only with someone you trust.', color: cs.onSurfaceVariant),
        ],
      ),
    );
  }

  static List<String> _sinceOptions(CardLedgerController c) {
    final out = <String>[];
    var mk = c.today.substring(0, 7);
    for (var i = 0; i < 15; i++) {
      out.add(mk);
      mk = shiftMonth(mk, -1);
    }
    if (!out.contains(c.stmtSinceMonth)) out.add(c.stmtSinceMonth);
    out.sort();
    return out.reversed.toList();
  }
}

/// "script.google.com/…/exec" — enough to recognise a deployment.
String shortScriptUrl(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || u.host.isEmpty) return url;
  final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
  final id = segs.length >= 3 ? segs[segs.length - 2] : '';
  final shortId = id.length > 10 ? '${id.substring(0, 6)}…${id.substring(id.length - 4)}' : id;
  return '${u.host}${shortId.isNotEmpty ? '/…/$shortId' : ''}/${segs.isNotEmpty ? segs.last : ''}';
}

Future<void> editSyncAccount(BuildContext context, int? index) async {
  final c = CardLedgerScope.read(context);
  final acc = index == null ? null : c.syncAccounts[index];
  final label = TextEditingController(text: acc?.label ?? '');
  final url = TextEditingController(text: acc?.url ?? '');
  final token = TextEditingController(text: acc?.token ?? '');
  var show = false;
  String? error;
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(index == null ? 'Add a Gmail connection' : 'Gmail connection'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: label,
                decoration: const InputDecoration(labelText: 'Label (optional)', hintText: 'e.g. Personal Gmail'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Web app URL', hintText: 'https://script.google.com/macros/s/…/exec'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: token,
                obscureText: !show,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'TOKEN',
                  helperText: 'The TOKEN at the top of your Code.gs',
                  suffixIcon: IconButton(
                    tooltip: show ? 'Hide' : 'Show',
                    icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => set(() => show = !show),
                  ),
                ),
              ),
              if (error != null) ...[const SizedBox(height: 10), Text(error!, style: TextStyle(color: LedgerPalette.of(ctx).badInk))],
            ],
          ),
        ),
        actions: [
          if (index != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'remove'),
              child: Text('Remove', style: TextStyle(color: LedgerPalette.of(ctx).badInk)),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final u = Uri.tryParse(url.text.trim());
              if (u == null || u.scheme != 'https' || u.host.isEmpty) {
                return set(() => error = 'Paste the web app’s https:// URL (it ends in /exec).');
              }
              if (token.text.trim().isEmpty) return set(() => error = 'Enter the TOKEN from your Code.gs.');
              Navigator.pop(ctx, 'save');
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (result == 'save') {
    c.saveSyncAccount(index: index, label: label.text, url: url.text, token: token.text);
    if (context.mounted) toast(context, 'Connection saved');
  } else if (result == 'remove' && index != null && context.mounted) {
    final ok = await confirm(
      context,
      title: 'Remove this connection?',
      message:
          'Statements already read stay. Nothing is changed in your Google account — the script keeps running there until you delete it.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (ok) c.removeSyncAccount(index);
  }
}

/// One bank's password: saved, missing, or saved but no longer opening its
/// statements (the bank changed it).
class _PasswordRow extends StatelessWidget {
  const _PasswordRow({required this.bank});
  final String bank;
  @override
  Widget build(BuildContext context) {
    final c = CardLedgerScope.of(context);
    final pal = LedgerPalette.of(context);
    final saved = c.stmtPassword(bank).trim();
    final count = saved.isEmpty ? 0 : saved.split(',').where((p) => p.trim().isNotEmpty).length;
    final failing = c.banksWithFailingPassword.contains(bank);
    final (String sub, String chip, Tone tone) = saved.isEmpty
        ? ('Missing — its statements cannot be opened', 'Missing', Tone.warn)
        : failing
        ? ('Did not open the latest statement — the bank may have changed it. Tap to update.', 'Not working', Tone.bad)
        : (count > 1 ? 'Saved · $count passwords, tried in turn' : 'Saved on this phone · tap to change', 'Saved', Tone.good);
    return ListTile(
      leading: Icon(
        Icons.key_outlined,
        color: saved.isEmpty
            ? pal.warnInk
            : failing
            ? pal.badInk
            : null,
      ),
      title: Text(bank),
      subtitle: Text(sub),
      trailing: StatusChip(chip, tone: tone),
      onTap: () => editStatementPassword(context, bank),
    );
  }
}

/// Bank names as the Gmail sync and the PDF reader name them.
const _knownBanks = ['ICICI', 'Axis', 'HDFC', 'SBI Card', 'Yes Bank', 'IndusInd', 'IDFC First', 'BOB', 'OneCard'];

/// Change a bank's PDF password, or (bank null) add one for a new bank.
Future<void> editStatementPassword(BuildContext context, String? bank) async {
  final c = CardLedgerScope.read(context);
  final adding = bank == null;
  final bankCtl = TextEditingController(text: bank ?? '');
  final ctl = TextEditingController(text: adding ? '' : c.stmtPassword(bank));
  final existing = c.statementBanks;
  var show = false;
  String? error;
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(adding ? 'Add a bank’s PDF password' : '$bank PDF password'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (adding) ...[
                TextField(
                  controller: bankCtl,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Bank', hintText: 'e.g. ICICI'),
                  onChanged: (_) => set(() => error = null),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final b in _knownBanks.where((b) => !existing.contains(b)))
                      ActionChip(label: Text(b), onPressed: () => set(() => bankCtl.text = b)),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: ctl,
                autofocus: !adding,
                obscureText: !show,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Password',
                  helperText: 'Bank changed it? OLDpass, NEWpass',
                  suffixIcon: IconButton(
                    tooltip: show ? 'Hide' : 'Show',
                    icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => set(() => show = !show),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Hint(
                'Each statement is opened with whichever password works, so keep the old one while you still have older statements to re-read. '
                'Stored only on this phone (and in your backups).',
              ),
              if (error != null) ...[const SizedBox(height: 8), Text(error!, style: TextStyle(color: LedgerPalette.of(ctx).badInk))],
            ],
          ),
        ),
        actions: [
          if (!adding && c.stmtPassword(bank).trim().isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'remove'),
              child: Text('Remove', style: TextStyle(color: LedgerPalette.of(ctx).badInk)),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (adding && bankCtl.text.trim().isEmpty) return set(() => error = 'Name the bank.');
              if (ctl.text.trim().isEmpty) return set(() => error = 'Enter the password.');
              Navigator.pop(ctx, 'save');
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  final name = adding ? _canonicalBank(bankCtl.text, existing) : bank;
  if (result == 'save') {
    c.setStmtPassword(name, ctl.text);
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text('$name password saved'),
        action: c.hasSyncConnection && !c.syncing ? SnackBarAction(label: 'Sync now', onPressed: () => runStatementSync(context)) : null,
      ),
    );
  } else if (result == 'remove') {
    final ok = await confirm(
      context,
      title: 'Remove the $name password?',
      message: 'Its locked statements can no longer be opened until you enter it again. Statements already read stay.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (ok) c.removeStmtPassword(name);
  }
}

/// "icici" → "ICICI": a typed name that matches a known bank (ignoring case)
/// takes that bank's spelling, so the sync finds the password.
String _canonicalBank(String typed, List<String> existing) {
  final t = typed.trim();
  for (final b in [...existing, ..._knownBanks]) {
    if (b.toLowerCase() == t.toLowerCase()) return b;
  }
  return t;
}

/// Statement PDFs the user put in the app's folder in Files.
class StatementPdfFilesPage extends StatefulWidget {
  const StatementPdfFilesPage({super.key});
  @override
  State<StatementPdfFilesPage> createState() => _StatementPdfFilesPageState();
}

class _StatementPdfFilesPageState extends State<StatementPdfFilesPage> {
  late Future<List<BackupFile>> files = CardLedgerScope.read(context).listStatementPdfs();

  @override
  Widget build(BuildContext context) {
    final c = CardLedgerScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('PDFs in the app’s folder')),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => files = c.listStatementPdfs());
          await files;
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            Hint(
              'Save the statement PDF into ${c.storage?.backupLocationHint ?? 'this app’s folder in Files'} '
              '(Files → Share → Save to Files, or AirDrop), then pull down to refresh. '
              'A locked PDF opens with the bank passwords saved under Statement sync.',
            ),
            if (c.syncing) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Hint(c.syncProgress),
            ],
            if (!c.syncing && c.lastUploadMessage.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(c.lastUploadMessage, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
            const SectionHeader('PDFs'),
            FutureBuilder<List<BackupFile>>(
              future: files,
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator.adaptive()),
                  );
                }
                final list = snap.data ?? const [];
                if (list.isEmpty) return const EmptyNote('No PDFs in the app’s folder yet.', icon: Icons.picture_as_pdf_outlined);
                return Card(
                  child: Column(
                    children: [
                      for (final f in list)
                        ListTile(
                          leading: const Icon(Icons.picture_as_pdf_outlined),
                          title: Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${fmtDayHeading(isoOf(f.modified))} · ${(f.bytes / 1024).toStringAsFixed(0)} KB'),
                          enabled: !c.syncing,
                          onTap: () async {
                            final bytes = await c.storage!.readBytes(f.path);
                            if (context.mounted) await readPickedStatement(context, f.name, base64Encode(bytes));
                          },
                        ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Things about statements that need the user's attention, for the Overview.
List<({String text, String action})> statementAlerts(CardLedgerController c) {
  final out = <({String text, String action})>[];
  final failing = c.banksWithFailingPassword;
  if (failing.isNotEmpty) {
    out.add((
      text: 'The saved PDF password for ${failing.join(', ')} did not open the latest statement — the bank may have changed it.',
      action: 'Update password',
    ));
  }
  final missing = c.banksMissingPassword;
  if (missing.isNotEmpty) {
    out.add((
      text: 'PDF password needed for ${missing.join(', ')} — their statements cannot be opened until it is entered.',
      action: 'Enter passwords',
    ));
  }
  final r = c.lastSyncReport;
  if (r != null && r.failed) {
    out.add((text: 'The last sync could not read ${plural(r.errors.length, 'statement')}.', action: 'See details'));
  }
  if (!c.hasSyncConnection) {
    out.add((text: 'No Gmail connection — statements can only be read from Files or a web-app backup.', action: 'Set up'));
  }
  return out;
}

/// Report a re-read for a card or statement in a toast (used by menus).
Future<void> rereadAndReport(BuildContext context, Future<SyncReport> Function() run) async {
  final c = CardLedgerScope.read(context);
  if (!c.hasSyncConnection) {
    toast(context, 'Add your Gmail connection first');
    return;
  }
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  final r = await run();
  messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(content: Text(r.noConnection ?? r.headline), duration: const Duration(seconds: 5)));
}
