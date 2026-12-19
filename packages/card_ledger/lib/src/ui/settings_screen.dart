import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/format.dart';
import '../core/json_util.dart';
import '../core/ledger_state.dart';
import '../core/models.dart';
import '../core/paste_import.dart';
import '../data/host_files.dart';
import '../data/ledger_controller.dart';
import '../data/ledger_storage.dart';
import 'app_lock.dart';
import 'common.dart';
import 'install_expiry.dart';
import 'people.dart';
import 'scope.dart';
import 'large_title.dart';
import 'statements_screen.dart';
import 'theme.dart';

/// "Backup saved: name", with Share when the host app offers it.
void _toastSaved(BuildContext context, String what, String path) {
  final share = CardLedgerScope.read(context).files.share;
  toast(context, '$what: ${path.split(RegExp(r'[\\/]')).last}', undo: share == null ? null : () => share(path), undoLabel: 'Share');
}

/// Backup, restore, import, export, categories, people, erase.
class LedgerSettingsScreen extends StatelessWidget {
  const LedgerSettingsScreen({super.key, this.showAppearance = true});

  /// Theme choice only applies to the standalone app; hosts can hide it.
  final bool showAppearance;

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final pal = LedgerPalette.of(context);
    final last = ctl.lastBackup;
    final days = last == null ? null : DateTime.now().difference(last).inDays;
    final hasData = v.s.txns.isNotEmpty || v.s.cards.isNotEmpty;
    final warn = last == null ? hasData : days! >= 30;

    Widget tile(IconData icon, String title, String? sub, VoidCallback? onTap, {Color? color}) => ListTile(
      leading: Icon(icon, color: color),
      title: Text(
        title,
        style: TextStyle(color: color, fontWeight: FontWeight.w500),
      ),
      subtitle: sub == null ? null : Text(sub),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );

    Widget group(List<Widget> children) => Card(
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) const Divider(indent: 56), children[i]],
        ],
      ),
    );

    return LargeTitlePage(
      title: 'Settings',
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
          sliver: SliverList.list(
            children: [
              const SectionHeader('Backup'),
              group([
                ListTile(
                  leading: Icon(warn ? Icons.warning_amber_rounded : Icons.verified_outlined, color: warn ? pal.warnInk : pal.good),
                  title: Text(
                    last == null
                        ? 'Never backed up'
                        : 'Last backup ${days! <= 0
                              ? 'today'
                              : days == 1
                              ? 'yesterday'
                              : '$days days ago'}',
                  ),
                  subtitle: Text(
                    last == null
                        ? (hasData ? 'Worth saving one now.' : 'Nothing to back up yet.')
                        : '${fmtDayHeading(isoOf(last))}${days! >= 30 ? ' · worth saving a fresh one' : ''}',
                  ),
                ),
                tile(Icons.save_alt, 'Back up now', 'Saves a JSON file you can restore here or in the web app', () async {
                  try {
                    final where = await ctl.backupNow();
                    if (context.mounted) _toastSaved(context, 'Backup saved', where);
                  } catch (e) {
                    if (context.mounted) toast(context, 'Could not save the backup: $e');
                  }
                }),
                SwitchListTile.adaptive(
                  secondary: const Icon(Icons.schedule),
                  title: const Text('Automatic daily backup'),
                  subtitle: Text(
                    ctl.autoBackupMode == 'off'
                        ? 'Off — use “Back up now” and keep the file safe.'
                        : 'The first change each day saves a dated copy (the last 30 are kept).',
                  ),
                  value: ctl.autoBackupMode != 'off',
                  onChanged: (on) => ctl.setPref('autoBackup', on ? 'daily' : 'off'),
                ),
                tile(
                  Icons.restore,
                  'Restore from a backup',
                  'Replaces everything here — including a web-app backup',
                  ctl.syncing ? null : () => pushLedgerPage(context, const RestorePage()),
                ),
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('Where backups are'),
                  subtitle: Text(
                    ctl.storage?.userCanBrowse ?? true
                        ? '${ctl.storage?.backupLocationHint ?? ''}. Copy a web-app backup there to restore it.'
                        : '${ctl.storage?.backupLocationHint}.${ctl.files.share == null ? '' : ' Back up now, then Share, to keep a copy somewhere else.'}',
                  ),
                ),
              ]),
              const SectionHeader('Import & export'),
              group([
                tile(
                  Icons.content_paste,
                  'Paste rows from Excel',
                  'Date ⇥ Amount ⇥ Description [⇥ Cashback]',
                  v.activeCards.isEmpty ? null : () => pushLedgerPage(context, const PasteImportPage()),
                ),
                tile(
                  Icons.table_view_outlined,
                  'Export transactions (CSV)',
                  'Saved next to your backups',
                  v.s.txns.isEmpty
                      ? null
                      : () async {
                          try {
                            final where = await ctl.exportCsv();
                            if (context.mounted) _toastSaved(context, 'CSV saved', where);
                          } catch (e) {
                            if (context.mounted) toast(context, 'Could not save the CSV: $e');
                          }
                        },
                ),
                tile(
                  Icons.copy_all_outlined,
                  'Copy transactions as CSV',
                  'To paste into a spreadsheet',
                  v.s.txns.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: v.exportCsv()));
                          toast(context, 'Copied ${plural(v.s.txns.length, 'row')} as CSV');
                        },
                ),
              ]),
              const SectionHeader('Organise'),
              group([
                tile(
                  Icons.category_outlined,
                  'Spend categories',
                  '${v.s.categories.length} categories · keywords tag rows automatically',
                  () => pushLedgerPage(context, const CategoriesPage()),
                ),
                tile(
                  Icons.people_outline,
                  'People & receipts',
                  v.s.people.isEmpty ? 'Spends made for other people' : plural(v.s.people.length, 'person', 'people'),
                  () => pushLedgerPage(context, const PeopleScreen()),
                ),
              ]),
              const SectionHeader('Statements'),
              group([
                ListTile(
                  leading: const Icon(Icons.mark_email_unread_outlined),
                  title: const Text('Statement sync'),
                  subtitle: Text(
                    ctl.syncing
                        ? ctl.syncProgress
                        : !ctl.hasSyncConnection
                        ? 'Read statement PDFs from Gmail — set up a connection'
                        : [
                            plural(ctl.syncAccounts.length, 'Gmail connection'),
                            syncedAgo(ctl.lastSync, ctl.now),
                            if (ctl.banksMissingPassword.isNotEmpty) '${plural(ctl.banksMissingPassword.length, 'password')} missing',
                          ].join(' · '),
                  ),
                  trailing: ctl.hasSyncConnection ? const SyncStatementsButton(compact: true) : const Icon(Icons.chevron_right),
                  onTap: () => pushLedgerPage(context, const StatementsPage()),
                ),
              ]),
              // only when the app has a lock gate (the standalone app does)
              if (AppLockScope.maybeOf(context) != null) ...[const SectionHeader('Privacy'), const AppLockSettings()],
              if (showAppearance) ...[
                const SectionHeader('Appearance'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto_outlined)),
                      ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                      ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
                    ],
                    selected: {ctl.themeMode},
                    onSelectionChanged: (s) => ctl.setPref('theme', s.first),
                  ),
                ),
              ],
              // only for an install that runs out (signed with a personal Apple ID)
              if (InstallExpiryScope.maybeOf(context)?.expires != null) ...[const SectionHeader('This install'), const InstallExpiryTile()],
              const SectionHeader('Erase'),
              group([
                // only while sample cards from the first-run "Try it" button remain
                if (v.hasSampleData)
                  tile(Icons.layers_clear_outlined, 'Remove sample data', 'Takes out exactly the sample cards and rows', () async {
                    final n = v.s.cards.where((c) => c.sample).length;
                    final ok = await confirm(
                      context,
                      title: 'Remove the sample data?',
                      message: '${plural(n, 'sample card')} and everything attached to them will be deleted. Nothing else is touched.',
                      confirmLabel: 'Remove',
                    );
                    if (ok) {
                      ctl.removeSample();
                      if (context.mounted) toast(context, 'Sample data removed');
                    }
                  }),
                tile(Icons.delete_sweep_outlined, 'Clear transactions & dues', 'Keeps cards, people, categories and settings', () async {
                  final ok = await confirm(
                    context,
                    title: 'Clear all ${plural(v.s.txns.length, 'transaction')} and ${plural(v.s.dues.length, 'statement due')}?',
                    message:
                        'REMOVED: every transaction, every statement due (with its “paid” ticks) and every receipt.\n\n'
                        'KEPT: your cards with their limits and fees, the people you spend for, spend categories, statement settings and preferences.',
                    confirmLabel: 'Clear',
                    destructive: true,
                  );
                  if (ok) {
                    ctl.clearImported();
                    if (context.mounted) toast(context, 'Transactions & dues cleared — cards kept');
                  }
                }, color: pal.badInk),
                tile(Icons.delete_forever_outlined, 'Erase all data', 'Everything on this phone, permanently', () async {
                  if (ctl.syncing) {
                    toast(context, 'A statement sync is running — wait for it to finish');
                    return;
                  }
                  final ok = await confirm(
                    context,
                    title: 'Erase ALL Card Ledger data on this phone?',
                    message:
                        'Cards, transactions, dues, people, categories (reset to the built-in list), statement settings and preferences are deleted. '
                        'Backup files already saved are not touched.\n\nSave a backup first if you are at all unsure — this cannot be undone.',
                    confirmLabel: 'Erase everything',
                    destructive: true,
                  );
                  if (!ok || !context.mounted) return;
                  final again = await confirm(
                    context,
                    title: 'Last check',
                    message: 'Erase everything now?',
                    confirmLabel: 'Erase',
                    destructive: true,
                  );
                  if (again) {
                    ctl.eraseAll();
                    if (context.mounted) toast(context, 'All data erased');
                  }
                }, color: pal.badInk),
              ]),
              const SizedBox(height: 16),
              Center(child: Hint('Card Ledger · data format $kSchemaVersion · stored only on this device')),
            ],
          ),
        ),
      ],
    );
  }
}

