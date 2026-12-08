import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/export_period.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// NOTE: this library imports `package:excel/excel.dart`, which exports its own
/// `Border` and `TextSpan`. Those collide with Material's, so nothing here may
/// import `package:flutter/material.dart`. Dart imports are not transitive, so
/// UI code importing *this* library is unaffected.

enum ExportStatus { saved, shared, cancelled, failed }

class ExportResult {
  const ExportResult(this.status, {this.fileName, this.location, this.message});

  final ExportStatus status;
  final String? fileName;

  /// Where the file landed, when we know it (the save dialog reports a path;
  /// the share sheet does not).
  final String? location;

  /// Failure detail, for the snackbar.
  final String? message;

  bool get isSuccess =>
      status == ExportStatus.saved || status == ExportStatus.shared;
}

/// One spreadsheet row, flattened to plain values.
///
/// TransactionModel is a HiveObject and holds a reference to its Box, which
/// cannot cross an isolate boundary — so the workbook build takes these instead.
class ExportRow {
  const ExportRow({
    required this.timestamp,
    required this.title,
    required this.type,
    required this.accountId,
    required this.accountName,
    required this.categoryId,
    required this.categoryName,
    required this.toAccountName,
    required this.reference,
    required this.notes,
    required this.amount,
  });

  final DateTime timestamp;
  final String title;
  final String type;

  /// Grouping keys, so two accounts sharing a display name stay distinct.
  final String accountId;
  final String? categoryId;

  final String accountName;
  final String categoryName;
  final String toAccountName;
  final String reference;
  final String notes;
  final double amount;
}

/// Everything the workbook build needs, and nothing that can't be sent to an
/// isolate.
class ExcelExportRequest {
  const ExcelExportRequest({
    required this.rows,
    required this.periodLabel,
    required this.rangeLabel,
    required this.filterLabel,
    required this.generatedAt,
  });

  final List<ExportRow> rows;
  final String periodLabel;
  final String rangeLabel;
  final String filterLabel;
  final DateTime generatedAt;
}

/// Per-group tallies used by the two Summary breakdown tables.
class _Tally {
  _Tally(this.label);

  final String label;
  double income = 0;
  double expense = 0;
  int count = 0;

  double get volume => income + expense;
}

/// Money is accumulated as `double`, so an exactly-balancing period can drift to
/// ~-5e-17 and render as a red "-₹0.00". Snap to paise before display.
double _toPaise(double value) => (value * 100).roundToDouble() / 100;

const _summarySheet = 'Summary';
const _transactionsSheet = 'Transactions';

// Palette echoes the app's dark surface + brand green so the workbook reads as
// Cashi Flow rather than default-Excel.
const _ink = '#141A1F';
const _expenseRed = '#C62828';
const _incomeGreen = '#1B7F3B';
const _bandFill = '#E8EDF2';
const _muted = '#5B6773';

final _currency =
    CustomNumericNumFormat(formatCode: r'"₹"#,##0.00;[Red]-"₹"#,##0.00');
final _dateFormat = CustomDateTimeNumFormat(formatCode: 'dd-mmm-yyyy');
final _timeFormat = CustomTimeNumFormat(formatCode: 'h:mm AM/PM');

const _columns = <String, double>{
  'Date': 13,
  'Time': 10,
  'Title': 30,
  'Type': 11,
  'Category': 18,
  'Account': 18,
  'To Account': 18,
  'Reference No': 20,
  'Notes': 32,
  'Amount': 15,
};

/// Top-level so it can run via `compute`. Building ~10k rows takes seconds, and
/// on the UI isolate that is an ANR.
Uint8List? buildExcelWorkbook(ExcelExportRequest request) {
  final excel = Excel.createExcel();
  // createExcel() seeds a single sheet; rename it rather than delete it, since
  // delete() is a no-op on the last remaining sheet.
  final seeded = excel.getDefaultSheet() ?? excel.sheets.keys.first;
  excel.rename(seeded, _summarySheet);

  _writeSummary(excel[_summarySheet], request);
  _writeTransactions(excel[_transactionsSheet], request.rows);
  excel.setDefaultSheet(_summarySheet);

  final bytes = excel.encode();
  return bytes == null ? null : Uint8List.fromList(bytes);
}

