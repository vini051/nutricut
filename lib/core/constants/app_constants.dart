/// Application-wide immutable constants and default cutting diet targets.
class AppConstants {
  AppConstants._();

  static const String appName = 'NutriCut';
  static const String appSubtitle = 'Rastreamento Nutricional Local-First';

  // Default cutting goals
  static const int defaultDailyKcal = 2180;
  static const int defaultProteinPct = 30;
  static const int defaultCarbsPct = 45;
  static const int defaultFatPct = 25;

  // Gemini AI defaults
  static const String defaultGeminiModel = 'gemini-2.5-flash';
  static const List<String> suggestedGeminiModels = [
    'gemini-2.5-flash',
    'gemini-2.5-pro',
    'gemini-2.0-flash',
  ];
  static const String geminiApiBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta/models';

  // Open Food Facts API (v2)
  static const String openFoodFactsBaseUrl =
      'https://world.openfoodfacts.org/api/v2/product';
  static const String userAgent = 'NutriCut/1.0 (Flutter Local-First Nutrition Tracker)';

  // GitHub Sync defaults
  static const String githubApiBaseUrl = 'https://api.github.com';
  static const String defaultGithubBranch = 'main';
  static const String githubCustomFoodsPath = 'data/custom_foods.json';
  static const String githubSettingsPath = 'data/settings.json';
  static String githubMonthlyLogPath(String yearMonth) => 'logs/$yearMonth.json';

  // Local assets & SQLite
  static const String tacoAssetPath = 'assets/data/taco_base.json';
  static const String databaseFileName = 'nutricut.db';
  static const int databaseVersion = 1;
}