/// Pick a backup file (or paste one) and replace the ledger with it.
class RestorePage extends StatefulWidget {
  const RestorePage({super.key});
  @override
  State<RestorePage> createState() => _RestorePageState();
}

class _RestorePageState extends State<RestorePage> {
  late Future<List<BackupFile>> files;
  String status = '';
  bool bad = false;

  @override
  void initState() {
    super.initState();
    files = CardLedgerScope.read(context).listBackups();
  }

  Future<void> _restoreText(String text, String from) async {
    final ctl = CardLedgerScope.read(context);
    RestorePreview p;
    try {
      p = ctl.previewRestore(text);
    } on FormatException catch (e) {
      setState(() {
        status = 'Not restored — ${e.message}.';
        bad = true;
      });
      return;
    }
    final s = ctl.state;
    final ok = await confirm(
      context,
      title: 'Replace everything with this backup?',
      message:
          '$from holds: ${p.cards} cards, ${p.txns} transactions, ${p.dues} statement dues.\n'
          'Here right now: ${s.cards.length} cards, ${s.txns.length} transactions, ${s.dues.length} statement dues.\n\n'
          'Everything currently on this phone is overwritten and cannot be recovered unless you have another backup.',
      confirmLabel: 'Restore',
      destructive: true,
    );
    if (!ok) {
      setState(() {
        status = 'Restore cancelled — nothing changed.';
        bad = false;
      });
      return;
    }
    final note = ctl.restore(p);
    final st = ctl.state;
    setState(() {
      status =
          'Restored ✓ ${st.cards.length} cards, ${st.txns.length} transactions, ${st.dues.length} dues, ${st.categories.length} categories'
          '${note.isNotEmpty ? ' · $note' : ''}';
      bad = false;
    });
    if (mounted) toast(context, 'Backup restored ✓');
  }

