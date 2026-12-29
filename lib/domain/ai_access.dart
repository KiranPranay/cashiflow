/// Who, on this phone, may read the figures — and what they may read.
///
/// The five queries in [kAiQueryNames] are exposed to other apps through a
/// content provider. Android's own permission model is not enough on its own
/// here: a permission is granted once, at install, to an app the user may have
/// installed for an unrelated reason. A ledger deserves a second gate that the
/// user holds, can see the state of, and can shut.
///
/// So this file is that gate, and it is deliberately pure: no Hive, no
/// channels, no Flutter. A grant is a value. Whether a grant permits a read is
/// a function. Both are testable without a device, which matters more here than
/// anywhere else in the app.
library;

import 'ai_queries.dart' show kAiQueryNames;

/// The queries another app may be granted. The same five the assistant sees.
///
/// Tied to [kAiQueryNames] rather than copied: a query added there must be
/// granted explicitly before anything can read it, and a query removed there
/// must stop being grantable the moment it goes.
const List<String> kGrantableTools = kAiQueryNames;

/// Asking is free; reading is not. A request that has never been answered sits
/// here until the user opens the app and decides.
enum AccessState {
  /// The app asked and has not been answered. It is reading nothing.
  pending,

  /// The user said yes, to the tools named in the grant.
  allowed,

  /// The user said no. Kept rather than forgotten, so a refused app cannot
  /// re-ask its way into a prompt every few minutes.
  denied,
}

/// One app's standing with the gateway.
class AppGrant {
  const AppGrant({
    required this.package,
    required this.label,
    required this.state,
    this.tools = const <String>{},
    this.decidedAt,
    this.lastReadAt,
    this.reads = 0,
  });

  /// The calling package, as Android reports it. The identity that is checked.
  final String package;

  /// The app's own name, for showing the user. Taken from the package manager,
  /// which means the app chose it — treat it as a label, never as the identity.
  final String label;

  final AccessState state;

  /// Which of [kGrantableTools] this app may call. Empty unless [state] is
  /// [AccessState.allowed].
  final Set<String> tools;

  /// When the user allowed or refused it.
  final DateTime? decidedAt;

  /// When it last read something, and how often it has. Shown in Settings so a
  /// grant that is being used far more than expected is visible rather than
  /// quietly fine.
  final DateTime? lastReadAt;
  final int reads;

  bool get isAllowed => state == AccessState.allowed;

  /// Whether this app may call [tool] right now.
  ///
  /// Both halves matter. A grant for a tool that no longer exists permits
  /// nothing, and an allowed app with an empty tool set reads nothing — which
  /// is what revoking the last tool should mean.
  bool allows(String tool) =>
      isAllowed && tools.contains(tool) && kGrantableTools.contains(tool);

  AppGrant copyWith({
    String? label,
    AccessState? state,
    Set<String>? tools,
    DateTime? decidedAt,
    DateTime? lastReadAt,
    int? reads,
  }) =>
      AppGrant(
        package: package,
        label: label ?? this.label,
        state: state ?? this.state,
        tools: tools ?? this.tools,
        decidedAt: decidedAt ?? this.decidedAt,
        lastReadAt: lastReadAt ?? this.lastReadAt,
        reads: reads ?? this.reads,
      );

  Map<String, dynamic> toJson() => {
        'package': package,
        'label': label,
        'state': state.name,
        'tools': sortedTools(tools),
        if (decidedAt != null) 'decided_at': decidedAt!.toIso8601String(),
        if (lastReadAt != null) 'last_read_at': lastReadAt!.toIso8601String(),
        'reads': reads,
      };

  static AppGrant fromJson(Map<String, dynamic> json) => AppGrant(
        package: (json['package'] as String?) ?? '',
        label: (json['label'] as String?) ?? '',
        state: _stateNamed(json['state'] as String?),
        tools: toolsFrom(json['tools']),
        decidedAt: _parseTime(json['decided_at']),
        lastReadAt: _parseTime(json['last_read_at']),
        reads: _asInt(json['reads']),
      );
}

/// A request from an app with no standing yet: it called, and was turned away.
///
/// Held so the user can answer it later from Settings rather than having to
/// guess what an app wanted. The call itself already failed — nothing is
/// queued up to be served once a grant appears.
class AccessRequest {
  const AccessRequest({
    required this.package,
    required this.label,
    required this.tool,
    required this.askedAt,
    this.attempts = 1,
  });

  final String package;
  final String label;
  final String tool;

  /// When it last asked, not when it first did. The user wants to know whether
  /// this is live.
  final DateTime askedAt;

  final int attempts;

  Map<String, dynamic> toJson() => {
        'package': package,
        'label': label,
        'tool': tool,
        'asked_at': askedAt.toIso8601String(),
        'attempts': attempts,
      };

  static AccessRequest fromJson(Map<String, dynamic> json) => AccessRequest(
        package: (json['package'] as String?) ?? '',
        label: (json['label'] as String?) ?? '',
        tool: (json['tool'] as String?) ?? '',
        askedAt: _parseTime(json['asked_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
        attempts: _asInt(json['attempts'], or: 1),
      );
}

/// Drops anything that is not a real query, and sorts what is left.
///
/// Everything crossing the channel from Android has been through a string map,
/// so this is the one place a tool name is allowed to become trustworthy. A
/// name that is not in [kGrantableTools] is not an error to report; it is a
/// thing that cannot be granted, so it goes.
Set<String> toolsFrom(Object? raw) {
  if (raw is! Iterable) return const <String>{};
  final kept = <String>{};
  for (final item in raw) {
    if (item is String && kGrantableTools.contains(item)) kept.add(item);
  }
  return kept;
}

/// Tool names in the order [kGrantableTools] lists them, so a grant written
/// twice reads the same both times.
List<String> sortedTools(Set<String> tools) =>
    [for (final name in kGrantableTools) if (tools.contains(name)) name];

/// What an app gets told when it is not allowed to read something.
///
/// One sentence, no detail about what exists. It names the app's own package
/// so a developer reading a stack trace knows which app was refused, says what
/// to do about it, and says nothing at all about the ledger.
String refusalFor(String package, String tool) =>
    'Cashi Flow has not been given permission for $package to read $tool. '
    'Open Cashi Flow, then Settings, then App access to decide.';

AccessState _stateNamed(String? name) {
  for (final state in AccessState.values) {
    if (state.name == name) return state;
  }
  return AccessState.pending;
}

DateTime? _parseTime(Object? raw) {
  if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
  if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw);
  return null;
}

int _asInt(Object? raw, {int or = 0}) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw) ?? or;
  return or;
}
