import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/home/home_screen.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';
import 'package:nutricut/presentation/widgets/copy_meal_sheet.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

class _FakeSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGeminiApiKey() async => 'AIzaSyFakeTestKey';
  @override
  Future<String?> getGithubPat() async => null;
  @override
  Future<bool> hasGeminiApiKey() async => true;
  @override
  Future<bool> hasGithubPat() async => false;
}

class _InMemorySettingsRepo extends SettingsRepositoryImpl {
  UserSettings _stored = UserSettings.defaults();
  _InMemorySettingsRepo() : super(AppDatabase());

  @override
  Future<UserSettings> loadSettings() async => _stored;
  @override
  Future<void> saveSettings(UserSettings settings) async => _stored = settings;
  @override
  Future<void> saveFromSync(UserSettings settings) async => _stored = settings;
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);
  @override
  Future<void> triggerBackgroundPush() async {}
}

class _InMemoryFoodRepo implements FoodRepository {
  final List<FoodItem> foods;
  final Set<String> recentIds;

  _InMemoryFoodRepo(List<FoodItem> initial, {this.recentIds = const {}})
      : foods = List.of(initial);

  @override
  Future<int> countFoods() async => foods.length;

  @override
  Future<FoodItem?> findByBarcode(String barcode) async => null;

  @override
  Future<FoodItem?> findById(String id) async {
    for (final f in foods) {
      if (f.id == id) return f;
    }
    return null;
  }

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async =>
      foods.where((f) => f.source != FoodSource.taco).toList();

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async =>
      foods.where((f) => recentIds.contains(f.id)).take(limit).toList();

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}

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
      switch (filter) {
        case FoodSourceFilter.all:
          break;
        case FoodSourceFilter.taco:
          if (f.source != FoodSource.taco) return false;
        case FoodSourceFilter.custom:
          if (f.source == FoodSource.taco) return false;
        case FoodSourceFilter.customSimple:
          if (f.source == FoodSource.taco || f.isRecipe) return false;
        case FoodSourceFilter.recipes:
          if (f.source == FoodSource.taco || !f.isRecipe) return false;
      }
      if (q.isNotEmpty && !f.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();

    final isNewestFirst = filter == FoodSourceFilter.custom ||
        filter == FoodSourceFilter.customSimple ||
        filter == FoodSourceFilter.recipes;
    if (q.isEmpty && isNewestFirst) {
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
  Future<void> upsertMany(List<FoodItem> items) async {}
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
  Future<void> hardDeleteByIds(List<String> ids) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveEntries(List<MealLogEntry> newEntries) async {
    for (final e in newEntries) {
      entries.removeWhere((x) => x.id == e.id);
      entries.add(e);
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
  Future<void> upsertManyFromSync(List<MealLogEntry> incoming) async {}
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  // ===========================================================================
  // 5.1 Migration & removal of saved_meals (v5 -> v6)
  // ===========================================================================
  group('Section 5.1 — SQLite v5 -> v6 DROP TABLE saved_meals migration', () {
    test(
      'upgrading from v5 DB with saved_meals drops saved_meals cleanly without losing foods, recipes, or meal_logs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('nutricut_v6_mig_');
        addTearDown(() => tempDir.delete(recursive: true));
        final dbPath = '${tempDir.path}/v5_with_saved_meals.db';

        final v5Db = await openDatabase(
          dbPath,
          version: 5,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE foods (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, brand TEXT, category TEXT NOT NULL,
                barcode TEXT, source TEXT NOT NULL, kcal_100g REAL NOT NULL, protein_100g REAL NOT NULL,
                carbs_100g REAL NOT NULL, fat_100g REAL NOT NULL, fiber_100g REAL NOT NULL DEFAULT 0,
                default_serving_g REAL NOT NULL DEFAULT 100, default_serving_label TEXT,
                aliases TEXT, normalized_search TEXT NOT NULL,
                recipe_yield_g REAL, recipe_ingredients_json TEXT,
                updated_at TEXT NOT NULL, deleted_at TEXT, synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE meal_logs (
                id TEXT PRIMARY KEY, date TEXT NOT NULL, year_month TEXT NOT NULL,
                meal_type TEXT NOT NULL, food_id TEXT, food_name TEXT NOT NULL,
                grams REAL NOT NULL, kcal_100g REAL NOT NULL, protein_100g REAL NOT NULL,
                carbs_100g REAL NOT NULL, fat_100g REAL NOT NULL, fiber_100g REAL NOT NULL DEFAULT 0,
                source TEXT NOT NULL DEFAULT 'manual', notes TEXT,
                created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT, synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE saved_meals (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, default_meal_type TEXT NOT NULL,
                items_json TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT, synced_at TEXT
              )
            ''');
            await db.execute(
              'CREATE INDEX idx_saved_meals_deleted_updated ON saved_meals(deleted_at, updated_at);',
            );
            await db.execute(
              'CREATE TABLE sync_metadata (file_path TEXT PRIMARY KEY, remote_sha TEXT, last_synced_at TEXT, dirty INTEGER NOT NULL DEFAULT 0);',
            );
            await db.execute(
              'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);',
            );

            await db.insert('saved_meals', {
              'id': 'legacy_fav_1',
              'name': 'Prato Obsoleto',
              'default_meal_type': 'lunch',
              'items_json': '[]',
              'updated_at': '2026-12-20T12:00:00.000Z',
            });
            await db.insert('foods', {
              'id': 'custom_recipe_keep',
              'name': 'Receita Preservada',
              'category': 'Receitas',
              'source': 'custom',
              'kcal_100g': 150.0,
              'protein_100g': 18.0,
              'carbs_100g': 10.0,
              'fat_100g': 4.0,
              'fiber_100g': 1.0,
              'default_serving_g': 200.0,
              'normalized_search': 'receita preservada',
              'recipe_yield_g': 1000.0,
              'recipe_ingredients_json': jsonEncode([
                {
                  'id': 'ing1',
                  'name': 'Base',
                  'source': 'TACO',
                  'grams': 1000.0,
                  'kcal_100g': 150.0,
                  'protein_100g': 18.0,
                  'carbs_100g': 10.0,
                  'fat_100g': 4.0,
                  'fiber_100g': 1.0,
                },
              ]),
              'updated_at': '2026-12-28T12:00:00.000Z',
            });
            await db.insert('meal_logs', {
              'id': 'log_keep_1',
              'date': '2026-12-30',
              'year_month': '2026-12',
              'meal_type': 'lunch',
              'food_id': 'custom_recipe_keep',
              'food_name': 'Receita Preservada',
              'grams': 200.0,
              'kcal_100g': 150.0,
              'protein_100g': 18.0,
              'carbs_100g': 10.0,
              'fat_100g': 4.0,
              'fiber_100g': 1.0,
              'source': 'manual',
              'created_at': '2026-12-30T12:00:00.000Z',
              'updated_at': '2026-12-30T12:00:00.000Z',
            });
          },
        );
        await v5Db.close();

        final appDb = AppDatabase(
          overrideDbPath: dbPath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);

        final db = await appDb.database;
        expect(await db.getVersion(), AppConstants.databaseVersion);

        // saved_meals table & index dropped
        final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'saved_meals'",
        );
        expect(tables, isEmpty);

        // foods, recipes, and meal_logs preserved intact
        final foodRepo = FoodRepositoryImpl(appDb);
        final logRepo = MealLogRepositoryImpl(appDb);
        final preservedRecipe = await foodRepo.findById('custom_recipe_keep');
        expect(preservedRecipe, isNotNull);
        expect(preservedRecipe!.isRecipe, isTrue);
        expect(preservedRecipe.recipeYieldG, 1000.0);

        final preservedLogs = await logRepo.getLogsForDate('2026-12-30');
        expect(preservedLogs, hasLength(1));
        expect(preservedLogs.first.id, 'log_keep_1');
      },
    );
  });

  // ===========================================================================
  // 5.2 Copy Meal (Unit + Widget) & Save Meal as Recipe
  // ===========================================================================
  group('Section 5.2 — Bidirectional Copy Meal & Save Meal as Recipe', () {
    test(
      'copyMealEntries creates new UUIDs, syncedAt == null, fresh UTC updatedAt, and preserves exact grams & macros; defaultTargetDateFor applies smart rules',
      () async {
        // Smart default destination date rules
        final today = DateTime(2026, 12, 30);
        expect(
          CopyMealSheet.defaultTargetDateFor(
            sourceDate: DateTime(2026, 12, 28),
            now: today,
          ),
          DateTime(2026, 12, 30), // past -> Hoje
        );
        expect(
          CopyMealSheet.defaultTargetDateFor(
            sourceDate: DateTime(2026, 12, 30),
            now: today,
          ),
          DateTime(2026, 12, 31), // Hoje -> Amanhã
        );

        final appDb = AppDatabase(
          overrideDbPath: inMemoryDatabasePath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);
        final logRepo = MealLogRepositoryImpl(appDb);

        final oldTimestamp = DateTime.utc(2026, 12, 28, 12, 0);
        final original = MealLogEntry(
          id: 'orig-uuid-1',
          date: '2026-12-28',
          mealType: MealType.lunch,
          foodId: 'taco_001',
          foodName: 'Arroz, integral, cozido',
          grams: 185.5,
          kcalPer100g: 123.5,
          proteinPer100g: 2.6,
          carbsPer100g: 25.8,
          fatPer100g: 1.0,
          fiberPer100g: 2.7,
          source: 'taco',
          notes: 'Porção exata',
          createdAt: oldTimestamp,
          updatedAt: oldTimestamp,
          syncedAt: oldTimestamp,
        );
        await logRepo.saveEntries([original]);

        final container = ProviderContainer(
          overrides: [
            mealLogRepositoryProvider.overrideWithValue(logRepo),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        final targetDate = DateTime(2026, 12, 30);
        container.read(selectedDateProvider.notifier).setDate(targetDate);

        final copied = await container
            .read(dailyLogsProvider.notifier)
            .copyMealEntries(
              sourceEntries: [original],
              targetDate: targetDate,
              targetMealType: MealType.dinner,
            );

        expect(copied, hasLength(1));
        final c = copied.single;
        expect(c.id, isNot(original.id));
        expect(c.date, '2026-12-30');
        expect(c.mealType, MealType.dinner);
        expect(c.foodId, original.foodId);
        expect(c.foodName, original.foodName);
        expect(c.grams, original.grams);
        expect(c.kcalPer100g, original.kcalPer100g);
        expect(c.proteinPer100g, original.proteinPer100g);
        expect(c.carbsPer100g, original.carbsPer100g);
        expect(c.fatPer100g, original.fatPer100g);
        expect(c.syncedAt, isNull);
        expect(c.updatedAt.isUtc, isTrue);
        expect(c.updatedAt.isAfter(oldTimestamp), isTrue);

        // Persisted in SQLite on target date
        final targetLogs = await logRepo.getLogsForDate('2026-12-30');
        expect(targetLogs, hasLength(1));
        expect(targetLogs.first.id, c.id);
        expect(targetLogs.first.syncedAt, isNull);
      },
    );

    testWidgets(
      'HomeScreen shows Copiar de ontem ONLY when yesterday same meal has items (1-tap copy) and Salvar como receita opens RecipeEditorSheet populated with meal items',
      (tester) async {
        final today = DateTime(2026, 12, 30);
        final ts = DateTime.utc(2026, 12, 29, 8, 0);

        final yesterdayBreakfast = MealLogEntry(
          id: 'yest-bf-1',
          date: '2026-12-29',
          mealType: MealType.breakfast,
          foodId: 'taco_aveia',
          foodName: 'Aveia em flocos',
          grams: 50,
          kcalPer100g: 394,
          proteinPer100g: 13.9,
          carbsPer100g: 66.6,
          fatPer100g: 8.5,
          createdAt: ts,
          updatedAt: ts,
          syncedAt: ts,
        );
        final todayLunch1 = MealLogEntry(
          id: 'today-l-1',
          date: '2026-12-30',
          mealType: MealType.lunch,
          foodId: 'taco_frango',
          foodName: 'Peito de frango grelhado',
          grams: 150,
          kcalPer100g: 159,
          proteinPer100g: 32,
          carbsPer100g: 0,
          fatPer100g: 2.5,
          createdAt: ts,
          updatedAt: ts,
        );
        final todayLunch2 = MealLogEntry(
          id: 'today-l-2',
          date: '2026-12-30',
          mealType: MealType.lunch,
          foodId: 'taco_arroz',
          foodName: 'Arroz branco cozido',
          grams: 120,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          createdAt: ts,
          updatedAt: ts,
        );

        final fakeLogRepo = _InMemoryMealLogRepo([
          yesterdayBreakfast,
          todayLunch1,
          todayLunch2,
        ]);
        final fakeFoodRepo = _InMemoryFoodRepo(const []);

        final container = ProviderContainer(
          overrides: [
            secureStorageProvider.overrideWithValue(_FakeSecureStorage()),
            settingsRepositoryProvider.overrideWithValue(_InMemorySettingsRepo()),
            foodRepositoryProvider.overrideWithValue(fakeFoodRepo),
            mealLogRepositoryProvider.overrideWithValue(fakeLogRepo),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);
        container.read(selectedDateProvider.notifier).setDate(today);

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

        // 1) Breakfast is empty today & had items yesterday -> scroll into view and verify "Ontem" shortcut;
        //    Snack is empty today & had NO items yesterday -> shortcut MUST NOT appear.
        final homeScrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('meal_quick_copy_yesterday_breakfast')),
          200,
          scrollable: homeScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('meal_quick_copy_yesterday_breakfast')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('meal_quick_copy_yesterday_snack')),
          findsNothing,
        );

        // Open Breakfast ⋮ menu -> "Copiar de ontem" present; tap it for 1-tap copy!
        await tester.tap(find.byKey(const Key('meal_section_menu_breakfast')));
        await tester.pumpAndSettle();
        expect(find.text('Copiar de ontem'), findsOneWidget);
        await tester.tap(find.text('Copiar de ontem'));
        await tester.pumpAndSettle();

        final todayLogsAfterCopy = await fakeLogRepo.getLogsForDate('2026-12-30');
        final copiedBreakfast = todayLogsAfterCopy
            .where((e) => e.mealType == MealType.breakfast)
            .toList();
        expect(copiedBreakfast, hasLength(1));
        expect(copiedBreakfast.single.id, isNot('yest-bf-1'));
        expect(copiedBreakfast.single.foodName, 'Aveia em flocos');
        expect(copiedBreakfast.single.grams, 50);
        expect(copiedBreakfast.single.syncedAt, isNull);

        // 2) Open Lunch ⋮ menu -> tap "Salvar como receita" -> opens RecipeEditorSheet
        //    pre-populated with Lunch's 2 items and raw sum 270g!
        final lunchMenu = find.byKey(const Key('meal_section_menu_lunch'));
        await tester.scrollUntilVisible(
          lunchMenu,
          200,
          scrollable: homeScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(lunchMenu);
        await tester.pumpAndSettle();

        expect(find.text('Copiar refeição...'), findsOneWidget);
        expect(find.text('Salvar como receita'), findsOneWidget);
        await tester.tap(find.text('Salvar como receita'));
        await tester.pumpAndSettle();

        expect(find.byType(RecipeEditorSheet), findsOneWidget);
        final yieldField = tester.widget<TextField>(
          find.byKey(const Key('recipe_yield_field')),
        );
        expect(yieldField.controller?.text, '270');
      },
    );
  });

  // ===========================================================================
  // 5.3 Redesigned ManualSearchScreen (Zero TabBar, 4 Chips, Badge Taxonomy)
  // ===========================================================================
  group('Section 5.3 — Redesigned ManualSearchScreen & Semantic Badge Taxonomy', () {
    testWidgets(
      'has zero TabBar, renders 4 chips (Todos/TACO/Meus/Receitas), separates simple custom from recipes newest-first, and enforces TACO verified green & Receita violet without Personalizado duplication',
      (tester) async {
        final tacoItem = FoodItem(
          id: 'taco_arroz',
          name: 'Arroz, tipo 1, cozido',
          category: 'Cereais',
          source: FoodSource.taco,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          defaultServingG: 100,
          updatedAt: DateTime.utc(2026, 1, 1),
        );
        final oldSimple = FoodItem(
          id: 'custom_old_simple',
          name: 'Pasta de Amendoim Antiga',
          category: 'Meus Alimentos',
          source: FoodSource.custom,
          kcalPer100g: 580,
          proteinPer100g: 25,
          carbsPer100g: 18,
          fatPer100g: 46,
          updatedAt: DateTime.utc(2026, 12, 10, 10, 0),
        );
        final newSimple = FoodItem(
          id: 'custom_new_simple',
          name: 'Iogurte Proteico Novo',
          category: 'Meus Alimentos',
          source: FoodSource.custom,
          kcalPer100g: 65,
          proteinPer100g: 10,
          carbsPer100g: 5,
          fatPer100g: 0.5,
          updatedAt: DateTime.utc(2026, 12, 29, 18, 0),
        );
        final oldRecipe = FoodItem(
          id: 'custom_recipe_old',
          name: 'Sopa Antiga',
          category: 'Receitas',
          source: FoodSource.custom,
          kcalPer100g: 80,
          proteinPer100g: 8,
          carbsPer100g: 9,
          fatPer100g: 1.5,
          defaultServingG: 300,
          updatedAt: DateTime.utc(2026, 12, 15, 10, 0),
          recipeYieldG: 1000,
          recipeIngredients: [
            RecipeIngredient(
              id: 'r1',
              name: 'Legumes',
              source: 'TACO',
              grams: 1000,
              kcalPer100g: 80,
              proteinPer100g: 8,
              carbsPer100g: 9,
              fatPer100g: 1.5,
            ),
          ],
        );
        final newRecipe = FoodItem(
          id: 'custom_recipe_new',
          name: 'Panela Fit Nova',
          category: 'Receitas',
          source: FoodSource.custom,
          kcalPer100g: 145,
          proteinPer100g: 20,
          carbsPer100g: 8,
          fatPer100g: 3.5,
          defaultServingG: 200,
          updatedAt: DateTime.utc(2026, 12, 30, 12, 0),
          recipeYieldG: 1450,
          recipeIngredients: [
            RecipeIngredient(
              id: 'r2',
              name: 'Frango',
              source: 'TACO',
              grams: 1600,
              kcalPer100g: 131,
              proteinPer100g: 18,
              carbsPer100g: 7,
              fatPer100g: 3,
            ),
          ],
        );

        final fakeFoodRepo = _InMemoryFoodRepo(
          [tacoItem, oldSimple, newSimple, oldRecipe, newRecipe],
          recentIds: const {'taco_arroz'},
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              foodRepositoryProvider.overrideWithValue(fakeFoodRepo),
              mealLogRepositoryProvider.overrideWithValue(_InMemoryMealLogRepo()),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: const ManualSearchScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Zero TabBar & exactly 4 filter chips
        expect(find.byType(TabBar), findsNothing);
        expect(find.byKey(const Key('search_filter_all')), findsOneWidget);
        expect(find.byKey(const Key('search_filter_taco')), findsOneWidget);
        expect(find.byKey(const Key('search_filter_custom')), findsOneWidget);
        expect(find.byKey(const Key('search_filter_recipes')), findsOneWidget);

        // 2) TACO badge uses verified green (FoodBadgeStyle.tacoColor + verified_rounded icon)
        final tacoBadgeFinder = find.byKey(
          const Key('food_tile_source_badge_taco_arroz'),
        );
        expect(tacoBadgeFinder, findsOneWidget);
        final tacoBadge = tester.widget<FoodSourceBadge>(tacoBadgeFinder);
        expect(tacoBadge.style.color, FoodBadgeStyle.tacoColor);
        expect(tacoBadge.style.icon, Icons.verified_rounded);

        // 3) Chip "Meus" displays ONLY simple custom foods newest-first (no recipes!)
        await tester.tap(find.byKey(const Key('search_filter_custom')));
        await tester.pumpAndSettle();

        expect(find.text('Iogurte Proteico Novo'), findsOneWidget);
        expect(find.text('Pasta de Amendoim Antiga'), findsOneWidget);
        expect(find.text('Panela Fit Nova'), findsNothing);
        expect(find.text('Sopa Antiga'), findsNothing);
        expect(
          tester.getTopLeft(find.text('Iogurte Proteico Novo')).dy,
          lessThan(tester.getTopLeft(find.text('Pasta de Amendoim Antiga')).dy),
        );

        // 4) Chip "Receitas" displays ONLY recipes newest-first with violet Receita badge
        //    and ZERO "Personalizado" badge duplication!
        await tester.tap(find.byKey(const Key('search_filter_recipes')));
        await tester.pumpAndSettle();

        expect(find.text('Panela Fit Nova'), findsOneWidget);
        expect(find.text('Sopa Antiga'), findsOneWidget);
        expect(find.text('Iogurte Proteico Novo'), findsNothing);
        expect(find.text('Personalizado'), findsNothing);
        expect(
          tester.getTopLeft(find.text('Panela Fit Nova')).dy,
          lessThan(tester.getTopLeft(find.text('Sopa Antiga')).dy),
        );

        final recipeBadge = tester.widget<FoodSourceBadge>(
          find.byKey(const Key('food_tile_recipe_badge_custom_recipe_new')),
        );
        expect(recipeBadge.style.color, FoodBadgeStyle.recipeColor);
        expect(recipeBadge.style.label, 'Receita');
      },
    );
  });

  // ===========================================================================
  // 5.4 Decluttered ReviewItemsSheet (Scrollable Agrupar como Receita vs Sticky Footer)
  // ===========================================================================
  group('Section 5.4 — ReviewItemsSheet Decluttered Footer', () {
    testWidgets(
      'Agrupar como Receita renders ONLY with >= 2 items inside scrollable row next to Adicionar da base, never inside sticky footer',
      (tester) async {
        const item1 = DraftMealItem(
          tempId: 'r1',
          name: 'Alimento Externo 1',
          grams: 100,
          kcalPer100g: 200,
          proteinPer100g: 15,
          carbsPer100g: 20,
          fatPer100g: 6,
          nutritionSource: NutritionDataSource.openFoodFacts,
          canSaveAsCustomFood: true,
        );
        const item2 = DraftMealItem(
          tempId: 'r2',
          name: 'Alimento TACO 2',
          grams: 150,
          kcalPer100g: 130,
          proteinPer100g: 25,
          carbsPer100g: 0,
          fatPer100g: 3,
          nutritionSource: NutritionDataSource.taco,
        );

        // With 1 item: Agrupar como Receita hidden everywhere; sticky footer has Confirm + Só salvar na base (1)
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: ReviewItemsSheet(
                key: ValueKey('one_item'),
                initialItems: [item1],
                initialMealType: MealType.lunch,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('review_group_as_recipe_button')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('review_sticky_footer')),
            matching: find.byKey(const Key('review_confirm_button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('review_sticky_footer')),
            matching: find.byKey(const Key('review_save_catalog_only_button')),
          ),
          findsOneWidget,
        );

        // With 2 items: Agrupar como Receita is INSIDE review_scrollable_actions_row
        // next to review_add_from_base_button, and NEVER inside review_sticky_footer!
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: ReviewItemsSheet(
                key: ValueKey('two_items'),
                initialItems: [item1, item2],
                initialMealType: MealType.lunch,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollRow = find.byKey(const Key('review_scrollable_actions_row'));
        final stickyFooter = find.byKey(const Key('review_sticky_footer'));

        // Scroll the vertical ListView inside ReviewItemsSheet so the scrollable actions row is visible
        final listScrollable = find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(
          scrollRow,
          200,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: scrollRow,
            matching: find.byKey(const Key('review_add_from_base_button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: scrollRow,
            matching: find.byKey(const Key('review_group_as_recipe_button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: stickyFooter,
            matching: find.byKey(const Key('review_group_as_recipe_button')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: stickyFooter,
            matching: find.byKey(const Key('review_confirm_button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: stickyFooter,
            matching: find.byKey(const Key('review_save_catalog_only_button')),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ReviewItemsSheet action row renders Adicionar and Criar Receita cleanly on 360x800 without overflow or ellipsis',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const item1 = DraftMealItem(
          tempId: 'c360_1',
          name: 'Alimento Base 1',
          grams: 120,
          kcalPer100g: 150,
          proteinPer100g: 20,
          carbsPer100g: 5,
          fatPer100g: 4,
          nutritionSource: NutritionDataSource.taco,
        );
        const item2 = DraftMealItem(
          tempId: 'c360_2',
          name: 'Alimento Base 2',
          grams: 80,
          kcalPer100g: 210,
          proteinPer100g: 8,
          carbsPer100g: 30,
          fatPer100g: 6,
          nutritionSource: NutritionDataSource.custom,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: ReviewItemsSheet(
                key: ValueKey('compact_360_two_items'),
                initialItems: [item1, item2],
                initialMealType: MealType.lunch,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollRow = find.byKey(const Key('review_scrollable_actions_row'));
        final listScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          scrollRow,
          200,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();

        // Zero RenderFlex overflow exceptions during layout/paint
        expect(tester.takeException(), isNull);

        final addBtnFinder = find.byKey(const Key('review_add_from_base_button'));
        final recipeBtnFinder = find.byKey(
          const Key('review_group_as_recipe_button'),
        );
        expect(addBtnFinder, findsOneWidget);
        expect(recipeBtnFinder, findsOneWidget);

        // Full labels present on single line without ellipsis
        final addTextFinder = find.descendant(
          of: addBtnFinder,
          matching: find.text('Adicionar'),
        );
        final recipeTextFinder = find.descendant(
          of: recipeBtnFinder,
          matching: find.text('Criar Receita'),
        );
        expect(addTextFinder, findsOneWidget);
        expect(recipeTextFinder, findsOneWidget);

        final addTextWidget = tester.widget<Text>(addTextFinder);
        final recipeTextWidget = tester.widget<Text>(recipeTextFinder);
        expect(addTextWidget.maxLines, 1);
        expect(addTextWidget.overflow, isNot(TextOverflow.ellipsis));
        expect(recipeTextWidget.maxLines, 1);
        expect(recipeTextWidget.overflow, isNot(TextOverflow.ellipsis));

        // Both buttons fit strictly inside the 360dp viewport without overlap
        final addRect = tester.getRect(addBtnFinder);
        final recipeRect = tester.getRect(recipeBtnFinder);
        expect(addRect.left, greaterThanOrEqualTo(0));
        expect(recipeRect.right, lessThanOrEqualTo(360));
        expect(addRect.right, lessThan(recipeRect.left));
      },
    );
  });
}