  Future<void> _choose(Future<PickedFile?> Function(String) pick) async {
    try {
      final f = await pick('json');
      if (f != null && mounted) await _restoreText(utf8.decode(f.bytes), f.name);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        status = 'That file could not be read.';
        bad = true;
      });
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      setState(() {
        status = 'The clipboard is empty — copy the backup file’s text first.';
        bad = true;
      });
      return;
    }
    await _restoreText(text, 'The copied backup');
  }

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final pal = LedgerPalette.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Restore from a backup')),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => files = ctl.listBackups());
          await files;
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            Hint(
              'A backup from this app or from the Card Ledger web app (card-ledger-backup-….json).'
              '${ctl.storage?.userCanBrowse ?? true ? ' Copy one into ${ctl.storage?.backupLocationHint ?? 'the app’s folder'} using the Files app or AirDrop, then pull down to refresh.' : ''}',
            ),
            if (ctl.files.pick case final pick?) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => _choose(pick),
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Choose a backup file'),
              ),
            ],
            if (status.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                status,
                style: TextStyle(fontWeight: FontWeight.w600, color: bad ? pal.badInk : pal.goodInk),
              ),
            ],
            SectionHeader(ctl.storage?.userCanBrowse ?? true ? 'Files' : 'Saved in this app'),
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
                if (list.isEmpty) return const EmptyNote('No backup files found yet.', icon: Icons.folder_off_outlined);
                return Card(
                  child: Column(
                    children: [
                      for (final f in list)
                        ListTile(
                          leading: const Icon(Icons.description_outlined),
                          title: Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${fmtDayHeading(isoOf(f.modified))} · ${(f.bytes / 1024).toStringAsFixed(f.bytes < 10240 ? 1 : 0)} KB',
                          ),
                          onTap: () async {
                            try {
                              final text = await ctl.readFile(f.path);
                              if (mounted) await _restoreText(text, f.name);
                            } catch (e) {
                              setState(() {
                                status = 'That file could not be read: $e';
                                bad = true;
                              });
                            }
                          },
                        ),
                    ],
                  ),
                );
              },
            ),
            const SectionHeader('Or paste'),
            OutlinedButton.icon(
              onPressed: _paste,
              icon: const Icon(Icons.content_paste),
              label: const Text('Restore from copied backup text'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paste rows from a spreadsheet, preview, then add them to a card.
class PasteImportPage extends StatefulWidget {
  const PasteImportPage({super.key});
  @override
  State<PasteImportPage> createState() => _PasteImportPageState();
}

class _PasteImportPageState extends State<PasteImportPage> {
  final text = TextEditingController();
  late final year = TextEditingController(text: '${DateTime.now().year}');
  late String cardId;
  ImportResult? preview;

  @override
  void initState() {
    super.initState();
    final v = CardLedgerScope.read(context).view;
    cardId = v.activeCards.isNotEmpty ? v.activeCards.first.id : '';
  }

  @override
  void dispose() {
    text.dispose();
    year.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final pal = LedgerPalette.of(context);
    final p = preview;
    return Scaffold(
      appBar: AppBar(title: const Text('Paste from Excel')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 32 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          const Hint(
            'One row per line: Date, Amount, Description, and optionally Cashback — tab- or comma-separated. '
            'Dates like 11-Dec, 24/12/2025 or 2025-12-24. A negative amount is a refund.',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<String>(
                  initialValue: cardId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Add to card'),
                  items: [
                    for (final c in v.activeCards)
                      DropdownMenuItem(
                        value: c.id,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) => setState(() => cardId = id ?? cardId),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: year,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Year if missing'),
                  onChanged: (_) => setState(() => preview = null),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: text,
            minLines: 6,
            maxLines: 14,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: const InputDecoration(hintText: '11-Dec\t212.11\tSwiggy\n24/12/2025\t1,068.00\tRented Electronics'),
            onChanged: (_) => setState(() => preview = null),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton.icon(
                onPressed: () async {
                  final d = await Clipboard.getData(Clipboard.kTextPlain);
                  if (d?.text != null) {
                    text.text = d!.text!;
                    setState(() => preview = null);
                  }
                },
                icon: const Icon(Icons.content_paste),
                label: const Text('Paste'),
              ),
              const Spacer(),
              OutlinedButton(
                onPressed: () => setState(() => preview = parsePaste(text.text, int.tryParse(year.text) ?? DateTime.now().year)),
                child: const Text('Preview'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: p == null || p.good.isEmpty || cardId.isEmpty
                    ? null
                    : () {
                        final n = ctl.importRows(p.good, cardId);
                        toast(context, 'Imported ${plural(n, 'transaction')} ✓');
                        Navigator.pop(context);
                      },
                child: Text(p == null || p.good.isEmpty ? 'Import' : 'Import ${p.good.length}'),
              ),
            ],
          ),
          if (p != null) ...[
            const SizedBox(height: 8),
            Text(
              p.good.isEmpty ? 'No readable rows found.' : '✓ ${plural(p.good.length, 'row')} ready · total ${fmtInr(p.total)}',
              style: TextStyle(fontWeight: FontWeight.w600, color: p.good.isEmpty ? pal.badInk : pal.goodInk),
            ),
            if (p.bad.isNotEmpty)
              Hint(
                '✕ ${p.bad.length} skipped: ${p.bad.first.length > 60 ? p.bad.first.substring(0, 60) : p.bad.first}${p.bad.length > 1 ? ' (+${p.bad.length - 1} more)' : ''}',
                color: pal.badInk,
              ),
            const SizedBox(height: 8),
            for (final r in p.good.take(50))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(r.desc.isEmpty ? '(no description)' : r.desc),
                subtitle: Text(fmtDate(r.date)),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Money(r.amount, size: 14, color: r.amount < 0 ? pal.goodInk : null),
                    if (r.cashback != 0) Text('✦ ${fmtInr(r.cashback)}', style: TextStyle(fontSize: 11, color: pal.goodInk)),
                  ],
                ),
              ),
            if (p.good.length > 50) Hint('… and ${p.good.length - 50} more'),
          ],
        ],
      ),
    );
  }
}

