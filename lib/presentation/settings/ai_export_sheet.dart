import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/data/services/ai_export_service.dart';
import 'package:cashi_flow/domain/ai_export.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';

/// Opens the "Export for AI" sheet.
Future<void> showAiExportSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => const AiExportSheet(),
  );
}

/// Choosing what an assistant gets to see, and seeing it before it goes.
///
/// The preview is the point of this screen. Somebody about to paste their
/// finances into a chat window deserves to know exactly what is in the paste,
/// and "trust us, we filtered it" is not that. So the sheet shows the summary
/// in plain words, the real byte size, and the file itself.
class AiExportSheet extends ConsumerStatefulWidget {
  const AiExportSheet({super.key});

  @override
  ConsumerState<AiExportSheet> createState() => _AiExportSheetState();
}

class _AiExportSheetState extends ConsumerState<AiExportSheet> {
  AiExportOptions _options = const AiExportOptions();
  ExportPeriod _period = ExportPeriod.last3Months;
  DateTime? _customStart;
  DateTime? _customEnd;
  bool _busy = false;
  bool _showFile = false;

  /// Anchors the iPad share popover.
  final GlobalKey _shareKey = GlobalKey();

  /// Frozen at open so the preview and the file agree even across midnight.
  final DateTime _now = DateTime.now();

  bool get _hasTransactions => _options.detail == AiExportDetail.full;

  AiExportOptions get _resolved => _options.copyWith(
        range: resolveExportRange(_period, _now,
            customStart: _customStart, customEnd: _customEnd),
        clearRange: resolveExportRange(_period, _now,
                customStart: _customStart, customEnd: _customEnd) ==
            null,
        periodLabel: exportPeriodLabel(_period, _now,
            customStart: _customStart, customEnd: _customEnd),
      );

  Map<String, dynamic> _build() => ref
      .read(aiExportServiceProvider)
      .build(ref.read(financialSnapshotProvider),
          options: _resolved, generatedAt: _now);

