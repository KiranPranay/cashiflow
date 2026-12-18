/// Recognising a charge that was put straight back.
///
/// A card reader that times out, a ride cancelled before it starts, a payment
/// the merchant could not complete: the bank announces the debit, and minutes
/// later announces the matching credit. Both are real lines on the statement
/// and both belong in the ledger, but together they describe money that never
/// went anywhere.
///
/// Left alone they are counted twice over — once as a payment and once as
/// income — so a month's spending and a month's earnings both carry money that
/// was never spent or earned. Three Uber pairs in October did exactly that.
///
/// This is the same-account sibling of a transfer between two accounts, and it
/// is deliberately a separate idea from [findTransferPair]:
///
///  * A transfer moves two balances, so pairing the wrong rows misstates both.
///    A reversal moves one balance down and back up again; whether or not the
///    two rows are recognised as a pair, the balance is the same. Only the
///    analysis changes. That makes acting on a good match cheap and a mistake
///    cheap to undo.
///  * [findTransferPair] refuses a match where both legs name the same
///    account — "the same account cannot be both where the money left and
///    where it arrived". For a reversal that is exactly the shape to look for,
///    which is why the rule lives here rather than as an exception there.
///
/// Both rows are kept. The statement really does show a charge and a credit,
/// and a ledger that quietly dropped them would not reconcile against it. They
/// are marked instead as money that only moved in a circle, which is the same
/// mechanism a self transfer uses: the balance ignores the mark, spending and
/// earnings honour it.
library;

import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/review_reasons.dart' show kUnknownAccountId;

/// How far apart the charge and its reversal may be posted when they share a
/// reference number. The reference settles it, so the window only has to be
/// longer than the slowest delivery.
const Duration kReversalByReferenceWindow = Duration(hours: 48);

/// How far apart they may be when there is no shared reference and the match
/// rests on the amount and the opposite direction alone.
///
/// Much shorter, because without a reference this shape is also what a genuine
/// refund of an identical earlier purchase looks like. A merchant reversing a
/// failed authorisation does it within minutes; a refund for something you
/// actually bought and sent back takes days.
const Duration kReversalByAmountWindow = Duration(hours: 2);

/// What the two rows were matched on, which decides whether the pair can be
/// filed or has to be looked at.
enum ReversalEvidence {
  /// Both rows carry the same reference number: the bank's own statement that
  /// this is one authorisation and its undoing.
  sharedReference,

  /// Same amount, same account, opposite directions, close in time.
  /// Convincing, but a same-day refund looks like this too.
  amountAndDirection,
}

/// A capture being considered, before it is written to the ledger.
class ReversalLeg {
  const ReversalLeg({
    required this.amount,
    required this.type,
    required this.accountId,
    required this.timestamp,
    this.reference,
  });

  final double amount;

  /// `Income` or `Expense`. Anything else cannot be half of a reversal.
  final String type;

  final String accountId;
  final DateTime timestamp;
  final String? reference;
}

/// The row already in the ledger that [ReversalLeg] undoes, and why we think so.
class Reversal {
  const Reversal({required this.original, required this.evidence});

  /// The earlier row: usually the charge, but a credit posted first and
  /// debited back is the same thing seen from the other side.
  final TransactionModel original;

  final ReversalEvidence evidence;

  /// Whether the match is good enough to act on without asking.
  ///
  /// A shared reference on an account the app could name is. A match on the
  /// amount alone is not: it is also the shape of a refund for something
  /// genuinely bought, and calling that a reversal would hide a real payment
  /// and the real money coming back.
  bool get canFileWithoutChecking =>
      evidence == ReversalEvidence.sharedReference &&
      original.accountId != kUnknownAccountId;
}

String _opposite(String type) => type == 'Expense' ? 'Income' : 'Expense';

String _ref(String? value) => (value ?? '').trim();

