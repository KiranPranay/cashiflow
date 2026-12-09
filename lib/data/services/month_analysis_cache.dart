/// Remembers what the on-device model said about a month, so it is asked once.
///
/// Asking costs seconds of CPU and a model load. Without this, every trip to My
/// Spending — including swiping back to it, or stepping through months and back
/// again — paid that cost from the battery to be told the same thing. The model
/// now runs when a month's figures change and at no other time.
///
/// Stored in shared preferences rather than Hive on purpose: this is a cache,
/// not the user's data. Losing it costs one re-analysis, so it does not deserve
/// a Hive type, a migration, or a place in the backup.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What was decided about one month, and the state of the data it was decided
/// from.
@immutable
class CachedAnalysis {
  const CachedAnalysis({
    required this.fingerprint,
    required this.pickedId,
    required this.analysedAt,
  });

  /// The month's figures as they stood. Anything else means this is stale.
  final String fingerprint;

  /// The advice the model chose, or null when it was never asked or did not
  /// answer. Null is cached too: a model that stayed silent should not be
  /// asked again until the month changes.
  final String? pickedId;

  final DateTime analysedAt;

  Map<String, dynamic> toJson() => {
        'fingerprint': fingerprint,
        'pickedId': pickedId,
        'analysedAt': analysedAt.toIso8601String(),
      };

  static CachedAnalysis? fromJson(Map<String, dynamic> json) {
    final fingerprint = json['fingerprint'];
    final analysedAt = DateTime.tryParse(json['analysedAt'] as String? ?? '');
    if (fingerprint is! String || analysedAt == null) return null;
    final picked = json['pickedId'];
    return CachedAnalysis(
      fingerprint: fingerprint,
      pickedId: picked is String ? picked : null,
      analysedAt: analysedAt,
    );
  }
}

/// Where a month's analysis is kept between visits.
abstract class MonthAnalysisCache {
  Future<CachedAnalysis?> read(String monthKey);
  Future<void> write(String monthKey, CachedAnalysis analysis);
  Future<void> clear(String monthKey);
}

/// The real one.
class PrefsMonthAnalysisCache implements MonthAnalysisCache {
  /// Versioned, so a change to what is stored cannot be misread as a hit by a
  /// build that expects a different shape.
  static const String _prefix = 'month_analysis_v1_';

  String _key(String monthKey) => '$_prefix$monthKey';

  @override
  Future<CachedAnalysis?> read(String monthKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(monthKey));
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return CachedAnalysis.fromJson(decoded);
    } catch (e) {
      // A cache that cannot be read is a cache miss, never an error the user
      // has to see.
      debugPrint('Could not read the analysis for $monthKey: $e');
      return null;
    }
  }

  @override
  Future<void> write(String monthKey, CachedAnalysis analysis) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(monthKey), jsonEncode(analysis.toJson()));
    } catch (e) {
      debugPrint('Could not store the analysis for $monthKey: $e');
    }
  }

  @override
  Future<void> clear(String monthKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key(monthKey));
    } catch (e) {
      debugPrint('Could not clear the analysis for $monthKey: $e');
    }
  }
}

/// Keeps the analysis in memory only. Used by tests, and the fallback when
/// preferences are unavailable.
class InMemoryMonthAnalysisCache implements MonthAnalysisCache {
  final Map<String, CachedAnalysis> _store = {};

  @override
  Future<CachedAnalysis?> read(String monthKey) async => _store[monthKey];

  @override
  Future<void> write(String monthKey, CachedAnalysis analysis) async {
    _store[monthKey] = analysis;
  }

  @override
  Future<void> clear(String monthKey) async => _store.remove(monthKey);
}
