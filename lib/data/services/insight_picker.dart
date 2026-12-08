/// Asks the on-device model which observation My Spending should lead with.
///
/// The model never sees the ledger and never produces a figure. It is handed a
/// short list of headlines the app has already computed and asked to choose
/// one, with the reply constrained to the option keys so there is nothing to
/// parse. If it does not answer in time — or there is no engine configured at
/// all — the app's own ranking stands, so the card is never empty and never
/// waits on anything.
library;

import 'package:flutter/foundation.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/domain/spending_insights.dart';

/// How long the screen is prepared to wait.
///
/// Far below the cold-start budget on purpose: this is a nicety on a screen
/// the user is already reading, not a payment that must be recorded. A model
/// that has to load first simply misses its turn, and the app's own pick is
/// shown instead.
const Duration kInsightBudget = Duration(seconds: 6);

/// The observation to lead with, and whether the model chose it.
class LeadInsight {
  const LeadInsight(this.insight, {required this.chosenByModel});

  final SpendingInsight insight;

  /// True when the on-device model picked this one. Worth knowing so the UI can
  /// be honest about where the choice came from.
  final bool chosenByModel;
}

/// Picks the headline observation from [candidates], which must be ranked best
/// first. Returns null only when there is nothing to say.
Future<LeadInsight?> pickLeadInsight({
  required List<SpendingInsight> candidates,
  LocalAiBackend? backend,
  Duration timeout = kInsightBudget,
}) async {
  if (candidates.isEmpty) return null;

  final ours = candidates.first;
  // One candidate is not a choice, and two seconds of a model's time to
  // confirm the obvious is two seconds wasted.
  if (backend == null || candidates.length < 2) {
    return LeadInsight(ours, chosenByModel: false);
  }

  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildInsightPrompt(candidates),
    maxTokens: 12,
    timeout: timeout,
    choices: candidates.map((c) => c.id).toList(),
  );
  final theirs = matchInsightReply(reply, candidates);

  // The one line worth logging: what came back and whether it landed on
  // anything. Without it, a bad answer and no answer look identical.
  debugPrint('Lead insight: model said ${reply == null ? "nothing" : '"$reply"'} '
      '-> ${theirs?.id ?? "no match"}; app ranked ${ours.id} first');

  return theirs == null
      ? LeadInsight(ours, chosenByModel: false)
      : LeadInsight(theirs, chosenByModel: true);
}
