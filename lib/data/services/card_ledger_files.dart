import 'dart:io';

import 'package:card_ledger/card_ledger.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

/// The file picker and share sheet, lent to Card Ledger.
///
/// It needs both on Android: statement PDFs and backups come in through the
/// picker, and its backups, which are kept in the app's private folder, go out
/// through the share sheet.
const cardLedgerFiles = HostFiles(pick: _pick, share: _share);

Future<PickedFile?> _pick(String extension) async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: [extension],
    withData: true,
  );
  final file = result?.files.single;
  if (file == null) return null;
  final bytes = file.bytes ?? await File(file.path!).readAsBytes();
  return (name: file.name, bytes: bytes);
}

Future<void> _share(String path) async {
  await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
}