void _writeTransactions(Sheet sheet, List<ExportRow> rows) {
  final headerStyle = CellStyle(
    bold: true,
    fontSize: 11,
    fontColorHex: ExcelColor.fromHexString('#FFFFFF'),
    backgroundColorHex: ExcelColor.fromHexString(_ink),
    horizontalAlign: HorizontalAlign.Center,
    verticalAlign: VerticalAlign.Center,
  );

  final names = _columns.keys.toList();
  for (var col = 0; col < names.length; col++) {
    _set(sheet, col, 0, TextCellValue(names[col]), headerStyle);
    sheet.setColumnWidth(col, _columns[names[col]]!);
  }

  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final r = i + 1;
    final isExpense = row.type == 'Expense';
    final isIncome = row.type == 'Income';

    _set(sheet, 0, r, DateCellValue.fromDateTime(row.timestamp),
        CellStyle(numberFormat: _dateFormat));
    _set(
      sheet,
      1,
      r,
      TimeCellValue(hour: row.timestamp.hour, minute: row.timestamp.minute),
      CellStyle(numberFormat: _timeFormat),
    );
    _set(sheet, 2, r, TextCellValue(row.title), null);
    _set(sheet, 3, r, TextCellValue(row.type), null);
    _set(sheet, 4, r, TextCellValue(row.categoryName), null);
    _set(sheet, 5, r, TextCellValue(row.accountName), null);
    _set(sheet, 6, r, TextCellValue(row.toAccountName), null);
    _set(sheet, 7, r, TextCellValue(row.reference), null);
    _set(sheet, 8, r, TextCellValue(row.notes), null);
    _set(
      sheet,
      9,
      r,
      DoubleCellValue(row.amount),
      CellStyle(
        bold: true,
        numberFormat: _currency,
        horizontalAlign: HorizontalAlign.Right,
        fontColorHex: ExcelColor.fromHexString(isExpense
            ? _expenseRed
            : isIncome
                ? _incomeGreen
                : _ink),
      ),
    );
  }
}

void _writeSummary(Sheet sheet, ExcelExportRequest request) {
  sheet.setColumnWidth(0, 26);
  sheet.setColumnWidth(1, 22);
  sheet.setColumnWidth(2, 16);
  sheet.setColumnWidth(3, 16);

  var income = 0.0, expense = 0.0, transfer = 0.0;
  final byCategory = <String, _Tally>{};
  final byAccount = <String, _Tally>{};

  for (final row in request.rows) {
    final account =
        byAccount.putIfAbsent(row.accountId, () => _Tally(row.accountName));
    account.count++;

    switch (row.type) {
      case 'Income':
        income += row.amount;
        account.income += row.amount;
      case 'Expense':
        expense += row.amount;
        account.expense += row.amount;
      case 'Transfer':
        // A transfer moves money between the user's own accounts; counting it
        // as income or expense would double-count their net worth.
        transfer += row.amount;
      default:
        break;
    }

    if (row.type == 'Income' || row.type == 'Expense') {
      final category = byCategory.putIfAbsent(
          row.categoryId ?? '', () => _Tally(row.categoryName));
      category.count++;
      if (row.type == 'Income') {
        category.income += row.amount;
      } else {
        category.expense += row.amount;
      }
    }
  }

  income = _toPaise(income);
  expense = _toPaise(expense);
  transfer = _toPaise(transfer);
  final net = _toPaise(income - expense);

  var row = 0;
  _band(sheet, row, 0, 3, 'Cashi Flow — Transaction Report',
      background: _ink, foreground: '#FFFFFF', fontSize: 15);
  row += 2;

  row = _meta(sheet, row, 'Period', request.periodLabel);
  row = _meta(sheet, row, 'Date range', request.rangeLabel);
  row = _meta(sheet, row, 'Filters', request.filterLabel);
  row = _meta(sheet, row, 'Generated on', formatDayTime(request.generatedAt));
  row = _meta(sheet, row, 'Transactions', '${request.rows.length}');
  row++;

  _band(sheet, row, 0, 3, 'Totals');
  row++;
  row = _money(sheet, row, 'Total income', income, _incomeGreen);
  row = _money(sheet, row, 'Total expense', expense, _expenseRed);
  row = _money(sheet, row, 'Net (income − expense)', net,
      net >= 0 ? _incomeGreen : _expenseRed,
      bold: true);
  row = _money(sheet, row, 'Transferred between accounts', transfer, _muted);
  row++;

  if (byCategory.isNotEmpty) {
    _band(sheet, row, 0, 3, 'By category');
    row++;
    row = _tableHeader(
        sheet, row, ['Category', 'Transactions', 'Income', 'Expense']);
    row = _tallyRows(sheet, row, byCategory);
    row++;
  }

  if (byAccount.isNotEmpty) {
    _band(sheet, row, 0, 3, 'By account');
    row++;
    row =
        _tableHeader(sheet, row, ['Account', 'Transactions', 'Income', 'Expense']);
    row = _tallyRows(sheet, row, byAccount);
  }
}

