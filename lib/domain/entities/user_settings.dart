import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/constants/app_constants.dart';

/// User nutritional goals and non-secret configuration.
/// Sensitive secrets (`GEMINI_API_KEY` and `GITHUB_PAT`) are NEVER stored here;
/// they live exclusively in hardware-backed `FlutterSecureStorage`.
class UserSettings {
  final int dailyKcalGoal;
  final int proteinPct;
  final int carbsPct;
  final int fatPct;
  final ThemeMode themeMode;
  final String geminiModel;
  final String githubOwner;
  final String githubRepo;
  final String githubBranch;
  final bool onboardingDismissed;
  final DateTime updatedAt;

  const UserSettings({
    this.dailyKcalGoal = AppConstants.defaultDailyKcal,
    this.proteinPct = AppConstants.defaultProteinPct,
    this.carbsPct = AppConstants.defaultCarbsPct,
    this.fatPct = AppConstants.defaultFatPct,
    this.themeMode = ThemeMode.dark,
    this.geminiModel = AppConstants.defaultGeminiModel,
    this.githubOwner = '',
    this.githubRepo = '',
    this.githubBranch = AppConstants.defaultGithubBranch,
    this.onboardingDismissed = false,
    required this.updatedAt,
  });

  factory UserSettings.defaults() => UserSettings(
        updatedAt: DateTime.utc(2026, 1, 1),
      );

  /// 1g protein = 4 kcal -> e.g. 2180 * 0.30 / 4 = 163.5g (~164g)
  double get proteinGoalGrams => (dailyKcalGoal * (proteinPct / 100.0)) / 4.0;

  /// 1g carbs = 4 kcal -> e.g. 2180 * 0.45 / 4 = 245.25g (~245g)
  double get carbsGoalGrams => (dailyKcalGoal * (carbsPct / 100.0)) / 4.0;

  /// 1g fat = 9 kcal -> e.g. 2180 * 0.25 / 9 = 60.55g (~61g)
  double get fatGoalGrams => (dailyKcalGoal * (fatPct / 100.0)) / 9.0;

  int get macroPctSum => proteinPct + carbsPct + fatPct;

  bool get hasGithubRepoConfigured =>
      githubOwner.trim().isNotEmpty && githubRepo.trim().isNotEmpty;

  UserSettings copyWith({
    int? dailyKcalGoal,
    int? proteinPct,
    int? carbsPct,
    int? fatPct,
    ThemeMode? themeMode,
    String? geminiModel,
    String? githubOwner,
    String? githubRepo,
    String? githubBranch,
    bool? onboardingDismissed,
    DateTime? updatedAt,
  }) {
    return UserSettings(
      dailyKcalGoal: dailyKcalGoal ?? this.dailyKcalGoal,
      proteinPct: proteinPct ?? this.proteinPct,
      carbsPct: carbsPct ?? this.carbsPct,
      fatPct: fatPct ?? this.fatPct,
      themeMode: themeMode ?? this.themeMode,
      geminiModel: geminiModel ?? this.geminiModel,
      githubOwner: githubOwner ?? this.githubOwner,
      githubRepo: githubRepo ?? this.githubRepo,
      githubBranch: githubBranch ?? this.githubBranch,
      onboardingDismissed: onboardingDismissed ?? this.onboardingDismissed,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Synced payload for `/data/settings.json` (strictly non-secret nutritional goals & model).
  Map<String, dynamic> toSyncJson() => {
        'daily_kcal_goal': dailyKcalGoal,
        'protein_pct': proteinPct,
        'carbs_pct': carbsPct,
        'fat_pct': fatPct,
        'gemini_model': geminiModel,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  /// Merges remote nutritional goals into local settings while preserving local
  /// GitHub repo info & device theme preference.
  UserSettings mergeFromSyncJson(Map<String, dynamic> json) {
    final remoteUpdated =
        DateTime.tryParse((json['updated_at'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    if (!remoteUpdated.isAfter(updatedAt)) return this;
    return copyWith(
      dailyKcalGoal:
          (json['daily_kcal_goal'] as num?)?.toInt() ?? dailyKcalGoal,
      proteinPct: (json['protein_pct'] as num?)?.toInt() ?? proteinPct,
      carbsPct: (json['carbs_pct'] as num?)?.toInt() ?? carbsPct,
      fatPct: (json['fat_pct'] as num?)?.toInt() ?? fatPct,
      geminiModel: (json['gemini_model'] as String?)?.trim().isNotEmpty == true
          ? (json['gemini_model'] as String).trim()
          : geminiModel,
      updatedAt: remoteUpdated,
    );
  }

  Map<String, dynamic> toLocalDbMap() => {
        'id': 1,
        'daily_kcal_goal': dailyKcalGoal,
        'protein_pct': proteinPct,
        'carbs_pct': carbsPct,
        'fat_pct': fatPct,
        'theme_mode': themeMode.name,
        'gemini_model': geminiModel,
        'github_owner': githubOwner,
        'github_repo': githubRepo,
        'github_branch': githubBranch,
        'onboarding_dismissed': onboardingDismissed ? 1 : 0,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  factory UserSettings.fromLocalDbMap(Map<String, dynamic> map) {
    final themeName = map['theme_mode'] as String?;
    final theme = ThemeMode.values.firstWhere(
      (m) => m.name == themeName,
      orElse: () => ThemeMode.dark,
    );
    return UserSettings(
      dailyKcalGoal: (map['daily_kcal_goal'] as num?)?.toInt() ??
          AppConstants.defaultDailyKcal,
      proteinPct: (map['protein_pct'] as num?)?.toInt() ??
          AppConstants.defaultProteinPct,
      carbsPct: (map['carbs_pct'] as num?)?.toInt() ??
          AppConstants.defaultCarbsPct,
      fatPct:
          (map['fat_pct'] as num?)?.toInt() ?? AppConstants.defaultFatPct,
      themeMode: theme,
      geminiModel: (map['gemini_model'] as String?) ??
          AppConstants.defaultGeminiModel,
      githubOwner: (map['github_owner'] as String?) ?? '',
      githubRepo: (map['github_repo'] as String?) ?? '',
      githubBranch: (map['github_branch'] as String?) ??
          AppConstants.defaultGithubBranch,
      onboardingDismissed: ((map['onboarding_dismissed'] as num?) ?? 0) == 1,
      updatedAt: DateTime.tryParse((map['updated_at'] as String?) ?? '') ??
          DateTime.utc(2026, 1, 1),
    );
  }
}
