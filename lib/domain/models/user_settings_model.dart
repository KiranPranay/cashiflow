import 'package:hive/hive.dart';

part 'user_settings_model.g.dart';

@HiveType(typeId: 3)
class UserSettingsModel extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final Map<String, double> expectedIncomes;

  @HiveField(2)
  final String? baseBankAccountId;

  @HiveField(3)
  final bool onboardingCompleted;

  @HiveField(4)
  final DateTime? lastNotificationCleanup;

  /// Key for a cloud screening API, kept for platforms that have no on-device
  /// engine to fall back on.
  ///
  /// Android does not use it: screening runs entirely on the phone through
  /// [localAiBackend]. It stays in the model, and round-trips through backup,
  /// so an iOS or web build can hold a Gemini-style key in the same slot
  /// without a schema change and without the two platforms disagreeing about
  /// what a settings record looks like.
  @HiveField(5)
  final String? geminiApiKey;

  /// Name on the user's bank accounts. Used to recognise UPI payments the user
  /// made to themselves, which are Transfers rather than income.
  @HiveField(6)
  final String? accountHolderName;

  /// Which on-device engine sorts payments into categories: 'aicore',
  /// 'taracore', or null for the built-in rules alone. Nothing leaves the phone
  /// either way.
  @HiveField(7)
  final String? localAiBackend;

  /// The rate a third party charges for handling a payment, as a percentage.
  ///
  /// Stored so it does not have to be retyped on every charge, and so a fee
  /// that has crept up is visible against what was agreed. Null when no such
  /// arrangement has been recorded.
  /// The rate a third party charges for handling money, as a percentage.
  ///
  /// Stored so it does not have to be retyped, and so a fee that has crept up
  /// shows against what was agreed. Null when no such arrangement is recorded.
  @HiveField(8)
  final double? serviceChargeRate;

  /// Whether a backup carries the conversation history with the assistant.
  ///
  /// On by default, because a backup that restores everything except the
  /// conversations is a backup that loses something, and nobody would expect
  /// that. It is a switch rather than a rule because a transcript is a
  /// different kind of thing to a ledger: it is whatever the user typed, in
  /// their words, and a backup can travel to Drive. Somebody who wants the
  /// figures kept and the conversation not kept should be able to say so.
  ///
  /// The AI export ignores this entirely and never carries chat, whichever way
  /// it is set.
  @HiveField(9, defaultValue: true)
  final bool backupIncludesChat;

  UserSettingsModel({
    this.id = 'settings',
    this.expectedIncomes = const {'Salary': 0.0},
    this.baseBankAccountId,
    this.onboardingCompleted = false,
    this.lastNotificationCleanup,
    this.geminiApiKey,
    this.accountHolderName,
    this.localAiBackend,
    this.serviceChargeRate,
    this.backupIncludesChat = true,
  });

  UserSettingsModel copyWith({
    Map<String, double>? expectedIncomes,
    String? baseBankAccountId,
    bool? onboardingCompleted,
    DateTime? lastNotificationCleanup,
    String? geminiApiKey,
    String? accountHolderName,
    String? localAiBackend,
    bool clearLocalAiBackend = false,
    double? serviceChargeRate,
    bool clearServiceChargeRate = false,
    bool? backupIncludesChat,
  }) {
    return UserSettingsModel(
      id: id,
      expectedIncomes: expectedIncomes ?? this.expectedIncomes,
      baseBankAccountId: baseBankAccountId ?? this.baseBankAccountId,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      lastNotificationCleanup: lastNotificationCleanup ?? this.lastNotificationCleanup,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
      accountHolderName: accountHolderName ?? this.accountHolderName,
      localAiBackend:
          clearLocalAiBackend ? null : (localAiBackend ?? this.localAiBackend),
      serviceChargeRate: clearServiceChargeRate
          ? null
          : (serviceChargeRate ?? this.serviceChargeRate),
      backupIncludesChat: backupIncludesChat ?? this.backupIncludesChat,
    );
  }
}
