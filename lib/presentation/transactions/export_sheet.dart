import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/data/services/excel_export_service.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/transaction_filter.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';

/// Opens the "Export to Excel" sheet. [accountId]/[categoryId] are the history
/// screen's active filters, offered as an opt-in narrowing.
Future<void> showExportSheet(
  BuildContext context, {
  String? accountId,
  String? categoryId,
  DateTime? initialStart,
  DateTime? initialEnd,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => ExportSheet(
      accountId: accountId,
      categoryId: categoryId,
      initialStart: initialStart,
      initialEnd: initialEnd,
    ),
  );
}

class ExportSheet extends ConsumerStatefulWidget {
  const ExportSheet({
    super.key,
    this.accountId,
    this.categoryId,
    this.initialStart,
    this.initialEnd,
  });

  final String? accountId;
  final String? categoryId;
  final DateTime? initialStart;
  final DateTime? initialEnd;

  @override
  ConsumerState<ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends ConsumerState<ExportSheet> {
  late ExportPeriod _period;
  DateTime? _customStart;
  DateTime? _customEnd;
  late bool _matchFilters;
  bool _busy = false;

  /// Anchors the iPad share popover to the Share button.
  final GlobalKey _shareButtonKey = GlobalKey();

  /// Frozen at open so the preview and the workbook agree even if the sheet
  /// stays open across midnight.
  final DateTime _now = DateTime.now();

  bool get _hasScreenFilters =>
      widget.accountId != null || widget.categoryId != null;

  @override
  void initState() {
    super.initState();
    // If the user already narrowed the list to a date range, start from that.
    final hasRange = widget.initialStart != null && widget.initialEnd != null;
    _period = hasRange ? ExportPeriod.custom : ExportPeriod.thisMonth;
    _customStart = widget.initialStart;
    _customEnd = widget.initialEnd;
    _matchFilters = _hasScreenFilters;
  }

  TransactionFilter get _filter => TransactionFilter(
        range: resolveExportRange(_period, _now,
            customStart: _customStart, customEnd: _customEnd),
        accountId: _matchFilters ? widget.accountId : null,
        categoryId: _matchFilters ? widget.categoryId : null,
        newestFirst: false, // Reports read best oldest → newest.
      );

  String get _periodLabel => exportPeriodLabel(_period, _now,
      customStart: _customStart, customEnd: _customEnd);

  /// The Share button's rect in global coordinates. share_plus hard-errors on
  /// iPad if this is null or empty, so fall back to the sheet's own bounds.
  Rect? _shareButtonOrigin() {
    for (final key in [_shareButtonKey, null]) {
      final box = key?.currentContext?.findRenderObject() ??
          context.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (!rect.isEmpty) return rect;
      }
    }
    return null;
  }

  Future<void> _pickCustomRange() async {
    // Must match the history screen's picker bounds: the range we inherit from
    // it seeds initialDateRange, and Flutter asserts that it sits within
    // [firstDate, lastDate].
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

  Future<void> _export({required bool share}) async {
    final transactions = _filter.apply(
      ref.read(transactionsStreamProvider).valueOrNull ?? const [],
    );
    final messenger = ScaffoldMessenger.of(context);

    if (transactions.isEmpty) {
      messenger.showSnackBar(const SnackBar(
        content: Text('No transactions in this period to export.'),
      ));
      return;
    }

    setState(() => _busy = true);
    final service = ref.read(excelExportServiceProvider);
    final generatedAt = DateTime.now();
    final range = _filter.range;

    // iPad anchors the share popover to the originating widget; resolve it
    // before the first await, while the button is still mounted.
    final origin = _shareButtonOrigin();

    try {
      final request = service.buildRequest(
        transactions: transactions,
        accounts: ref.read(accountsStreamProvider).valueOrNull ?? const [],
        categories: ref.read(categoriesStreamProvider).valueOrNull ?? const [],
        periodLabel: _periodLabel,
        rangeLabel: range?.label ?? 'All time',
        filterLabel: _filterLabel(),
        generatedAt: generatedAt,
      );
      final bytes = await service.buildWorkbook(request);

      if (bytes == null) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Could not build the Excel file.'),
        ));
        return;
      }

      final fileName = service.buildFileName(_periodLabel, generatedAt);
      final result = share
          ? await service.share(bytes, fileName,
              subject: 'Cashi Flow transactions — $_periodLabel',
              sharePositionOrigin: origin)
          : await service.saveToDevice(bytes, fileName);

