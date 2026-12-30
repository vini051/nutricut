import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/gemini_service.dart';
import 'package:nutricut/data/remote/github_sync_service.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';
import 'package:nutricut/domain/repositories/saved_meal_repository.dart';
import 'package:nutricut/domain/services/recipe_nutrition_calculator.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/home/home_screen.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';
import 'package:nutricut/presentation/widgets/audio_recording_sheet.dart';
import 'package:nutricut/presentation/widgets/nutrition_label_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

class _FakeSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGeminiApiKey() async => 'AIzaSyFakeRecipeTestKey000000';

  @override
  Future<String?> getGithubPat() async => 'github_pat_fake_recipe_test';

  @override
  Future<bool> hasGeminiApiKey() async => true;

  @override
  Future<bool> hasGithubPat() async => true;
}

class _InMemorySettingsRepo extends SettingsRepositoryImpl {
  UserSettings _stored = UserSettings.defaults();
  _InMemorySettingsRepo() : super(AppDatabase());

  @override
  Future<UserSettings> loadSettings() async => _stored;

  @override
  Future<void> saveSettings(UserSettings settings) async {
    _stored = settings;
  }

  @override
  Future<void> saveFromSync(UserSettings settings) async {
    _stored = settings;
  }
}

class _NoOpSyncController extends SyncController {
  int pushCalls = 0;

  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {
    pushCalls++;
  }
}

class _InMemoryFoodRepo implements FoodRepository {
  final List<FoodItem> foods;

  _InMemoryFoodRepo(List<FoodItem> initial) : foods = List.of(initial);

  @override
  Future<int> countFoods() async => foods.where((f) => !f.isDeleted).length;

  @override
  Future<FoodItem?> findByBarcode(String barcode) async {
    for (final f in foods) {
      if (!f.isDeleted && f.barcode == barcode) return f;
    }
    return null;
  }

