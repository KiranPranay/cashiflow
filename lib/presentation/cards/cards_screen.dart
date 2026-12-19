import 'package:card_ledger/card_ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:cashi_flow/domain/providers/card_ledger_provider.dart';

/// Where Card Ledger opens.
enum CardsTab { overview, transactions, cards, settings }

/// Card Ledger, as a screen of this app: statements, dues, card transactions
/// and cashback, behind its own navigation bar.
class CardsScreen extends ConsumerWidget {
  const CardsScreen({super.key, this.tab = CardsTab.overview});

  final CardsTab tab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CardLedgerHome(
      controller: ref.watch(cardLedgerProvider),
      initialTab: tab.index,
    );
  }
}
