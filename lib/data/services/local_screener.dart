/// A second opinion on what a notification is, from the model on the device.
///
/// The rules in [notification_rules] decide this on their own and do it well:
/// against 81 hand-labelled captures they reject 41 of 49 adverts with no false
/// accepts and take 29 of 32 real payments. What they cannot do is read. Two
/// kinds of mistake are left over, and both need something that understands the
/// sentence rather than the words in it:
///
///  * a message where a payment verb and a sales pitch both fire, which the
///    rules can only call undecided — so it sits in the inbox, and the adverts
///    among them are what "promotional goes in" means;
///  * a real payment phrased in words no accept pattern knows, in a message
///    that also says "invoice" or "order" — thrown away unseen.
///
/// The first model to be offered on this device could not help: a 0.5B model
/// called every advert a payment, which is why this job was kept away from it.
/// A reasoning model can, so it is asked — under bounds it cannot talk its way
/// out of:
///
///  * It is never asked about a capture the rules called a payment. That
///    verdict stands, and its zero-false-accept record is not put at risk.
///  * It may drop an undecided capture, which is reversible from the inbox.
///  * It may appeal a capture the rules threw away, and only as far as the
///    review inbox — never straight into the ledger.
///  * It may not appeal a hard veto (see [isHardVeto]), where the text itself
///    says no money moved, nor a message with no amount in it.
///
/// So the worst a wrong answer can do is put one more row in front of the user,
/// or take one away that they can put back. Everything it decides is written
/// down in the row's own words, so the inbox can say why something is there.
library;

import 'package:flutter/foundation.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/data/services/local_ai.dart';

/// What the model may answer. Constrained to these strings on the Tara Core
/// side, so the reply needs no parsing — but it is parsed forgivingly anyway,
/// since a backend without grammar support will pad it.
enum ScreenKind {
  /// Money has already left or arrived in one of the user's accounts.
  completedPayment('a completed payment'),

  /// An advert, an offer, a reward, a sales pitch.
  promotion('an advert or offer'),

  /// A bill or instalment that is only due, or a request to pay.
  reminder('a reminder to pay something'),

  /// An attempt that did not go through, or has not yet.
  failedOrPending('a payment that did not go through'),

  /// Anything else: a delivery update, a statement, a chat message.
  somethingElse('not about a payment at all');

  const ScreenKind(this.label);

  /// The wording offered to the model and shown back to the user, so the two
  /// can never drift apart.
  final String label;
}

/// The options, in the order they are offered.
List<String> get kScreenChoices => [for (final k in ScreenKind.values) k.label];

/// The question put to the model.
///
/// One turn, one question, the options spelled out and the answer required to
/// be one of them — the same shape the category prompt uses, for the same
/// reason. The message is given whole and unaltered: the wording is the
/// evidence, and trimming it is how the useful half gets lost.
String buildScreeningPrompt(String text) {
  final buffer = StringBuffer()
    ..writeln('Read this notification from an Indian bank or payment app.')
    ..writeln('Decide what it is. Money that has already moved out of or into '
        'the account is a completed payment. An offer, a reward, a reminder, '
        'a delivery update or a failed attempt is not.')
    ..writeln('Answer with one option exactly as written.')
    ..writeln();
  for (final choice in kScreenChoices) {
    buffer.writeln('- $choice');
  }
  buffer
    ..writeln()
    ..writeln('Notification:')
    ..writeln(text.trim())
    ..writeln()
    ..write('Answer:');
  return buffer.toString();
}

/// What the model said, or null when it said nothing usable — which must be
/// treated as no opinion, never as a verdict.
ScreenKind? matchScreeningReply(String? reply) {
  final answer = reply?.trim().toLowerCase();
  if (answer == null || answer.isEmpty) return null;
  for (final kind in ScreenKind.values) {
    if (answer == kind.label) return kind;
  }
  for (final kind in ScreenKind.values) {
    if (answer.contains(kind.label)) return kind;
  }
  return null;
}

/// What to do with a capture once the model has spoken.
enum ScreenAction {
  /// Leave the rules' own conclusion alone.
  unchanged,

  /// Do not record it. An undecided capture the model read as an advert.
  drop,

  /// Record it, but in the review inbox: either an undecided capture the model
  /// agreed was a payment, or one the rules threw away and it disagreed with.
  review,
}

/// The decision, and the sentence that goes on the row explaining it.
class ScreeningDecision {
  const ScreeningDecision(this.action, {this.note});

  final ScreenAction action;

  /// Written in the user's terms and kept on the transaction, so the inbox can
  /// say why a row is in front of them instead of leaving them to guess.
  final String? note;

  static const unchanged = ScreeningDecision(ScreenAction.unchanged);
}