int _tallyRows(Sheet sheet, int row, Map<String, _Tally> tallies) {
  final entries = tallies.values.toList()
    ..sort((a, b) => b.volume.compareTo(a.volume));
  for (final tally in entries) {
    _set(sheet, 0, row, TextCellValue(tally.label), null);
    _set(sheet, 1, row, IntCellValue(tally.count),
        CellStyle(horizontalAlign: HorizontalAlign.Right));
    _set(sheet, 2, row, DoubleCellValue(_toPaise(tally.income)),
        _currencyStyle(_incomeGreen));
    _set(sheet, 3, row, DoubleCellValue(_toPaise(tally.expense)),
        _currencyStyle(_expenseRed));
    row++;
  }
  return row;
}

int _tableHeader(Sheet sheet, int row, List<String> labels) {
  final style = CellStyle(
    bold: true,
    fontColorHex: ExcelColor.fromHexString(_muted),
    bottomBorder: Border(
      borderStyle: BorderStyle.Thin,
      borderColorHex: ExcelColor.fromHexString(_muted),
    ),
  );
  for (var col = 0; col < labels.length; col++) {
    _set(sheet, col, row, TextCellValue(labels[col]), style);
  }
  return row + 1;
}

int _meta(Sheet sheet, int row, String label, String value) {
  _set(sheet, 0, row, TextCellValue(label),
      CellStyle(bold: true, fontColorHex: ExcelColor.fromHexString(_muted)));
  _set(sheet, 1, row, TextCellValue(value), null);
  return row + 1;
}

int _money(Sheet sheet, int row, String label, double value, String color,
    {bool bold = false}) {
  _set(sheet, 0, row, TextCellValue(label), CellStyle(bold: bold));
  _set(sheet, 1, row, DoubleCellValue(value), _currencyStyle(color, bold: bold));
  return row + 1;
}

CellStyle _currencyStyle(String color, {bool bold = false}) => CellStyle(
      bold: bold,
      numberFormat: _currency,
      horizontalAlign: HorizontalAlign.Right,
      fontColorHex: ExcelColor.fromHexString(color),
    );

/// Writes [text] at [startCol] and paints [startCol]..[endCol] with the same
/// fill, which reads as a full-width banner without needing a merged range.
void _band(
  Sheet sheet,
  int row,
  int startCol,
  int endCol,
  String text, {
  String background = _bandFill,
  String foreground = _ink,
  int fontSize = 12,
}) {
  final style = CellStyle(
    bold: true,
    fontSize: fontSize,
    fontColorHex: ExcelColor.fromHexString(foreground),
    backgroundColorHex: ExcelColor.fromHexString(background),
    verticalAlign: VerticalAlign.Center,
  );
  for (var col = startCol; col <= endCol; col++) {
    _set(sheet, col, row, TextCellValue(col == startCol ? text : ''), style);
  }
}

/// Always route writes through `updateCell`: it validates the number format
/// against the value type and falls back to a sane default on mismatch. The
/// `cell(...).cellStyle = ...` setter skips that check.
void _set(Sheet sheet, int col, int row, CellValue value, CellStyle? style) {
  sheet.updateCell(
    CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
    value,
    cellStyle: style,
  );
}