/// Spend categories and the keywords that tag rows automatically.
class CategoriesPage extends StatelessWidget {
  const CategoriesPage({super.key});

  Future<void> _edit(BuildContext context, SpendCategory? cat) async {
    final ctl = CardLedgerScope.read(context);
    final icon = TextEditingController(text: cat?.icon ?? '🏷️');
    final name = TextEditingController(text: cat?.name ?? '');
    final keys = TextEditingController(text: cat?.keywords.join(', ') ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(cat == null ? 'New category' : 'Edit category'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 64,
                    child: TextField(
                      controller: icon,
                      textAlign: TextAlign.center,
                      decoration: const InputDecoration(labelText: 'Icon'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: name,
                      autofocus: cat == null,
                      decoration: const InputDecoration(labelText: 'Name'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: keys,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Keywords',
                  helperText: 'Comma-separated; a row whose description contains one is tagged.',
                  helperMaxLines: 2,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true && name.text.trim().isNotEmpty) {
      final kw = keys.text.split(',').map((k) => k.trim().toLowerCase()).where((k) => k.isNotEmpty).toList();
      ctl.saveCategory(
        cat == null
            ? SpendCategory(
                id: 'cat-${newId().substring(0, 8)}',
                name: name.text.trim(),
                icon: icon.text.trim().isEmpty ? '🏷️' : icon.text.trim(),
                keywords: kw,
              )
            : cat.copyWith(name: name.text.trim(), icon: icon.text.trim().isEmpty ? '🏷️' : icon.text.trim(), keywords: kw),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctl = CardLedgerScope.of(context);
    final v = ctl.view;
    final counts = <String, int>{};
    for (final t in v.s.txns) {
      if (t.categoryId != null) counts[t.categoryId!] = (counts[t.categoryId!] ?? 0) + 1;
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Spend categories'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (k) async {
              if (k == 'retag') {
                final n = ctl.retagUncategorised();
                toast(context, n == 0 ? 'Nothing new to tag' : 'Tagged ${plural(n, 'transaction')}');
              } else if (k == 'reset') {
                final ok = await confirm(
                  context,
                  title: 'Reset to the built-in categories?',
                  message:
                      'Your own categories and keyword changes are replaced by the starter list. Rows tagged with a removed category become uncategorised.',
                  confirmLabel: 'Reset',
                );
                if (ok) ctl.resetCategories();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'retag', child: Text('Tag uncategorised rows by keyword')),
              PopupMenuItem(value: 'reset', child: Text('Reset to the built-in list…')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: null,
        onPressed: () => _edit(context, null),
        tooltip: 'New category',
        child: const Icon(Icons.add),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
        children: [
          const Hint(
            'A row is tagged with the first category whose keyword appears in its description. Edit keywords to teach it your merchants.',
          ),
          const SizedBox(height: 12),
          for (final c in v.s.categories)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Text(c.icon, style: const TextStyle(fontSize: 24)),
                title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  '${plural(counts[c.id] ?? 0, 'row')} · ${c.keywords.isEmpty ? 'no keywords' : c.keywords.join(', ')}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => _edit(context, c),
                trailing: IconButton(
                  tooltip: 'Delete ${c.name}',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Delete “${c.name}”?',
                      message: '${plural(counts[c.id] ?? 0, 'row')} tagged with it become uncategorised.',
                      confirmLabel: 'Delete',
                      destructive: true,
                    );
                    if (ok) ctl.deleteCategory(c.id);
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}
