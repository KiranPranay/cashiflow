/// Card Ledger's domain layer: models, finance rules, formatting, backup
/// format. Pure Dart — no Flutter imports — so a host app can use the numbers
/// (dues, utilisation, spend) in its own screens or background code.
library;

export 'src/core/card_ident.dart';
export 'src/core/format.dart';
export 'src/core/json_util.dart' show JsonMap, newId;
export 'src/core/ledger_state.dart';
export 'src/core/ledger_view.dart';
export 'src/core/models.dart';
export 'src/core/paste_import.dart';
export 'src/core/sample_data.dart';
export 'src/core/transfer.dart';
export 'src/core/txn_rules.dart';