/// Builds a formatted .xlsx report of transactions and hands it to the system
/// save dialog or the share sheet.
class ExcelExportService {
  /// Flattens Hive models into isolate-sendable rows. Cheap; runs on the caller.
  ExcelExportRequest buildRequest({
    required List<TransactionModel> transactions,
    required List<AccountModel> accounts,
    required List<CategoryModel> categories,
    required String periodLabel,
    required String rangeLabel,
    required String filterLabel,
    required DateTime generatedAt,
  }) {
    final accountNames = {for (final a in accounts) a.id: a.name};
    final categoryNames = {for (final c in categories) c.id: c.name};

    String accountName(String id) => accountNames[id] ?? 'Unknown account';

    return ExcelExportRequest(
      rows: [
        for (final tx in transactions)
          ExportRow(
            timestamp: tx.timestamp,
            title: tx.title.isNotEmpty ? tx.title : 'Payment',
            type: tx.type,
            accountId: tx.accountId,
            accountName: accountName(tx.accountId),
            categoryId: tx.categoryId,
            // A transfer between your own accounts has no category, so leave it
            // blank rather than implying the user forgot to categorise it.
            categoryName: tx.type == 'Transfer' && tx.categoryId == null
                ? ''
                : (tx.categoryId == null
                    ? 'Uncategorised'
                    : categoryNames[tx.categoryId] ?? 'Uncategorised'),
            toAccountName: tx.destinationAccountId == null
                ? ''
                : accountName(tx.destinationAccountId!),
            reference: tx.referenceNumber ?? '',
            notes: tx.description ?? '',
            amount: tx.amount,
          ),
      ],
      periodLabel: periodLabel,
      rangeLabel: rangeLabel,
      filterLabel: filterLabel,
      generatedAt: generatedAt,
    );
  }

  /// Encodes the workbook on a background isolate so a large export cannot
  /// freeze the UI. Returns `null` if `excel` fails to produce bytes.
  Future<Uint8List?> buildWorkbook(ExcelExportRequest request) =>
      compute(buildExcelWorkbook, request);

  /// `Cashi_Flow_Transactions_Jul_2026_20260716.xlsx`
  String buildFileName(String periodLabel, DateTime generatedAt) {
    final slug = periodLabel
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final stamp = '${generatedAt.year}'
        '${generatedAt.month.toString().padLeft(2, '0')}'
        '${generatedAt.day.toString().padLeft(2, '0')}';
    return 'Cashi_Flow_Transactions_${slug.isEmpty ? 'Export' : slug}_$stamp.xlsx';
  }

  /// Opens the platform save dialog so the user picks the destination.
  Future<ExportResult> saveToDevice(Uint8List bytes, String fileName) async {
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save transaction report',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
        bytes: bytes,
      );
      if (path == null) return const ExportResult(ExportStatus.cancelled);

      // Every platform implementation writes the bytes itself when `bytes` is
      // passed, so do not re-write here: on Android the returned path can be a
      // content URI that File() must not touch.
      return ExportResult(ExportStatus.saved, fileName: fileName, location: path);
    } catch (e) {
      return ExportResult(ExportStatus.failed, message: '$e');
    }
  }

  /// Writes to a temp file and opens the system share sheet, letting the user
  /// send the report to Drive, Gmail, WhatsApp, Files, etc.
  ///
  /// [sharePositionOrigin] is required on iPad: UIKit anchors the share popover
  /// to it, and share_plus hard-errors on a zero rect there.
  Future<ExportResult> share(
    Uint8List bytes,
    String fileName, {
    required String subject,
    Rect? sharePositionOrigin,
  }) async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$fileName');
      await file.writeAsBytes(bytes, flush: true);

      final result = await SharePlus.instance.share(ShareParams(
        files: [
          XFile(
            file.path,
            mimeType:
                'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          ),
        ],
        subject: subject,
        text: subject,
        sharePositionOrigin: sharePositionOrigin,
      ));

      if (result.status == ShareResultStatus.dismissed) {
        return const ExportResult(ExportStatus.cancelled);
      }
      return ExportResult(ExportStatus.shared, fileName: fileName);
    } catch (e) {
      return ExportResult(ExportStatus.failed, message: '$e');
    }
  }
}

final excelExportServiceProvider =
    Provider<ExcelExportService>((ref) => ExcelExportService());
