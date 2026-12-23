import 'dart:typed_data';

/// A file the user chose.
typedef PickedFile = ({String name, Uint8List bytes});

/// What a host app does with files for Card Ledger, using the file plugins it
/// already has. Both are optional, and the package depends on neither.
///
/// On iPhone Card Ledger manages without them: its PDF picker is a web file
/// input, and its backups are in the Files app. On Android neither works (a
/// web view there opens no file picker of its own, and the app's folder is
/// private), so an Android host should give both.
class HostFiles {
  const HostFiles({this.pick, this.share});

  /// Lets the user choose one file of this type ('pdf', 'json'); null when
  /// they cancel.
  final Future<PickedFile?> Function(String extension)? pick;

  /// Offers the file at this path to other apps, to save or send.
  final Future<void> Function(String path)? share;
}
