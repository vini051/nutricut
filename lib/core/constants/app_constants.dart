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

  // Gemini AI defaults (3.5 generation)
  static const String defaultGeminiModel = 'gemini-3.5-flash-lite';
  static const List<String> suggestedGeminiModels = [
    'gemini-3.5-flash-lite',
    'gemini-3.5-flash',
    'gemini-3.5-pro',
  ];
  static const String geminiApiBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta/models';

  // Open Food Facts API (v2 barcode + Search-a-licious full-text + legacy Brazil fallback)
  static const String openFoodFactsBaseUrl =
      'https://world.openfoodfacts.org/api/v2/product';
  static const String openFoodFactsSearchHost = 'search.openfoodfacts.org';
  static const String openFoodFactsBrHost = 'br.openfoodfacts.org';
  static const String userAgent =
      'NutriCut/1.1.0 (Android; offline-first nutrition tracker)';

  // GitHub Sync defaults
  static const String githubApiBaseUrl = 'https://api.github.com';
  static const String defaultGithubBranch = 'main';
  static const String githubCustomFoodsPath = 'data/custom_foods.json';
  static const String githubSettingsPath = 'data/settings.json';
  static String githubMonthlyLogPath(String yearMonth) => 'logs/$yearMonth.json';

  // Local assets & SQLite
  static const String tacoAssetPath = 'assets/data/taco_base.json';
  static const String databaseFileName = 'nutricut.db';
  static const int databaseVersion = 6;
}