      if (!mounted) return;
      switch (result.status) {
        case ExportStatus.saved:
        case ExportStatus.shared:
          Navigator.of(context).pop();
          messenger.showSnackBar(SnackBar(
            content: Text(
              '${transactions.length} transactions exported to ${result.fileName}',
            ),
          ));
        case ExportStatus.cancelled:
          break;
        case ExportStatus.failed:
          messenger.showSnackBar(
            SnackBar(content: Text('Export failed: ${result.message}')),
          );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _filterLabel() {
    if (!_matchFilters || !_hasScreenFilters) return 'All accounts, all categories';
    final accounts = ref.read(accountsStreamProvider).valueOrNull ?? const [];
    final categories = ref.read(categoriesStreamProvider).valueOrNull ?? const [];
    final parts = <String>[];
    if (widget.accountId != null) {
      final name = accounts
          .where((a) => a.id == widget.accountId)
          .map((a) => a.name)
          .firstOrNull;
      parts.add('Account: ${name ?? widget.accountId}');
    }
    if (widget.categoryId != null) {
      final name = categories
          .where((c) => c.id == widget.categoryId)
          .map((c) => c.name)
          .firstOrNull;
      parts.add('Category: ${name ?? widget.categoryId}');
    }
    return parts.join(' • ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final all = ref.watch(transactionsStreamProvider).valueOrNull ?? const [];
    final preview = _filter.apply(all);

    var income = 0.0, expense = 0.0;
    for (final tx in preview) {
      if (tx.type == 'Income') income += tx.amount;
      if (tx.type == 'Expense') expense += tx.amount;
    }

    return SingleChildScrollView(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.table_chart_rounded,
                    color: scheme.onPrimaryContainer, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Export to Excel',
                        style:
                            TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                    Text(
                      'Pick a period and download an .xlsx report',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerLeft,
            child: Text('Period',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: scheme.onSurface.withValues(alpha: 0.7),
                )),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final period in ExportPeriod.values)
                ChoiceChip(
                  label: Text(period == ExportPeriod.thisFinancialYear
                      ? financialYearLabel(_now)
                      : period.label),
                  selected: _period == period,
                  onSelected: _busy
                      ? null
                      : (_) {
                          if (period == ExportPeriod.custom) {
                            _pickCustomRange();
                          } else {
                            setState(() => _period = period);
                          }
                        },
                ),
            ],
          ),
          if (_period == ExportPeriod.custom) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _busy ? null : _pickCustomRange,
              icon: const Icon(Icons.date_range_rounded, size: 18),
              label: Text(_customStart != null && _customEnd != null
                  ? '${formatDay(_customStart!)} – ${formatDay(_customEnd!)}'
                  : 'Choose dates'),
            ),
          ],
          if (_hasScreenFilters) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _matchFilters,
              onChanged: _busy ? null : (v) => setState(() => _matchFilters = v),
              title: const Text('Match current filters',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: Text(
                _filterLabel(),
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurface.withValues(alpha: 0.6)),
              ),
            ),
          ],
          const SizedBox(height: 16),
          _PreviewCard(
            count: preview.length,
            income: income,
            expense: expense,
            rangeLabel: _filter.range?.label ?? 'All time',
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: _shareButtonKey,
                  onPressed:
                      _busy || preview.isEmpty ? null : () => _export(share: true),
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  label: const Text('Share'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _busy || preview.isEmpty
                      ? null
                      : () => _export(share: false),
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_rounded, size: 18),
                  label: Text(_busy ? 'Preparing…' : 'Download'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.count,
    required this.income,
    required this.expense,
    required this.rangeLabel,
  });

  final int count;
  final double income;
  final double expense;
  final String rangeLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.receipt_long_rounded,
                  size: 16, color: scheme.onSurface.withValues(alpha: 0.6)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  count == 0
                      ? 'No transactions in this period'
                      : '$count transaction${count == 1 ? '' : 's'} • $rangeLabel',
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
            ],
          ),
          if (count > 0) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _Stat(
                    label: 'Income',
                    value: formatInr(income),
                    color: scheme.primary,
                  ),
                ),
                Expanded(
                  child: _Stat(
                    label: 'Expense',
                    value: formatInr(expense),
                    color: scheme.error,
                  ),
                ),
                Expanded(
                  child: _Stat(
                    label: 'Net',
                    value: formatInr(income - expense),
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: TextStyle(
                fontWeight: FontWeight.w800, fontSize: 15, color: color),
          ),
        ),
      ],
    );
  }
}

/// Extension point kept local: only the export preview needs lakh/crore
/// grouping, e.g. 1234567.5 -> "₹12,34,567.50".
String formatInr(double value) {
  final negative = value < 0;
  final parts = value.abs().toStringAsFixed(2).split('.');
  var whole = parts[0];
  String grouped;

  if (whole.length <= 3) {
    grouped = whole;
  } else {
    final last3 = whole.substring(whole.length - 3);
    var rest = whole.substring(0, whole.length - 3);
    final chunks = <String>[];
    while (rest.length > 2) {
      chunks.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) chunks.insert(0, rest);
    grouped = '${chunks.join(',')},$last3';
  }
  return '${negative ? '-' : ''}₹$grouped.${parts[1]}';
}