  Future<void> _pickRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDateRange: _customStart != null && _customEnd != null
          ? DateTimeRange(start: _customStart!, end: _customEnd!)
          : null,
      helpText: 'Select export range',
    );
    if (range != null && mounted) {
      setState(() {
        _period = ExportPeriod.custom;
        _customStart = range.start;
        _customEnd = range.end;
      });
    }
  }

  Rect? _shareOrigin() {
    for (final key in [_shareKey, null]) {
      final box =
          key?.currentContext?.findRenderObject() ?? context.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (!rect.isEmpty) return rect;
      }
    }
    return null;
  }

  Future<void> _run(Future<AiExportResult> Function() action) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await action();
      if (!mounted) return;
      switch (result.status) {
        case AiExportStatus.copied:
          messenger.showSnackBar(const SnackBar(
            content: Text('Copied. Paste it into your assistant.'),
          ));
        case AiExportStatus.shared:
        case AiExportStatus.saved:
          Navigator.of(context).pop();
          messenger.showSnackBar(SnackBar(
            content: Text(result.location == null
                ? 'Exported ${result.fileName}'
                : 'Saved to ${result.location}'),
          ));
        case AiExportStatus.cancelled:
          break;
        case AiExportStatus.failed:
          messenger.showSnackBar(SnackBar(
            content: Text('Could not export: ${result.message}'),
          ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final service = ref.read(aiExportServiceProvider);
    final accounts = ref.watch(accountsStreamProvider).valueOrNull ?? const [];
    final categories = ref.watch(categoriesStreamProvider).valueOrNull ?? const [];

    final export = _build();
    final json = service.encodeJson(export);
    final bytes = utf8.encode(json).length;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.9,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
        children: [
          Text('Export for AI',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  )),
          const SizedBox(height: 6),
          Text(
            'A file you can hand to an assistant. It is not a backup and it '
            'cannot restore the app: no keys, no card or account numbers, no '
            'bank statement text, no reference numbers.',
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
          ),
          const SizedBox(height: 20),

          _heading('HOW MUCH'),
          SegmentedButton<AiExportDetail>(
            segments: [
              for (final detail in AiExportDetail.values)
                ButtonSegment(value: detail, label: Text(detail.label)),
            ],
            selected: {_options.detail},
            onSelectionChanged: _busy
                ? null
                : (chosen) => setState(
                      () => _options =
                          _options.copyWith(detail: chosen.first),
                    ),
          ),
          const SizedBox(height: 6),
          Text(_options.detail.note,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),

          if (_hasTransactions) ...[
            const SizedBox(height: 12),
            _heading('WHICH PERIOD'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final period in ExportPeriod.values)
                  ChoiceChip(
                    label: Text(period == ExportPeriod.custom &&
                            _customStart != null
                        ? exportPeriodLabel(period, _now,
                            customStart: _customStart, customEnd: _customEnd)
                        : period.label),
                    selected: _period == period,
                    onSelected: _busy
                        ? null
                        : (_) {
                            if (period == ExportPeriod.custom) {
                              _pickRange();
                            } else {
                              setState(() => _period = period);
                            }
                          },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _Narrowing(
              label: 'Accounts',
              all: 'Every account',
              items: [for (final a in accounts) (id: a.id, name: a.name.trim())],
              chosen: _options.accountIds,
              enabled: !_busy,
              onChanged: (ids) =>
                  setState(() => _options = _options.copyWith(accountIds: ids)),
            ),
            _Narrowing(
              label: 'Categories',
              all: 'Every category',
              items: [for (final c in categories) (id: c.id, name: c.name.trim())],
              chosen: _options.categoryIds,
              enabled: !_busy,
              onChanged: (ids) =>
                  setState(() => _options = _options.copyWith(categoryIds: ids)),
            ),
          ],

          const SizedBox(height: 12),
          _heading('WHAT ELSE GOES IN'),
          SwitchListTile(
            value: _options.includeCards,
            contentPadding: EdgeInsets.zero,
            title: const Text('Cards, limits and due dates'),
            onChanged: _busy
                ? null
                : (v) => setState(
                    () => _options = _options.copyWith(includeCards: v)),
          ),
          SwitchListTile(
            value: _options.includeLoans,
            contentPadding: EdgeInsets.zero,
            title: const Text('Loans and what is left on them'),
            onChanged: _busy
                ? null
                : (v) => setState(
                    () => _options = _options.copyWith(includeLoans: v)),
          ),
          SwitchListTile(
            value: _options.includeCategories,
            contentPadding: EdgeInsets.zero,
            title: const Text('Your categories'),
            subtitle: const Text('Lets it see which money only passes through'),
            onChanged: _busy
                ? null
                : (v) => setState(
                    () => _options = _options.copyWith(includeCategories: v)),
          ),
          SwitchListTile(
            value: _options.includeHolderNames,
            contentPadding: EdgeInsets.zero,
            title: const Text('Name whose cards you rotate'),
            subtitle: Text(
              _options.includeHolderNames
                  ? 'Their names go in the file'
                  : "Reported as \"someone else\"; the debt still goes in",
            ),
            onChanged: _busy
                ? null
                : (v) => setState(
                    () => _options = _options.copyWith(includeHolderNames: v)),
          ),

          const SizedBox(height: 20),
          _heading('WHAT IS IN IT'),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(describeAiExport(export), style: const TextStyle(height: 1.5)),
                const SizedBox(height: 10),
                Text(
                  '${_sizeLabel(bytes)} · schema v$kAiSchemaVersion · $kCurrency '
                  '· ${formatDayTime(_now)}',
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(() => _showFile = !_showFile),
            icon: Icon(_showFile ? Icons.expand_less : Icons.expand_more),
            label: Text(_showFile ? 'Hide the file' : 'Show the file itself'),
          ),
          if (_showFile)
            Container(
              height: 220,
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  json.length > 20000 ? '${json.substring(0, 20000)}\n…' : json,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 11, height: 1.4),
                ),
              ),
            ),

          const SizedBox(height: 24),
          if (_busy) const Center(child: CircularProgressIndicator()),
          if (!_busy) ...[
            FilledButton.icon(
              key: _shareKey,
              onPressed: () => _run(() => service.share(
                    json,
                    aiExportFileName(_now, extension: 'json'),
                    mimeType: 'application/json',
                    subject: 'Cashi Flow — finances for analysis',
                    sharePositionOrigin: _shareOrigin(),
                  )),
              icon: const Icon(Icons.ios_share),
              label: const Text('Share the file'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => _run(() => service.copyToClipboard(json)),
              icon: const Icon(Icons.content_copy),
              label: Text(bytes > 60000
                  ? 'Copy anyway (large for a chat window)'
                  : 'Copy, to paste into a chat'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: () => _run(() => service.saveToDevice(
                          json,
                          aiExportFileName(_now, extension: 'json'),
                          extension: 'json',
                        )),
                    icon: const Icon(Icons.save_alt),
                    label: const Text('Save JSON'),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    onPressed: _hasTransactions
                        ? () => _run(() => service.saveToDevice(
                              service.encodeCsv(export),
                              aiExportFileName(_now, extension: 'csv'),
                              extension: 'csv',
                            ))
                        : null,
                    icon: const Icon(Icons.table_chart_outlined),
                    label: const Text('Save CSV'),
                  ),
                ),
              ],
            ),
            if (!_hasTransactions)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'CSV holds the transaction rows, so it needs the fuller '
                  'export.',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );

  String _sizeLabel(int bytes) => bytes < 1024
      ? '$bytes bytes'
      : '${(bytes / 1024).toStringAsFixed(bytes < 1024 * 100 ? 1 : 0)} KB';
}

/// "Every account", or a chosen few.
///
/// Collapsed by default: a ledger with twenty accounts in it would otherwise
/// push everything worth reading off the screen.
class _Narrowing extends StatelessWidget {
  const _Narrowing({
    required this.label,
    required this.all,
    required this.items,
    required this.chosen,
    required this.enabled,
    required this.onChanged,
  });

  final String label;
  final String all;
  final List<({String id, String name})> items;
  final Set<String> chosen;
  final bool enabled;
  final void Function(Set<String>) onChanged;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text(chosen.isEmpty ? all : '${chosen.length} selected'),
      children: [
        if (chosen.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: enabled ? () => onChanged(const <String>{}) : null,
              child: Text('Clear — use $all'.toLowerCase()),
            ),
          ),
        for (final item in items)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: chosen.contains(item.id),
            title: Text(item.name),
            onChanged: enabled
                ? (on) {
                    final next = {...chosen};
                    if (on == true) {
                      next.add(item.id);
                    } else {
                      next.remove(item.id);
                    }
                    onChanged(next);
                  }
                : null,
          ),
      ],
    );
  }
}