/// Finds the row in [ledger] that [leg] reverses, or null when there is none.
///
/// Prefers a shared reference number over a match on the amount, and among
/// equally good candidates the one closest in time.
Reversal? findReversal({
  required ReversalLeg leg,
  required List<TransactionModel> ledger,
}) {
  if (leg.type != 'Income' && leg.type != 'Expense') return null;

  // An account nobody could name is not an account: two unplaced captures say
  // nothing about whether they touched the same card.
  if (leg.accountId == kUnknownAccountId) return null;

  final wanted = _opposite(leg.type);
  final ourRef = _ref(leg.reference);

  Reversal? best;
  Duration? bestGap;

  for (final other in ledger) {
    if (other.type != wanted) continue;
    if ((other.amount - leg.amount).abs() > 0.01) continue;

    // The whole point: one account, charged and credited back.
    if (other.accountId != leg.accountId) continue;

    // Already half of a transfer between two accounts, so already understood.
    if (other.destinationAccountId != null) continue;

    // Dropped during review, or an unfulfilled Pay Hub intent — neither
    // describes money that has actually moved.
    if (other.status == 'cancelled' || other.status == 'pending') continue;

    final theirRef = _ref(other.referenceNumber);
    final shared =
        ourRef.isNotEmpty && theirRef.isNotEmpty && ourRef == theirRef;

    // Two references that both exist and disagree are two different movements,
    // however alike the amounts look.
    if (ourRef.isNotEmpty && theirRef.isNotEmpty && !shared) continue;

    final gap = leg.timestamp.difference(other.timestamp).abs();
    final evidence = shared
        ? ReversalEvidence.sharedReference
        : ReversalEvidence.amountAndDirection;
    if (gap > (shared ? kReversalByReferenceWindow : kReversalByAmountWindow)) {
      continue;
    }

    // A shared reference beats any closer-in-time guess.
    final better = best == null ||
        (evidence == ReversalEvidence.sharedReference &&
            best.evidence != ReversalEvidence.sharedReference) ||
        (evidence == best.evidence && gap < bestGap!);
    if (!better) continue;

    best = Reversal(original: other, evidence: evidence);
    bestGap = gap;
  }

  return best;
}

/// What to put on both rows, so a month later it is clear why neither counts.
const String kReversalNote =
    'Charged and put straight back by the merchant. Both lines are on the '
    'statement, so both are kept, but together they moved no money.';

/// Every charge-and-reversal pair already sitting in [ledger].
///
/// The capture path catches these as they arrive; this is for rows recorded
/// before it did, and for a statement import, which arrives all at once rather
/// than one notification at a time.
///
/// Each row is used once: three identical charges and three identical credits
/// make three pairs, not nine.
List<({TransactionModel charge, TransactionModel credit})> reversalsIn(
  Iterable<TransactionModel> ledger, {
  bool requireSharedReference = true,
}) {
  final rows = ledger.toList()
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  final taken = <String>{};
  final pairs = <({TransactionModel charge, TransactionModel credit})>[];

  for (final row in rows) {
    if (row.type != 'Expense') continue;
    if (taken.contains(row.id)) continue;
    // [findReversal] refuses a dropped or unfulfilled row as the thing being
    // undone; the charge it is matched against has to clear the same bar.
    if (row.status == 'cancelled' || row.status == 'pending') continue;

    final found = findReversal(
      leg: ReversalLeg(
        // The charge is the leg; [findReversal] looks for the credit that
        // undoes it, which is the opposite direction on the same account.
        amount: row.amount,
        type: row.type,
        accountId: row.accountId,
        timestamp: row.timestamp,
        reference: row.referenceNumber,
      ),
      // The charge itself is not a candidate to undo itself, and a row already
      // spoken for belongs to the pair that claimed it.
      ledger: [
        for (final other in rows)
          if (other.id != row.id && !taken.contains(other.id)) other
      ],
    );
    if (found == null) continue;
    if (requireSharedReference && !found.canFileWithoutChecking) continue;

    // Only a credit posted at or after the charge undoes it.
    if (found.original.timestamp.isBefore(row.timestamp)) continue;

    taken..add(row.id)..add(found.original.id);
    pairs.add((charge: row, credit: found.original));
  }

  return pairs;
}
