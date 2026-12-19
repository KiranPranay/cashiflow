import 'package:card_ledger/card_ledger.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/data/services/card_ledger_files.dart';

/// Card Ledger's data: the statements, dues and cashback of each credit card.
///
/// It is kept apart from the accounts here, in its own file. The two describe
/// cards from different ends — this app from the payments it sees go by, Card
/// Ledger from what the bank's statement asks for — so neither is added into
/// the other's totals.
///
/// Statements come from PDFs the user picks. Reading them from Gmail is left
/// out for now: it would need the INTERNET permission, which should arrive
/// together with that feature.
final cardLedgerProvider = ChangeNotifierProvider<CardLedgerController>(
  (ref) => CardLedgerController(files: cardLedgerFiles, gmailSync: false)..load(),
);

/// Empties Card Ledger, and returns what puts it all back.
///
/// Not while it is reading statements: it would write what it read into the
/// emptied ledger.
Future<void Function()> eraseCardLedger(CardLedgerController cards) async {
  if (!cards.loaded) await cards.load();
  final before = cards.state.encode();
  cards.eraseAll();
  return () => cards.restore(cards.previewRestore(before));
}