  @override
  Future<FoodItem?> findById(String id) async {
    for (final f in foods) {
      if (f.id == id) return f;
    }
    return null;
  }

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async {
    return foods
        .where(
          (f) => f.source != FoodSource.taco && (includeDeleted || !f.isDeleted),
        )
        .toList();
  }

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async => const [];

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {
    foods.removeWhere((f) => ids.contains(f.id));
  }

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveFood(FoodItem item) async {
    foods.removeWhere((f) => f.id == item.id);
    foods.add(item);
  }

  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final scored = await searchFoodsScored(query, limit: limit, filter: filter);
    return scored.map((e) => e.item).toList();
  }

  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final q = query.trim().toLowerCase();
    final filtered = foods.where((f) {
      if (f.isDeleted) return false;
      if (filter == FoodSourceFilter.taco && f.source != FoodSource.taco) {
        return false;
      }
      if (filter == FoodSourceFilter.custom && f.source == FoodSource.taco) {
        return false;
      }
      if (q.isNotEmpty && !f.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();

    if (q.isEmpty && filter == FoodSourceFilter.custom) {
      filtered.sort(
        (a, b) => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      );
    }

    return [
      for (final f in filtered.take(limit))
        ScoredFoodItem(item: f, rawScore: 10, matchScore: 1.0),
    ];
  }

  @override
  Future<void> softDeleteFood(String id) async {
    foods.removeWhere((f) => f.id == id);
  }

  @override
  Future<void> upsertMany(List<FoodItem> items) async {
    for (final item in items) {
      await saveFood(item);
    }
  }
}

class _InMemoryMealLogRepo implements MealLogRepository {
  final List<MealLogEntry> entries;

  _InMemoryMealLogRepo([List<MealLogEntry>? initial])
      : entries = List.of(initial ?? const []);

  @override
  Future<List<String>> getDistinctLoggedMonths() async => const [];

  @override
  Future<List<MealLogEntry>> getLogsForDate(String isoDate) async =>
      entries.where((e) => !e.isDeleted && e.date == isoDate).toList();

  @override
  Future<List<MealLogEntry>> getLogsForMonth(
    String yearMonth, {
    bool includeDeleted = true,
  }) async => entries.where((e) => e.yearMonth == yearMonth).toList();

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {
    entries.removeWhere((e) => ids.contains(e.id));
  }

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveEntries(List<MealLogEntry> newEntries) async {
    for (final entry in newEntries) {
      entries.removeWhere((e) => e.id == entry.id);
      entries.add(entry);
    }
  }

  @override
  Future<void> softDeleteEntry(String id) async {
    entries.removeWhere((e) => e.id == id);
  }

  @override
  Future<void> updateEntry(MealLogEntry entry) async {
    entries.removeWhere((e) => e.id == entry.id);
    entries.add(entry);
  }

  @override
  Future<void> upsertManyFromSync(List<MealLogEntry> incoming) async {
    await saveEntries(incoming);
  }
}

class _InMemorySavedMealRepo implements SavedMealRepository {
  @override
  Future<List<SavedMeal>> getSavedMeals({bool includeDeleted = false}) async =>
      const [];

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveSavedMeal(SavedMeal meal) async {}

  @override
  Future<void> softDeleteSavedMeal(String id) async {}

  @override
  Future<void> upsertManyFromSync(List<SavedMeal> meals) async {}
}

class _StubRecipeGeminiService extends GeminiService {
  int recipeAudioCalls = 0;
  int mealAudioCalls = 0;
  final AiRecipeParseResult resultToReturn;

  _StubRecipeGeminiService({
    required this.resultToReturn,
    required super.secureStorage,
    required super.nutritionLookup,
  });

  @override
  Future<AiRecipeParseResult> parseRecipeFromAudio({
    required Uint8List audioBytes,
    String mimeType = 'audio/mp4',
    required String model,
    DateTime? now,
  }) async {
    recipeAudioCalls++;
    return resultToReturn;
  }

  @override
  Future<AiMealParseResult> parseAudioMeal({
    required Uint8List audioBytes,
    String mimeType = 'audio/mp4',
    required String model,
    DateTime? now,
  }) async {
    mealAudioCalls++;
    throw StateError('Should NOT call parseAudioMeal for recipe retry');
  }
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDatabase> createInMemoryDb() async {
    return AppDatabase(
      overrideDbPath: inMemoryDatabasePath,
      tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
    );
  }

  // ===========================================================================
  // 1. Deterministic Math (RecipeNutritionCalculator)
  // ===========================================================================
  group('Section 4.1 — RecipeNutritionCalculator deterministic math', () {
    test(
      'computes exact per-100g density with cooking yield reduction (1800g raw -> 1450g cooked) without duplication',
      () {
        final ingredients = [
          RecipeIngredient(
            id: 'ing-1',
            foodId: 'taco_frango_cru',
            name: 'Peito de frango cru',
            source: 'TACO',
            grams: 1000, // 1200 kcal, 230g P, 0g C, 25g G
            kcalPer100g: 120,
            proteinPer100g: 23,
            carbsPer100g: 0,
            fatPer100g: 2.5,
          ),
          RecipeIngredient(
            id: 'ing-2',
            foodId: 'taco_molho',
            name: 'Molho base',
            source: 'TACO',
            grams: 780, // 390 kcal, 15.6g P, 62.4g C, 7.8g G
            kcalPer100g: 50,
            proteinPer100g: 2,
            carbsPer100g: 8,
            fatPer100g: 1,
          ),
          RecipeIngredient(
            id: 'ing-3',
            foodId: 'taco_azeite',
            name: 'Azeite',
            source: 'TACO',
            grams: 20, // 176.8 kcal, 0g P, 0g C, 20g G
            kcalPer100g: 884,
            proteinPer100g: 0,
            carbsPer100g: 0,
            fatPer100g: 100,
          ),
        ];

        final summary = RecipeNutritionCalculator.calculate(
          ingredients: ingredients,
          yieldG: 1450,
        );

        expect(summary.isValid, isTrue);
        expect(summary.rawTotalGrams, closeTo(1800.0, 0.001));
        expect(summary.yieldG, closeTo(1450.0, 0.001));

        // Full pot totals: 1200 + 390 + 176.8 = 1766.8 kcal
        expect(summary.totalKcal, closeTo(1766.8, 0.01));
        expect(summary.totalProtein, closeTo(245.6, 0.01));
        expect(summary.totalCarbs, closeTo(62.4, 0.01));
        expect(summary.totalFat, closeTo(52.8, 0.01));

        // Per-100g cooked density concentrated by 1800 / 1450 factor (rounded to 1 decimal)
        expect(summary.kcalPer100g, closeTo((1766.8 / 1450.0) * 100.0, 0.1));
        expect(summary.proteinPer100g, closeTo((245.6 / 1450.0) * 100.0, 0.1));
        expect(summary.carbsPer100g, closeTo((62.4 / 1450.0) * 100.0, 0.1));
        expect(summary.fatPer100g, closeTo((52.8 / 1450.0) * 100.0, 0.1));
        expect(summary.isDensityPhysicallySuspicious, isFalse);

        // Portion of 290g (exactly 1/5 of 1450g pot) == 20% of pot totals
        final portion = summary.macrosForPortion(290);
        expect(portion.kcal, closeTo(1766.8 / 5.0, 0.5));
        expect(portion.protein, closeTo(245.6 / 5.0, 0.5));

        // Changing yieldG immediately recalculates density
        final diluted = RecipeNutritionCalculator.calculate(
          ingredients: ingredients,
          yieldG: 2000,
        );
        expect(diluted.kcalPer100g, closeTo((1766.8 / 2000.0) * 100.0, 0.1));
        expect(diluted.kcalPer100g, lessThan(summary.kcalPer100g));

        // Removing an ingredient immediately drops full-pot & per-100g totals
        final withoutOil = RecipeNutritionCalculator.calculate(
          ingredients: ingredients.take(2).toList(),
          yieldG: 1450,
        );
        expect(withoutOil.totalKcal, closeTo(1590.0, 0.1));
        expect(withoutOil.kcalPer100g, closeTo((1590.0 / 1450.0) * 100.0, 0.1));
      },
    );

    test(
      'shields against yieldG <= 0, NaN, Infinity, negative macros, and flags > 900 kcal/100g as physically suspicious',
      () {
        final normalIng = RecipeIngredient(
          id: 'ing-1',
          name: 'Base',
          source: 'TACO',
          grams: 500,
          kcalPer100g: 250,
          proteinPer100g: 20,
          carbsPer100g: 10,
          fatPer100g: 15,
        );

        for (final badYield in [0.0, -100.0, double.nan, double.infinity]) {
          final invalid = RecipeNutritionCalculator.calculate(
            ingredients: [normalIng],
            yieldG: badYield,
          );
          expect(invalid.isValid, isFalse);
          expect(invalid.kcalPer100g, 0);
          expect(invalid.macrosForPortion(200).kcal, 0);
        }

        // NaN/Infinity/negative fields inside an ingredient never poison output
        final dirtyIng = RecipeIngredient(
          id: 'dirty',
          name: 'Corrompido',
          source: 'AI_ESTIMATE',
          grams: double.nan,
          kcalPer100g: double.infinity,
          proteinPer100g: -50,
          carbsPer100g: double.nan,
          fatPer100g: double.negativeInfinity,
        );
        final sanitized = RecipeNutritionCalculator.calculate(
          ingredients: [dirtyIng, normalIng],
          yieldG: 500,
        );
        expect(sanitized.isValid, isTrue);
        expect(sanitized.kcalPer100g.isFinite, isTrue);
        expect(sanitized.kcalPer100g, closeTo(250.0, 0.01));

        // 500g * 250 kcal/100g = 1250 kcal compressed into 100g -> 1250 kcal/100g (> 900)
        final suspicious = RecipeNutritionCalculator.calculate(
          ingredients: [normalIng],
          yieldG: 100,
        );
        expect(suspicious.isValid, isTrue);
        expect(suspicious.kcalPer100g, closeTo(1250.0, 0.01));
        expect(suspicious.isDensityPhysicallySuspicious, isTrue);
      },
    );
  });

  // ===========================================================================
  // 2. SQLite v4 -> v5 Migration, Sync Round-Trip & Unified Retrieval
  // ===========================================================================
  group('Section 4.2 — SQLite v5 migration, sync round-trip & smart delete', () {
    test(
      'idempotent v4 -> v5 upgrade adds recipe columns without losing existing foods or meal_logs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('nutricut_v5_mig_');
        addTearDown(() => tempDir.delete(recursive: true));
        final dbPath = '${tempDir.path}/nutricut_v4.db';

        // 1. Create a genuine v4 SQLite DB (exact v4 schema without recipe columns)
        final v4Db = await openDatabase(
          dbPath,
          version: 4,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE foods (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                brand TEXT,
                category TEXT NOT NULL,
                barcode TEXT,
                source TEXT NOT NULL,
                kcal_100g REAL NOT NULL,
                protein_100g REAL NOT NULL,
                carbs_100g REAL NOT NULL,
                fat_100g REAL NOT NULL,
                fiber_100g REAL NOT NULL DEFAULT 0,
                default_serving_g REAL NOT NULL DEFAULT 100,
                default_serving_label TEXT,
                aliases TEXT,
                normalized_search TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                deleted_at TEXT,
                synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE meal_logs (
                id TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                year_month TEXT NOT NULL,
                meal_type TEXT NOT NULL,
                food_id TEXT,
                food_name TEXT NOT NULL,
                grams REAL NOT NULL,
                kcal_100g REAL NOT NULL,
                protein_100g REAL NOT NULL,
                carbs_100g REAL NOT NULL,
                fat_100g REAL NOT NULL,
                fiber_100g REAL NOT NULL DEFAULT 0,
                source TEXT NOT NULL DEFAULT 'manual',
                notes TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                deleted_at TEXT,
                synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE saved_meals (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                default_meal_type TEXT NOT NULL,
                items_json TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                deleted_at TEXT,
                synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE user_settings (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                daily_kcal_goal INTEGER NOT NULL,
                protein_pct INTEGER NOT NULL,
                carbs_pct INTEGER NOT NULL,
                fat_pct INTEGER NOT NULL,
                theme_mode TEXT NOT NULL,
                gemini_model TEXT NOT NULL,
                github_owner TEXT NOT NULL DEFAULT '',
                github_repo TEXT NOT NULL DEFAULT '',
                github_branch TEXT NOT NULL DEFAULT 'main',
                onboarding_dismissed INTEGER NOT NULL DEFAULT 0,
                updated_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE sync_metadata (
                file_path TEXT PRIMARY KEY,
                remote_sha TEXT,
                last_synced_at TEXT,
                dirty INTEGER NOT NULL DEFAULT 0
              )
            ''');
            await db.execute('''
              CREATE TABLE app_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
              )
            ''');

            await db.insert('foods', {
              'id': 'custom_preexisting',
              'name': 'Iogurte Caseiro',
              'brand': null,
              'category': 'Meus Alimentos',
              'aliases': null,
              'barcode': null,
              'source': 'custom',
              'kcal_100g': 75.0,
              'protein_100g': 6.0,
              'carbs_100g': 5.0,
              'fat_100g': 3.5,
              'fiber_100g': 0.0,
              'default_serving_g': 150.0,
              'default_serving_label': '1 pote',
              'normalized_search': 'iogurte caseiro',
              'updated_at': '2026-12-20T10:00:00.000Z',
              'deleted_at': null,
              'synced_at': '2026-12-20T10:05:00.000Z',
            });
            await db.insert('meal_logs', {
              'id': 'log_preexisting',
              'date': '2026-12-28',
              'year_month': '2026-12',
              'meal_type': 'lunch',
              'food_id': 'custom_preexisting',
              'food_name': 'Iogurte Caseiro',
              'grams': 150.0,
              'kcal_100g': 75.0,
              'protein_100g': 6.0,
              'carbs_100g': 5.0,
              'fat_100g': 3.5,
              'fiber_100g': 0.0,
              'notes': null,
              'source': 'manual',
              'created_at': '2026-12-28T12:00:00.000Z',
              'updated_at': '2026-12-28T12:00:00.000Z',
              'deleted_at': null,
              'synced_at': '2026-12-28T12:05:00.000Z',
            });
          },
        );
        await v4Db.close();

        // 2. Open with current AppDatabase (v5) -> runs onUpgrade
        final appDb = AppDatabase(
          overrideDbPath: dbPath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        final db = await appDb.database;
        expect(await db.getVersion(), AppConstants.databaseVersion);

        final cols = (await db.rawQuery("PRAGMA table_info('foods')"))
            .map((r) => r['name'] as String)
            .toSet();
        expect(cols, contains('recipe_yield_g'));
        expect(cols, contains('recipe_ingredients_json'));

        // Pre-existing custom food and meal_log preserved untouched
        final foodRepo = FoodRepositoryImpl(appDb);
        final logRepo = MealLogRepositoryImpl(appDb);
        final preservedFood = await foodRepo.findById('custom_preexisting');
        expect(preservedFood, isNotNull);
        expect(preservedFood!.name, 'Iogurte Caseiro');
        expect(preservedFood.isRecipe, isFalse);

        final preservedLogs = await logRepo.getLogsForDate('2026-12-28');
        expect(preservedLogs, hasLength(1));
        expect(preservedLogs.first.id, 'log_preexisting');

        await appDb.close();

        // 3. Re-opening v5 DB is completely idempotent
        final appDb2 = AppDatabase(
          overrideDbPath: dbPath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb2.close);
        final foodRepo2 = FoodRepositoryImpl(appDb2);
        expect(await foodRepo2.findById('custom_preexisting'), isNotNull);
      },
    );

    test(
      'full SQLite + /data/custom_foods.json round-trip preserves recipeYieldG & recipeIngredients, reads legacy JSON, respects smart-delete, and participates in unified lookup_nutrition_data',
      () async {
        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);

        final ing1 = RecipeIngredient(
          id: 'i1',
          foodId: 'taco_1',
          name: 'Proteína base',
          source: 'TACO',
          grams: 600,
          kcalPer100g: 150,
          proteinPer100g: 25,
          carbsPer100g: 0,
          fatPer100g: 5,
        );
        final ing2 = RecipeIngredient(
          id: 'i2',
          foodId: 'taco_2',
          name: 'Vegetal base',
          source: 'TACO',
          grams: 400,
          kcalPer100g: 40,
          proteinPer100g: 2,
          carbsPer100g: 7,
          fatPer100g: 0.5,
        );
        final calc = RecipeNutritionCalculator.calculate(
          ingredients: [ing1, ing2],
          yieldG: 800,
        );

        final recipe = FoodItem(
          id: 'custom_recipe_001',
          name: 'Ensopado Proteico da Casa',
          category: 'Receitas',
          source: FoodSource.custom,
          kcalPer100g: calc.kcalPer100g,
          proteinPer100g: calc.proteinPer100g,
          carbsPer100g: calc.carbsPer100g,
          fatPer100g: calc.fatPer100g,
          defaultServingG: 250,
          defaultServingLabel: 'Porção padrão (250g)',
          updatedAt: DateTime.utc(2026, 12, 30, 10, 0),
          recipeYieldG: 800,
          recipeIngredients: [ing1, ing2],
        );

        // Save to SQLite (unsynced: synced_at == null)
        await foodRepo.saveFood(recipe);
        final reloaded = await foodRepo.findById(recipe.id);
        expect(reloaded, isNotNull);
        expect(reloaded!.isRecipe, isTrue);
        expect(reloaded.recipeYieldG, closeTo(800, 0.001));
        expect(reloaded.recipeIngredients, hasLength(2));
        expect(reloaded.recipeIngredients!.first.name, 'Proteína base');
        expect(reloaded.syncedAt, isNull);

        // Participates in NutritionLookupService unified local retrieval!
        final offMock = OpenFoodFactsService(
          client: MockClient((_) async => http.Response('{"products":[]}', 200)),
        );
        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: offMock,
        );
        final batch = await lookup.lookupBatchDetailed([
          'ensopado proteico da casa',
        ]);
        final queryResult = batch.queryResults.first;
        expect(
          queryResult.localCandidates.any(
            (c) => c.id == 'custom_recipe_001' && c.source == NutritionDataSource.custom,
          ),
          isTrue,
        );

        // JSON sync round-trip in /data/custom_foods.json + backward-compat legacy entry
        final syncJson = reloaded.toSyncJson();
        expect(syncJson['recipe_yield_g'], 800.0);
        expect(syncJson['recipe_ingredients'], hasLength(2));

        final remotePayload = <String, dynamic>{
          'custom_foods': [
            syncJson,
            {
              // Legacy record without recipe_yield_g / recipe_ingredients
              'id': 'custom_legacy_99',
              'name': 'Alimento Legado',
              'category': 'Meus Alimentos',
              'source': 'custom',
              'kcal_per_100g': 200,
              'protein_per_100g': 10,
              'carbs_per_100g': 20,
              'fat_per_100g': 8,
              'updated_at': '2026-12-01T00:00:00.000Z',
            },
          ],
          'tombstones': const [],
        };
        final parsed = GitHubSyncService.parseRemoteCustomFoods(remotePayload);
        final parsedRecipe = parsed.items.firstWhere(
          (i) => i.id == 'custom_recipe_001',
        );
        final parsedLegacy = parsed.items.firstWhere(
          (i) => i.id == 'custom_legacy_99',
        );
        expect(parsedRecipe.isRecipe, isTrue);
        expect(parsedRecipe.recipeYieldG, 800.0);
        expect(parsedRecipe.recipeIngredients, hasLength(2));
        expect(parsedLegacy.isRecipe, isFalse);
        expect(parsedLegacy.recipeYieldG, isNull);
        expect(parsedLegacy.recipeIngredients, isNull);

        // Smart delete: unsynced recipe -> hard delete (0 rows, 0 tombstones)
        await foodRepo.softDeleteFood(recipe.id);
        expect(await foodRepo.findById(recipe.id), isNull);

        // Smart delete: synced recipe -> soft-delete + minimal tombstone
        await foodRepo.saveFood(recipe);
        await foodRepo.markSynced([recipe.id], DateTime.utc(2026, 12, 30, 10, 5));
        await foodRepo.softDeleteFood(recipe.id);

        final softDeleted = await foodRepo.findById(recipe.id);
        expect(softDeleted, isNotNull);
        expect(softDeleted!.isDeleted, isTrue);

        final minimalTomb = softDeleted.toMinimalTombstoneJson();
        expect(minimalTomb.keys.toSet(), {'id', 'deleted_at'});
        expect(minimalTomb.containsKey('recipe_ingredients'), isFalse);
      },
    );
  });

  // ===========================================================================
  // 3. AI Recipe Pipeline, Prompt Agnosticism & HTTP 503 Recovery
  // ===========================================================================
  group('Section 4.3 — AI Recipe Pipeline, Guardrails & 503 Recovery', () {
    test(
      'buildAgenticRecipeSystemPrompt stays concise, food/brand-agnostic, and includes raw-vs-cooked & anti-injection rules',
      () {
        final gemini = GeminiService(
          secureStorage: _FakeSecureStorage(),
        );
        final prompt = gemini.buildAgenticRecipeSystemPrompt(
          inputModeInstruction:
              'Analise o áudio da receita narrada pelo usuário.',
          suggestedDefaultMealType: 'lunch',
          hhmm: '12:30',
        );

        expect(prompt.length, lessThan(2200));
        expect(prompt.toLowerCase(), contains('lookup_nutrition_data'));
        expect(prompt.toLowerCase(), contains('is_food_related'));
        expect(prompt.toLowerCase(), contains('cru'));
        expect(prompt.toLowerCase(), contains('estimated_yield_g'));
        expect(prompt.toLowerCase(), contains('não confi'));

        // Strictly zero hardcoded specific recipes, foods, or brands
        for (final forbidden in [
          'strogonoff',
          'estrogonofe',
          'hellmann',
          'heinz',
          'mumu',
          'yopro',
          'lasanha',
          'bolo de cenoura',
          'frango xadrez',
        ]) {
          expect(
            prompt.toLowerCase().contains(forbidden),
            isFalse,
            reason: 'Prompt must stay agnostic and never mention "$forbidden"',
          );
        }
      },
    );

    test(
      'parseRecipeFromAudio executes lookup_nutrition_data, returns full-pot ingredients + estimated_yield_g + local alternatives, and rejects off-domain input without 503 retries',
      () async {
        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);
        final offMock = OpenFoodFactsService(
          client: MockClient((_) async => http.Response('{"products":[]}', 200)),
        );
        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: offMock,
        );

        // Part A: Successful recipe extraction with Function Calling
        var turnCalls = 0;
        final geminiOk = GeminiService(
          secureStorage: _FakeSecureStorage(),
          nutritionLookup: lookup,
          debugLogStore: GeminiDebugLogStore(),
          delayFn: (_) async {},
          client: MockClient((req) async {
            turnCalls++;
            if (turnCalls == 1) {
              return http.Response(
                jsonEncode({
                  'candidates': [
                    {
                      'finishReason': 'STOP',
                      'content': {
                        'role': 'model',
                        'parts': [
                          {
                            'functionCall': {
                              'name': 'lookup_nutrition_data',
                              'args': {
                                'queries': ['arroz branco cru'],
                              },
                            },
                            'thoughtSignature': 'SIG_RECIPE_TURN_1',
                          },
                        ],
                      },
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'candidates': [
                  {
                    'finishReason': 'STOP',
                    'content': {
                      'role': 'model',
                      'parts': [
                        {
                          'text': jsonEncode({
                            'is_food_related': true,
                            'verbatim_transcript':
                                'Fiz uma panela com 500g de arroz cru e 1000g de água',
                            'recipe_name': 'Arroz Caseiro da Panela',
                            'estimated_yield_g': 1250,
                            'suggested_portion_g': 200,
                            'suggested_meal_type': 'lunch',
                            'notes': 'Rendimento estimado por absorção de água.',
                            'ingredients': [
                              {
                                'name': 'Arroz, tipo 1, cru',
                                'estimated_grams': 500,
                                'kcal_per_100g': 358,
                                'protein_per_100g': 7.2,
                                'carbs_per_100g': 78.8,
                                'fat_per_100g': 0.3,
                                'source': 'TACO',
                                'lookup_query': 'arroz branco cru',
                              },
                            ],
                          }),
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }),
        );

        final parsed = await geminiOk.parseRecipeFromAudio(
          audioBytes: Uint8List.fromList([1, 2, 3, 4]),
          mimeType: 'audio/mp4',
          model: AppConstants.defaultGeminiModel,
        );
        expect(turnCalls, 2);
        expect(parsed.recipeName, 'Arroz Caseiro da Panela');
        expect(parsed.estimatedYieldG, 1250);
        expect(parsed.suggestedPortionG, 200);
        expect(parsed.ingredients, hasLength(1));
        expect(parsed.ingredients.first.grams, 500);
        expect(parsed.ingredients.first.alternatives, isNotEmpty);

        // Part B: Guardrail off-domain rejection (is_food_related: false) -> 0 retries
        var rejectedCalls = 0;
        final geminiReject = GeminiService(
          secureStorage: _FakeSecureStorage(),
          nutritionLookup: lookup,
          debugLogStore: GeminiDebugLogStore(),
          delayFn: (_) async {},
          client: MockClient((req) async {
            rejectedCalls++;
            return http.Response(
              jsonEncode({
                'candidates': [
                  {
                    'finishReason': 'STOP',
                    'content': {
                      'role': 'model',
                      'parts': [
                        {
                          'text': jsonEncode({
                            'is_food_related': false,
                            'rejection_reason':
                                'A solicitação não descreve uma receita alimentar.',
                            'verbatim_transcript': 'Escreva um script Python',
                            'recipe_name': '',
                            'estimated_yield_g': 0,
                            'suggested_portion_g': 0,
                            'suggested_meal_type': 'lunch',
                            'ingredients': const [],
                          }),
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }),
        );

        await expectLater(
          () => geminiReject.parseRecipeFromAudio(
            audioBytes: Uint8List.fromList([9, 8, 7]),
            mimeType: 'audio/mp4',
            model: AppConstants.defaultGeminiModel,
          ),
          throwsA(
            isA<AppException>().having(
              (e) => e.type,
              'type',
              AppErrorType.validation,
            ),
          ),
        );
        expect(rejectedCalls, 1);
      },
    );

    testWidgets(
      'HTTP 503 failure preserved in PendingAiInput with recipe mode retries via parseRecipeFromAudio and opens RecipeEditorSheet',
      (tester) async {
        final fakeFoodRepo = _InMemoryFoodRepo(const []);
        final offMock = OpenFoodFactsService(
          client: MockClient((_) async => http.Response('{"products":[]}', 200)),
        );
        final lookup = NutritionLookupService(
          foodRepo: fakeFoodRepo,
          openFoodFacts: offMock,
        );
        final stubGemini = _StubRecipeGeminiService(
          secureStorage: _FakeSecureStorage(),
          nutritionLookup: lookup,
          resultToReturn: const AiRecipeParseResult(
            recipeName: 'Molho Recuperado 503',
            verbatimTranscript: 'Molho com tomate e azeite',
            estimatedYieldG: 600,
            suggestedPortionG: 150,
            suggestedMealType: MealType.lunch,
            ingredients: [
              DraftMealItem(
                tempId: 'rec-ing-1',
                name: 'Tomate cru',
                grams: 700,
                kcalPer100g: 18,
                proteinPer100g: 0.9,
                carbsPer100g: 3.9,
                fatPer100g: 0.2,
                source: 'recipe_ai',
                nutritionSource: NutritionDataSource.taco,
              ),
            ],
          ),
        );

        final container = ProviderContainer(
          overrides: [
            secureStorageProvider.overrideWithValue(_FakeSecureStorage()),
            settingsRepositoryProvider.overrideWithValue(_InMemorySettingsRepo()),
            foodRepositoryProvider.overrideWithValue(fakeFoodRepo),
            mealLogRepositoryProvider.overrideWithValue(_InMemoryMealLogRepo()),
            savedMealRepositoryProvider.overrideWithValue(_InMemorySavedMealRepo()),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
            geminiServiceProvider.overrideWithValue(stubGemini),
          ],
        );
        addTearDown(container.dispose);

        // Preserve a recipe-mode audio payload as left behind after HTTP 503
        final audioPayload = Uint8List.fromList([0xAA, 0xBB, 0xCC]);
        container.read(pendingAiInputProvider.notifier).preserve(
              PendingAiInput(
                kind: PendingAiInputKind.audio,
                targetMode: PendingAiTargetMode.recipe,
                bytes: audioPayload,
                mimeType: 'audio/mp4',
                audioDuration: const Duration(seconds: 7),
                errorMessage: 'Serviço temporariamente sobrecarregado (503).',
                failedAt: DateTime.now(),
              ),
            );
        expect(container.read(pendingAiInputProvider)!.isRecipeMode, isTrue);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: const HomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('home_pending_ai_recovery_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('Áudio de receita'), findsOneWidget);

        // Tap 1-tap retry button -> must invoke parseRecipeFromAudio and open RecipeEditorSheet
        await tester.tap(find.byKey(const Key('home_pending_ai_retry_button')));
        await tester.pumpAndSettle();

        expect(stubGemini.recipeAudioCalls, 1);
        expect(stubGemini.mealAudioCalls, 0);
        expect(find.byType(RecipeEditorSheet), findsOneWidget);
        expect(find.text('Molho Recuperado 503'), findsOneWidget);
        expect(container.read(pendingAiInputProvider), isNull);
      },
    );
  });

  // ===========================================================================
  // 4. UI Flows (RecipeEditorSheet, ReviewItemsSheet, ManualSearchScreen, DailyLogs)
  // ===========================================================================
  group('Section 4.4 — UI Flows & Materialized Recipe Persistence', () {
    test(
      'Só salvar receita creates 0 meal_logs; Salvar e registrar porção creates exactly 1 proportional MealLogEntry; editing preserves UUID and never mutates historical meal_logs',
      () async {
        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);
        final logRepo = MealLogRepositoryImpl(appDb);

        final container = ProviderContainer(
          overrides: [
            foodRepositoryProvider.overrideWithValue(foodRepo),
            mealLogRepositoryProvider.overrideWithValue(logRepo),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        final testDate = DateTime(2026, 12, 30);
        container.read(selectedDateProvider.notifier).setDate(testDate);

        final ingA = RecipeIngredient(
          id: 'i-a',
          name: 'Base Proteica',
          source: 'TACO',
          grams: 500,
          kcalPer100g: 200,
          proteinPer100g: 30,
          carbsPer100g: 0,
          fatPer100g: 8,
        );
        final ingB = RecipeIngredient(
          id: 'i-b',
          name: 'Base Carbo',
          source: 'TACO',
          grams: 500,
          kcalPer100g: 100,
          proteinPer100g: 2,
          carbsPer100g: 22,
          fatPer100g: 0.4,
        );
        final v1Summary = RecipeNutritionCalculator.calculate(
          ingredients: [ingA, ingB],
          yieldG: 750, // 1500 kcal total -> 200 kcal/100g
        );

        final recipeOnly = FoodItem(
          id: 'custom_recipe_only',
          name: 'Receita Só Catálogo',
          category: 'Receitas',
          source: FoodSource.custom,
          kcalPer100g: v1Summary.kcalPer100g,
          proteinPer100g: v1Summary.proteinPer100g,
          carbsPer100g: v1Summary.carbsPer100g,
          fatPer100g: v1Summary.fatPer100g,
          defaultServingG: 200,
          updatedAt: DateTime.utc(2026, 12, 30, 8, 0),
          recipeYieldG: 750,
          recipeIngredients: [ingA, ingB],
        );

        // 1) "Só salvar receita" -> 0 rows in meal_logs
        await container
            .read(dailyLogsProvider.notifier)
            .saveMaterializedRecipe(recipe: recipeOnly);
        expect(await foodRepo.findById('custom_recipe_only'), isNotNull);
        expect(await logRepo.getLogsForDate('2026-12-30'), isEmpty);

        // 2) "Salvar e registrar porção" -> saves recipe + inserts EXACTLY 1 proportional MealLogEntry
        final recipeAndLog = recipeOnly.copyWith(
          id: 'custom_recipe_logged',
          name: 'Receita Com Registro',
        );
        await container
            .read(dailyLogsProvider.notifier)
            .saveMaterializedRecipe(
              recipe: recipeAndLog,
              logPortionGrams: 250, // 250g * 200 kcal/100g = 500 kcal
              mealType: MealType.lunch,
              targetDate: testDate,
            );

        final logsAfterSave = await logRepo.getLogsForDate('2026-12-30');
        expect(logsAfterSave, hasLength(1));
        final loggedEntry = logsAfterSave.first;
        expect(loggedEntry.foodId, 'custom_recipe_logged');
        expect(loggedEntry.foodName, 'Receita Com Registro');
        expect(loggedEntry.grams, 250);
        expect(loggedEntry.kcal, closeTo(500.0, 0.1));
        expect(loggedEntry.mealType, MealType.lunch);

        // 3) Edit existing recipe (higher density) -> preserves UUID, updates custom_foods,
        //    and NEVER mutates historical meal_logs!
        final v2Summary = RecipeNutritionCalculator.calculate(
          ingredients: [ingA, ingB],
          yieldG: 500, // 1500 kcal total -> 300 kcal/100g
        );
        final editedRecipe = recipeAndLog.copyWith(
          kcalPer100g: v2Summary.kcalPer100g,
          proteinPer100g: v2Summary.proteinPer100g,
          carbsPer100g: v2Summary.carbsPer100g,
          fatPer100g: v2Summary.fatPer100g,
          recipeYieldG: 500,
        );
        await container
            .read(dailyLogsProvider.notifier)
            .saveMaterializedRecipe(recipe: editedRecipe);

        final updatedCatalog = await foodRepo.findById('custom_recipe_logged');
        expect(updatedCatalog, isNotNull);
        expect(updatedCatalog!.id, 'custom_recipe_logged');
        expect(updatedCatalog.kcalPer100g, closeTo(300.0, 0.1));

        // Historical log MUST stay frozen at 200 kcal/100g (500 kcal for 250g)
        final historicalLogs = await logRepo.getLogsForDate('2026-12-30');
        expect(historicalLogs, hasLength(1));
        expect(historicalLogs.first.kcalPer100g, closeTo(200.0, 0.1));
        expect(historicalLogs.first.kcal, closeTo(500.0, 0.1));
      },
    );

    testWidgets(
      'ReviewItemsSheet hides Agrupar como Receita for 1 item and shows it for >= 2 items, returning items and mealType cleanly',
      (tester) async {
        const item1 = DraftMealItem(
          tempId: 'd1',
          name: 'Ingrediente 1',
          grams: 120,
          kcalPer100g: 150,
          proteinPer100g: 20,
          carbsPer100g: 5,
          fatPer100g: 5,
          nutritionSource: NutritionDataSource.taco,
        );
        const item2 = DraftMealItem(
          tempId: 'd2',
          name: 'Ingrediente 2',
          grams: 80,
          kcalPer100g: 250,
          proteinPer100g: 10,
          carbsPer100g: 30,
          fatPer100g: 10,
          nutritionSource: NutritionDataSource.taco,
        );

        // Single item -> button MUST be hidden
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: ReviewItemsSheet(
                initialItems: [item1],
                initialMealType: MealType.dinner,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('review_group_as_recipe_button')),
          findsNothing,
        );

        // Two items -> button visible and pops with groupAsRecipeRequested = true
        ReviewConfirmResult? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      result = await ReviewItemsSheet.show(
                        ctx,
                        items: const [item1, item2],
                        mealType: MealType.dinner,
                      );
                    },
                    child: const Text('Abrir Revisão'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir Revisão'));
        await tester.pumpAndSettle();

        final groupBtn = find.byKey(const Key('review_group_as_recipe_button'));
        expect(groupBtn, findsOneWidget);
        await tester.tap(groupBtn);
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.groupAsRecipeRequested, isTrue);
        expect(result!.mealType, MealType.dinner);
        expect(result!.items, hasLength(2));
        final rawSum = result!.items.fold<double>(0, (s, i) => s + i.grams);
        expect(rawSum, closeTo(200.0, 0.001));
      },
    );

    testWidgets(
      'RecipeEditorSheet recalculates live, flags > 900 kcal/100g, supports Usar soma, and returns expected RecipeEditorResult',
      (tester) async {
        const ing1 = DraftMealItem(
          tempId: 'ri-1',
          name: 'Proteína Base',
          grams: 400,
          kcalPer100g: 200,
          proteinPer100g: 30,
          carbsPer100g: 0,
          fatPer100g: 8,
          nutritionSource: NutritionDataSource.taco,
        );
        const ing2 = DraftMealItem(
          tempId: 'ri-2',
          name: 'Molho Base',
          grams: 200,
          kcalPer100g: 100,
          proteinPer100g: 4,
          carbsPer100g: 16,
          fatPer100g: 2,
          nutritionSource: NutritionDataSource.taco,
        );

        RecipeEditorResult? saved;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              foodRepositoryProvider.overrideWithValue(_InMemoryFoodRepo(const [])),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        saved = await RecipeEditorSheet.show(
                          ctx,
                          initialIngredients: const [ing1, ing2],
                          initialYieldG: 500, // 1000 kcal total -> 200 kcal/100g
                          initialPortionG: 250,
                          initialMealType: MealType.lunch,
                        );
                      },
                      child: const Text('Abrir Editor'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir Editor'));
        await tester.pumpAndSettle();

        // 1000 kcal / 500g = 200 kcal/100g
        expect(
          find.descendant(
            of: find.byKey(const Key('recipe_per100_kcal')),
            matching: find.text('200'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('recipe_suspicious_density_alert')),
          findsNothing,
        );

        // Lower yieldG to 80g -> 1000 / 80 * 100 = 1250 kcal/100g -> amber alert shown
        await tester.enterText(
          find.byKey(const Key('recipe_yield_field')),
          '80',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('recipe_suspicious_density_alert')),
          findsOneWidget,
        );

        // Tap "Usar soma (600 g)" shortcut -> yieldG becomes 600g, alert disappears
        await tester.tap(find.byKey(const Key('recipe_use_raw_sum_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('recipe_suspicious_density_alert')),
          findsNothing,
        );

        // Enter recipe name and tap "Salvar e registrar porção"
        await tester.enterText(
          find.byKey(const Key('recipe_name_field')),
          'Minha Panela Teste',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('recipe_save_and_log_button')));
        await tester.pumpAndSettle();

        expect(saved, isNotNull);
        expect(saved!.recipe.name, 'Minha Panela Teste');
        expect(saved!.recipe.isRecipe, isTrue);
        expect(saved!.recipe.recipeYieldG, closeTo(600, 0.01));
        expect(saved!.recipe.recipeIngredients, hasLength(2));
        expect(saved!.shouldLogPortion, isTrue);
        expect(saved!.logPortionGrams, closeTo(250, 0.01));
        expect(saved!.mealType, MealType.lunch);
      },
    );

    testWidgets(
      'ManualSearchScreen renders Receita badge at index 0 in Meus filter, opens RecipeEditorSheet (not NutritionLabelEditorSheet) on Editar, and excludes self from ingredient picker',
      (tester) async {
        final olderCustom = FoodItem(
          id: 'custom_old',
          name: 'Alimento Antigo',
          category: 'Meus Alimentos',
          source: FoodSource.custom,
          kcalPer100g: 150,
          proteinPer100g: 10,
          carbsPer100g: 15,
          fatPer100g: 5,
          updatedAt: DateTime.utc(2026, 12, 20, 10, 0),
        );
        final newestRecipe = FoodItem(
          id: 'custom_recipe_top',
          name: 'Caldo Proteico Recente',
          category: 'Receitas',
          source: FoodSource.custom,
          kcalPer100g: 110,
          proteinPer100g: 14,
          carbsPer100g: 6,
          fatPer100g: 3,
          defaultServingG: 300,
          updatedAt: DateTime.utc(2026, 12, 30, 12, 0),
          recipeYieldG: 1200,
          recipeIngredients: [
            RecipeIngredient(
              id: 'sub-1',
              name: 'Ingrediente Base',
              source: 'TACO',
              grams: 1300,
              kcalPer100g: 101.5,
              proteinPer100g: 12.9,
              carbsPer100g: 5.5,
              fatPer100g: 2.8,
            ),
          ],
        );

        final fakeFoodRepo = _InMemoryFoodRepo([olderCustom, newestRecipe]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              foodRepositoryProvider.overrideWithValue(fakeFoodRepo),
              mealLogRepositoryProvider.overrideWithValue(_InMemoryMealLogRepo()),
              savedMealRepositoryProvider.overrideWithValue(_InMemorySavedMealRepo()),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: const ManualSearchScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to "Meus" filter
        await tester.tap(find.byKey(const Key('search_filter_custom')));
        await tester.pumpAndSettle();

        // Recipe appears at top (index 0) above older custom food, with Receita badge & yield
        final yRecipe = tester.getTopLeft(find.text('Caldo Proteico Recente')).dy;
        final yOld = tester.getTopLeft(find.text('Alimento Antigo')).dy;
        expect(yRecipe, lessThan(yOld));
        expect(
          find.byKey(const Key('food_tile_recipe_badge_custom_recipe_top')),
          findsOneWidget,
        );
        expect(find.text('Receita'), findsOneWidget);
        expect(find.textContaining('Rendimento: 1200g'), findsOneWidget);

        // Open ⋮ -> Editar on the recipe -> MUST open RecipeEditorSheet, NEVER NutritionLabelEditorSheet
        await tester.tap(
          find.byKey(const Key('custom_food_menu_custom_recipe_top')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Editar'));
        await tester.pumpAndSettle();

        expect(find.byType(RecipeEditorSheet), findsOneWidget);
        expect(find.byType(NutritionLabelEditorSheet), findsNothing);
        expect(find.text('Editar Receita'), findsOneWidget);

        // Self-reference guard: scroll to "+ Adicionar ingrediente" and confirm the recipe itself is filtered out
        final addIngBtn = find.byKey(const Key('recipe_add_ingredient_button'));
        final sheetScrollable = find.descendant(
          of: find.byType(RecipeEditorSheet),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          addIngBtn,
          200,
          scrollable: sheetScrollable,
        );
        await tester.tap(addIngBtn);
        await tester.pumpAndSettle();

        // Inside the local food picker, Alimento Antigo is selectable but Caldo Proteico Recente is excluded
        expect(find.text('Alimento Antigo'), findsWidgets);
        final pickerTiles = find.descendant(
          of: find.byType(ListView).last,
          matching: find.text('Caldo Proteico Recente'),
        );
        expect(pickerTiles, findsNothing);
      },
    );

    testWidgets(
      'AudioRecordingSheet defaults to Refeição mode and switches cleanly to Receita mode',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: AudioRecordingSheet(),
            ),
          ),
        );
        await tester.pump();

        final selectorFinder = find.byKey(
          const Key('audio_mode_segmented_selector'),
        );
        expect(selectorFinder, findsOneWidget);
        expect(find.text('Refeição'), findsOneWidget);
        expect(find.text('Receita'), findsOneWidget);

        // Default selection is meal
        expect(
          tester
              .widget<SegmentedButton<PendingAiTargetMode>>(selectorFinder)
              .selected,
          {PendingAiTargetMode.meal},
        );

        // Switch to Receita
        await tester.tap(find.text('Receita'));
        await tester.pump();
        expect(
          tester
              .widget<SegmentedButton<PendingAiTargetMode>>(selectorFinder)
              .selected,
          {PendingAiTargetMode.recipe},
        );
      },
    );
  });
}