/// Whether the model is worth asking about this capture at all.
///
/// Asking costs a second or two of a phone's battery, so it is only asked where
/// its answer could change something: an undecided capture, or one thrown away
/// by a soft veto that still named an amount.
bool worthAsking({
  required ScreenVerdict verdict,
  required String? rejectReason,
  required bool hasAmount,
}) {
  if (verdict == ScreenVerdict.transaction) return false;
  if (verdict == ScreenVerdict.unsure) return true;
  return hasAmount && !isHardVeto(rejectReason);
}

/// Applies the model's reading within its bounds. See the library comment for
/// what those are and why.
ScreeningDecision decideWithModel({
  required ScreenVerdict verdict,
  required String? rejectReason,
  required bool hasAmount,
  required ScreenKind? kind,
}) {
  if (kind == null) return ScreeningDecision.unchanged;
  if (!worthAsking(
      verdict: verdict, rejectReason: rejectReason, hasAmount: hasAmount)) {
    return ScreeningDecision.unchanged;
  }

  if (verdict == ScreenVerdict.unsure) {
    if (kind == ScreenKind.completedPayment) {
      // Still the inbox, not the ledger. The capture is undecided because a
      // payment verb and a sales pitch both fired, and one model agreeing with
      // one half of that is not the same as the rules being sure. What it buys
      // is a row the user can accept in one tap with the reason in front of
      // them.
      return const ScreeningDecision(ScreenAction.review,
          note: 'Tara Core read this as a completed payment.');
    }
    return ScreeningDecision(ScreenAction.drop,
        note: 'Dropped: Tara Core read this as ${kind.label}.');
  }

  // Thrown away by a soft veto. Only an outright reading of it as a payment
  // brings it back, and only as far as the inbox.
  if (kind == ScreenKind.completedPayment) {
    return const ScreeningDecision(ScreenAction.review,
        note: 'The rules read this as an advert, but Tara Core read it as a '
            'completed payment, so it is here to be checked rather than '
            'thrown away.');
  }
  return ScreeningDecision.unchanged;
}

/// Whether a capture already waiting to be checked would be thrown away if it
/// arrived today.
///
/// The same judgement as [decideWithModel], asked the other way round, for
/// going back over an inbox filled by an older version of this screening. The
/// rules' own rejection stands unless the model reads it as a payment; an
/// undecided capture is dropped only when the model says outright what else it
/// is.
bool wouldBeDroppedNow({
  required ScreenVerdict verdict,
  required String? rejectReason,
  required bool hasAmount,
  required ScreenKind? kind,
}) {
  if (verdict == ScreenVerdict.transaction) return false;
  final decision = decideWithModel(
    verdict: verdict,
    rejectReason: rejectReason,
    hasAmount: hasAmount,
    kind: kind,
  );
  if (verdict == ScreenVerdict.rejected) {
    return decision.action != ScreenAction.review;
  }
  return decision.action == ScreenAction.drop;
}

/// What the model reads this notification as, or null when it could not say.
///
/// Never throws and never waits beyond its budget: a slow or missing answer is
/// no answer, and the rules' own conclusion stands.
Future<ScreenKind?> readWithModel({
  required String text,
  LocalAiBackend? backend,
  Duration? timeout,
}) async {
  if (backend == null) return null;
  final clean = normalizeNotificationText(text);
  if (clean.isEmpty) return null;
  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildScreeningPrompt(clean),
    // Long enough for the longest option and nothing more. A reasoning model
    // given room writes its reasoning out instead of answering.
    maxTokens: 12,
    timeout: timeout,
    choices: kScreenChoices,
  );
  final kind = matchScreeningReply(reply);
  debugPrint(
      'Screening "${clean.length > 60 ? clean.substring(0, 60) : clean}": '
      'model said ${reply == null ? "nothing" : '"$reply"'} -> '
      '${kind?.name ?? "no match"}');
  return kind;
}

/// Asks the model what [rawTitle] and [rawText] are, and applies its answer
/// within the bounds set out at the top of this file.
Future<ScreeningDecision> screenWithModel({
  required String rawTitle,
  required String rawText,
  required ScreenVerdict verdict,
  required String? rejectReason,
  required bool hasAmount,
  LocalAiBackend? backend,
  Duration? timeout,
}) async {
  if (backend == null) return ScreeningDecision.unchanged;
  if (!worthAsking(
      verdict: verdict, rejectReason: rejectReason, hasAmount: hasAmount)) {
    return ScreeningDecision.unchanged;
  }

  final kind = await readWithModel(
    text: '$rawTitle $rawText',
    backend: backend,
    timeout: timeout,
  );
  return decideWithModel(
    verdict: verdict,
    rejectReason: rejectReason,
    hasAmount: hasAmount,
    kind: kind,
  );
}
