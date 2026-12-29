/// Getting the AI export off the phone.
///
/// The building is done elsewhere and is pure; this is the part that touches
/// files, the clipboard and the share sheet. Kept apart so the thing worth
/// testing — what goes in the file — can be tested without a platform.
///
/// Note what is *not* here: there is no upload, no endpoint and no client.
/// The app holds no INTERNET permission at all, which is the guarantee behind
/// "nothing leaves the phone", and this feature does not spend it. The file is
/// handed to the share sheet or the clipboard and it is then the user's, to
/// give to whichever assistant they were going to talk to anyway.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:cashi_flow/domain/ai_export.dart';
import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';

enum AiExportStatus { saved, shared, copied, cancelled, failed }

class AiExportResult {
  const AiExportResult(this.status, {this.fileName, this.location, this.message});

  final AiExportStatus status;
  final String? fileName;

  /// Where it landed, when the platform says.
  final String? location;

  /// Failure detail, for the snackbar.
  final String? message;

  bool get isSuccess =>
      status == AiExportStatus.saved ||
      status == AiExportStatus.shared ||
      status == AiExportStatus.copied;
}

class AiExportService {
  const AiExportService();

  /// The export, as the file will hold it.
  Map<String, dynamic> build(
    FinancialSnapshot snapshot, {
    required AiExportOptions options,
    DateTime? generatedAt,
  }) =>
      buildAiExport(
        snapshot,
        options: options,
        generatedAt: generatedAt ?? DateTime.now(),
      );

  /// Indented JSON.
  ///
  /// Indented on purpose, even though it is bigger. This file is read by a
  /// person at least once — to check what they are handing over — and an
  /// unreadable wall is a file nobody checks.
  String encodeJson(Map<String, dynamic> export) =>
      const JsonEncoder.withIndent('  ').convert(export);

  /// The transaction rows as CSV, or an empty table when there are none.
  String encodeCsv(Map<String, dynamic> export) => aiTransactionsCsv(export);

  /// Puts the JSON on the clipboard, ready to paste into a chat.
  ///
  /// The shortest path there is for somebody who talks to an assistant daily:
  /// no file, no picker, no share sheet to navigate. Only sensible for a
  /// summary — a full ledger will not paste into a chat window.
  Future<AiExportResult> copyToClipboard(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      return const AiExportResult(AiExportStatus.copied);
    } catch (e) {
      return AiExportResult(AiExportStatus.failed, message: '$e');
    }
  }

  /// Opens the platform save dialog so the user picks where it goes.
  Future<AiExportResult> saveToDevice(
    String contents,
    String fileName, {
    required String extension,
  }) async {
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save export for AI',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: [extension],
        bytes: utf8.encode(contents),
      );
      if (path == null) return const AiExportResult(AiExportStatus.cancelled);
      return AiExportResult(AiExportStatus.saved,
          fileName: fileName, location: path);
    } catch (e) {
      return AiExportResult(AiExportStatus.failed, message: '$e');
    }
  }

  /// Writes a temp file and opens the share sheet.
  ///
  /// [sharePositionOrigin] is required on iPad, where share_plus hard-errors
  /// on a zero rect.
  Future<AiExportResult> share(
    String contents,
    String fileName, {
    required String mimeType,
    required String subject,
    Rect? sharePositionOrigin,
  }) async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$fileName');
      await file.writeAsString(contents, flush: true);

      final result = await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, mimeType: mimeType)],
        subject: subject,
        text: subject,
        sharePositionOrigin: sharePositionOrigin,
      ));

      if (result.status == ShareResultStatus.dismissed) {
        return const AiExportResult(AiExportStatus.cancelled);
      }
      return AiExportResult(AiExportStatus.shared, fileName: fileName);
    } catch (e) {
      return AiExportResult(AiExportStatus.failed, message: '$e');
    }
  }
}

final aiExportServiceProvider =
    Provider<AiExportService>((ref) => const AiExportService());

/// One consistent view of the ledger, for the query layer to read.
///
/// Built from the same streams the screens watch, so an export taken while
/// looking at the dashboard holds the figures that were on it.
final financialSnapshotProvider = Provider<FinancialSnapshot>((ref) {
  return FinancialSnapshot(
    accounts: ref.watch(accountsStreamProvider).valueOrNull ?? const [],
    transactions: ref.watch(transactionsStreamProvider).valueOrNull ?? const [],
    categories: ref.watch(categoriesStreamProvider).valueOrNull ?? const [],
    loans: ref.watch(loansStreamProvider).valueOrNull ?? const [],
    asOf: DateTime.now(),
  );
});
