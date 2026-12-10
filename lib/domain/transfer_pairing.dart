/// Recognising the two halves of one transfer between the user's own accounts.
///
/// Moving money between two accounts you own is announced twice: the bank says
/// Rs.100 left, the wallet or the other bank says Rs.100 arrived. Recorded as
/// two rows the money looks both spent and earned, and the same movement asks
/// to be checked twice.
///
/// Three things went wrong with the first attempt at joining them, and all
/// three are decided here rather than inside the notification service, so they
/// can be argued with in a test:
///
///  * **The second leg was dropped as a duplicate.** Both halves of a UPI
///    transfer usually carry the *same* reference number, and the duplicate
///    check only asked whether that reference had been seen — not in which
///    direction. So the arriving half was discarded, and the transfer stayed a
///    one-sided expense. A shared reference is now the strongest reason to pair
///    two captures, not a reason to throw one away.
///  * **Ten minutes was not long enough.** The bank's SMS and the other bank's
///    email can be hours apart.
///  * **A leg whose bank could not be read never paired at all.** One
///    unrecognised account is worth joining to a known one: one row to correct
///    beats two rows that double-count.
library;

import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/review_reasons.dart' show kUnknownAccountId;

/// How far apart the two halves may be posted when they share a reference
/// number. A shared reference is near-conclusive on its own, so the window only
/// has to be longer than the slowest delivery.
const Duration kPairByReferenceWindow = Duration(hours: 48);

/// How far apart they may be when there is no shared reference to go on, and
/// the match rests on the amount and the opposite direction alone.
const Duration kPairByAmountWindow = Duration(hours: 1);

/// What the two captures were matched on. The difference decides whether the
/// result can be filed or has to be checked first.
enum PairEvidence {
  /// Both captures name the same reference number: the bank's own statement
  /// that this is one movement.
  sharedReference,

  /// Same amount, opposite directions, two different accounts, close in time.
  /// Convincing, but circumstantial.
  amountAndDirection,
}

/// One half of a transfer, as just captured.
class TransferLeg {
  const TransferLeg({
    required this.amount,
    required this.type,
    required this.accountId,
    required this.timestamp,
    this.reference,
  });

  final double amount;

  /// `Income` or `Expense`. Anything else cannot be half of a transfer.
  final String type;

  /// The account this half landed on, or [kUnknownAccountId] when the
  /// notification named no account the user holds.
  final String accountId;

  final DateTime timestamp;
  final String? reference;
}

/// A capture that is the other half of [TransferLeg], and why we think so.
class TransferPair {
  const TransferPair({
    required this.other,
    required this.evidence,
    required this.legAccountId,
  });

  /// The row already in the ledger that this leg belongs with.
  final TransactionModel other;

  final PairEvidence evidence;

  /// The account the newly captured half landed on.
  final String legAccountId;

  /// Whether the match is good enough to file without being checked.
  ///
  /// Only a shared reference between two accounts the app could place is: a
  /// transfer still moves two balances, so a wrong pair misstates both. A match
  /// made on the amount alone, or one with an account nobody could name, goes
  /// to the review inbox where the notifications behind it are on screen.
  bool get canFileWithoutChecking =>
      evidence == PairEvidence.sharedReference &&
      other.accountId != kUnknownAccountId &&
      legAccountId != kUnknownAccountId;
}

String _opposite(String type) => type == 'Expense' ? 'Income' : 'Expense';

String _ref(String? value) => (value ?? '').trim();

/// Finds the capture already in [ledger] that [leg] is the other half of, or
/// null when there is none.
///
/// Prefers a shared reference number over a match on the amount, and among
/// equally good candidates the one closest in time.
TransferPair? findTransferPair({
  required TransferLeg leg,
  required List<TransactionModel> ledger,
}) {
  if (leg.type != 'Income' && leg.type != 'Expense') return null;

  final wanted = _opposite(leg.type);
  final ourRef = _ref(leg.reference);

  TransferPair? best;
  Duration? bestGap;

  for (final other in ledger) {
    if (other.type != wanted) continue;
    if ((other.amount - leg.amount).abs() > 0.01) continue;

    // A row the user has already turned into a transfer by hand, or one the app
    // paired earlier, is finished business.
    if (other.destinationAccountId != null) continue;

    // Dropped during review, or still an unfulfilled Pay Hub intent — neither
    // describes money that has actually moved.
    if (other.status == 'cancelled' || other.status == 'pending') continue;

    // The same account cannot be both where the money left and where it
    // arrived. Two unplaced captures are the exception: there is nothing to
    // learn from joining one unknown account to itself.
    if (other.accountId == leg.accountId) continue;
    if (other.accountId == kUnknownAccountId &&
        leg.accountId == kUnknownAccountId) {
      continue;
    }

    final theirRef = _ref(other.referenceNumber);
    final shared =
        ourRef.isNotEmpty && theirRef.isNotEmpty && ourRef == theirRef;

    // Two references that both exist and disagree are two different payments,
    // however alike the amounts look. This is the one case where the old
    // amount-and-window rule could pair unrelated money.
    if (ourRef.isNotEmpty && theirRef.isNotEmpty && !shared) continue;

    final gap = leg.timestamp.difference(other.timestamp).abs();
    final evidence =
        shared ? PairEvidence.sharedReference : PairEvidence.amountAndDirection;
    final window =
        shared ? kPairByReferenceWindow : kPairByAmountWindow;
    if (gap > window) continue;

    // A shared reference beats any closer-in-time guess.
    final better = best == null ||
        (evidence == PairEvidence.sharedReference &&
            best.evidence != PairEvidence.sharedReference) ||
        (evidence == best.evidence && gap < bestGap!);
    if (!better) continue;

    best = TransferPair(
        other: other, evidence: evidence, legAccountId: leg.accountId);
    bestGap = gap;
  }

  return best;
}

/// Whether a capture carrying [reference] is a re-post of [existing], rather
/// than the other half of the same transfer.
///
/// Both halves of a UPI transfer carry one reference, so a reference that has
/// been seen before is only a duplicate if it was seen going the *same* way.
/// Treating it as a duplicate regardless is how the arriving half of a transfer
/// used to disappear.
bool referenceMeansDuplicate({
  required TransactionModel existing,
  required String type,
}) {
  if (existing.type == _opposite(type) &&
      existing.destinationAccountId == null &&
      existing.status != 'cancelled') {
    return false;
  }
  return true;
}

/// The notification text for a merged transfer: both halves, in the order they
/// were posted, so the review inbox can show the evidence for each side.
String? mergedSourceText(String? first, String? second) {
  final a = (first ?? '').trim();
  final b = (second ?? '').trim();
  if (a.isEmpty) return b.isEmpty ? null : b;
  if (b.isEmpty) return a;
  if (a == b) return a;
  return '$a\n\n$b';
}
