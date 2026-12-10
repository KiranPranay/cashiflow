/// Why a captured payment is waiting to be checked.
///
/// A review inbox that only says "check this" makes the user re-derive what the
/// app was unsure about, every time, for every row. They cannot: the doubt
/// lives in fields the screen does not show. So the doubt is named here, in the
/// same words the user would use, and the notification it came from is put on
/// screen beside it — which together are the whole of what anyone needs to say
/// yes or no.
library;

import 'package:cashi_flow/domain/models/transaction_model.dart';

/// The placeholder account a capture lands on when the notification named no
/// account the user holds.
const String kUnknownAccountId = 'unknown_bank';

/// The placeholder category for a payment nothing could place.
const String kUnknownCategoryId = 'unknown_category';

/// The title given to a capture whose payee could not be read.
const String kUnknownPayeeTitle = 'Unknown Transfer';

/// One thing the app could not settle on its own.
class ReviewReason {
  const ReviewReason(this.summary, {required this.blocking});

  /// What is unresolved, in plain words.
  final String summary;

  /// Whether this has to be answered before the row can be filed. A guessed
  /// category is worth confirming but does not stop anything; a payment with
  /// no account cannot be filed at all, because there is no balance for it to
  /// move.
  final bool blocking;
}

/// Everything unresolved about [tx], most important first.
///
/// Empty means the capture is complete and is only here because nobody has
/// looked at it yet — which is itself worth saying, rather than leaving the
/// user hunting for a problem that is not there.
List<ReviewReason> reviewReasonsFor(TransactionModel tx) {
  final reasons = <ReviewReason>[];

  if (tx.accountId == kUnknownAccountId) {
    reasons.add(const ReviewReason(
      'The notification did not name an account you hold, so this is not on '
      'any balance yet.',
      blocking: true,
    ));
  }

  if (tx.type != 'Transfer' && tx.categoryId == kUnknownCategoryId) {
    reasons.add(const ReviewReason(
      'Nothing here said what this was for.',
      blocking: true,
    ));
  } else if (tx.categoryGuessed) {
    reasons.add(const ReviewReason(
      'The category is a guess. Correcting it teaches the keyword list, so the '
      'same payee is right next time.',
      blocking: false,
    ));
  }

  if (tx.title.trim().isEmpty || tx.title == kUnknownPayeeTitle) {
    reasons.add(const ReviewReason(
      'The payee could not be read out of the notification.',
      blocking: false,
    ));
  }

  if (tx.type == 'Transfer' && tx.isSelfTransfer) {
    reasons.add(const ReviewReason(
      'Two notifications were matched into one transfer between your own '
      'accounts. Worth a glance that they really are the same payment.',
      blocking: false,
    ));
  }

  return reasons;
}

/// True when nothing is missing and this row only needs a yes.
///
/// What makes a one-tap accept safe: there is an account for the money to move
/// on, and either a category or no need of one.
bool canAcceptAsIs(TransactionModel tx) =>
    !reviewReasonsFor(tx).any((r) => r.blocking);

/// A short line for the top of a review card.
String reviewHeadlineFor(TransactionModel tx) {
  final reasons = reviewReasonsFor(tx);
  if (reasons.isEmpty) return 'Found in a notification. Nothing looks wrong.';
  final blocking = reasons.where((r) => r.blocking).length;
  if (blocking == 0) return 'Found in a notification. Worth a glance.';
  return blocking == 1
      ? 'One thing is missing before this can be filed.'
      : '$blocking things are missing before this can be filed.';
}
