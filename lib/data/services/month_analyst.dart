/// Puts a month's profile to the on-device model, once, and remembers the
/// answer.
///
/// The division of labour is the same one the category screener uses and for
/// the same reason. The app works out every figure, builds the advice around
/// those figures, and ranks it. The model reads the whole month — categories,
/// payees, time of day, needs against wants, whose money it was — and says
/// which single piece of advice fits it best. It cannot invent a number because
/// it is never asked for one, and its reply is constrained to the option keys.
///
/// If it is slow, absent or unrecognisable, the app's own ranking stands and
/// the user still gets true advice. That is what makes this safe to run on a
/// phone where the model may not be loaded.
library;

import 'package:flutter/foundation.dart';

import 'package:cashi_flow/data/services/local_ai.dart';
import 'package:cashi_flow/data/services/month_analysis_cache.dart';
import 'package:cashi_flow/domain/month_report.dart';
import 'package:cashi_flow/domain/spending_advice.dart';

/// How long the screen waits for the model.
///
/// Well short of a cold start on purpose. The user is already reading the
/// screen, so a model that has to load first misses its turn and the app's own
/// ranking is shown; the result is cached either way, so the next visit is
/// free rather than slow again.
const Duration kAnalysisBudget = Duration(seconds: 12);

/// A month, analysed.
class AnalysedMonth {
  const AnalysedMonth({
    required this.rating,
    required this.advice,
    required this.chosenByModel,
    required this.analysedAt,
    required this.fromCache,
  });

  final MonthRating rating;

  /// The advice to show, the lead first.
  final List<Advice> advice;

  /// True when the lead was the model's choice rather than the app's ranking.
  final bool chosenByModel;

  /// When the model was last asked. Null when it never has been.
  final DateTime? analysedAt;

  /// True when this came back without asking anything. Worth surfacing: it is
  /// the difference between a screen that costs battery and one that does not.
  final bool fromCache;

  Advice? get lead => advice.isEmpty ? null : advice.first;
}

/// Analyses the month [profile] describes.
///
/// Reads the cache first and only consults the model when the month's figures
/// have changed since it was last asked. Pass [force] to ask again anyway,
/// which is what the "Analyse again" action does.
Future<AnalysedMonth> analyseMonth({
  required MonthProfile profile,
  required MonthAnalysisCache cache,
  LocalAiBackend? backend,
  bool force = false,
  Duration timeout = kAnalysisBudget,
}) async {
  final rating = rateMonth(profile);
  final candidates = adviceFor(profile);
  final monthKey = monthKeyOf(profile.overview.month);

  if (candidates.isEmpty) {
    return AnalysedMonth(
      rating: rating,
      advice: const [],
      chosenByModel: false,
      analysedAt: null,
      fromCache: false,
    );
  }

  final fingerprint = monthFingerprint(profile, backendId: backend?.id);

  if (!force) {
    final cached = await cache.read(monthKey);
    if (cached != null && cached.fingerprint == fingerprint) {
      final picked = _promote(candidates, cached.pickedId);
      return AnalysedMonth(
        rating: rating,
        advice: picked.advice,
        chosenByModel: picked.moved,
        analysedAt: cached.analysedAt,
        fromCache: true,
      );
    }
  }

  // Nothing to choose between, or nothing to choose with: the app's ranking is
  // the answer, and it is still cached so this is not reconsidered until the
  // month changes.
  if (backend == null || candidates.length < 2) {
    await cache.write(
        monthKey,
        CachedAnalysis(
          fingerprint: fingerprint,
          pickedId: null,
          analysedAt: DateTime.now(),
        ));
    return AnalysedMonth(
      rating: rating,
      advice: candidates,
      chosenByModel: false,
      analysedAt: null,
      fromCache: false,
    );
  }

  final reply = await LocalAi.generate(
    backend: backend,
    prompt: buildAnalysisPrompt(profile, candidates),
    // Enough for the longest option key and nothing more.
    maxTokens: 12,
    timeout: timeout,
    choices: candidates.map((c) => c.id).toList(),
  );
  final chosen = matchAdviceReply(reply, candidates);

  // The one line worth logging: what came back and whether it landed on
  // anything. Without it, a bad answer and no answer look identical.
  debugPrint('Month $monthKey: model said '
      '${reply == null ? "nothing" : '"$reply"'} -> '
      '${chosen?.id ?? "no match"}; app ranked ${candidates.first.id} first');

  final analysedAt = DateTime.now();
  await cache.write(
      monthKey,
      CachedAnalysis(
        fingerprint: fingerprint,
        pickedId: chosen?.id,
        analysedAt: analysedAt,
      ));

  final picked = _promote(candidates, chosen?.id);
  return AnalysedMonth(
    rating: rating,
    advice: picked.advice,
    chosenByModel: picked.moved,
    analysedAt: chosen == null ? null : analysedAt,
    fromCache: false,
  );
}

/// Moves [id] to the front of [candidates], keeping the app's ranking for the
/// rest. Returns whether anything actually moved, which is the only honest
/// basis for telling the user the model chose this.
({List<Advice> advice, bool moved}) _promote(
    List<Advice> candidates, String? id) {
  if (id == null) return (advice: candidates, moved: false);
  final index = candidates.indexWhere((c) => c.id == id);
  if (index <= 0) {
    // Not found, or already where the app had put it.
    return (advice: candidates, moved: false);
  }
  final reordered = [
    candidates[index],
    ...candidates.where((c) => c.id != id),
  ];
  return (advice: reordered, moved: true);
}
