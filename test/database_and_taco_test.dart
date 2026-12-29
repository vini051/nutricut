import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/data/repositories/saved_meal_repository_impl.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDatabase> createInMemoryDb() async {
    return AppDatabase(
      overrideDbPath: inMemoryDatabasePath,
      tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
    );
  }

  test('seeds full 597+ TACO catalog and ranks smart token/polarity queries accurately', () async {
    final appDb = await createInMemoryDb();
    addTearDown(appDb.close);

    final foodRepo = FoodRepositoryImpl(appDb);
    final totalCount = await foodRepo.countFoods();
    expect(totalCount, greaterThanOrEqualTo(597));

    // Ready-to-eat preference + punctuation-stripped match on official TACO comma names
    final feijao = await foodRepo.searchFoods('feijao carioca');
    expect(feijao, isNotEmpty);
    expect(TextNormalizer.normalize(feijao.first.name), contains('feijao carioca'));
    expect(feijao.first.name.toLowerCase(), contains('cozido'));

    // Colloquial alias + modifier scoring
    final frango = await foodRepo.searchFoods('frango grelhado');
    expect(frango, isNotEmpty);
    expect(frango.first.proteinPer100g, greaterThanOrEqualTo(30.0));

    // Nutritional polarity preservation: "sem pele" must beat "com pele"
    final frangoSemPele = await foodRepo.searchFoods('peito de frango sem pele');
    expect(frangoSemPele, isNotEmpty);
    expect(frangoSemPele.first.name.toLowerCase(), contains('sem pele'));

    // Fuzzy token search: "jabuticaba com casca" -> "Jabuticaba, crua" (official TACO #203)
    final jabuticaba = await foodRepo.searchFoods('jabuticaba com casca');
    expect(jabuticaba, isNotEmpty);
    expect(jabuticaba.first.name, 'Jabuticaba, crua');
    expect(jabuticaba.first.source, FoodSource.taco);
    expect(jabuticaba.first.kcalPer100g, closeTo(58.1, 0.2));

    // TACO asterisk ('*') dairy rows must have valid TBCA fallback macros (never 0 kcal!)
    final leiteIntegral = await foodRepo.findById('taco_458');
    expect(leiteIntegral, isNotNull);
    expect(leiteIntegral!.kcalPer100g, greaterThan(50));
    expect(leiteIntegral.proteinPer100g, greaterThan(2.5));

    final leiteDesnatado = await foodRepo.findById('taco_457');
    expect(leiteDesnatado, isNotNull);
    expect(leiteDesnatado!.kcalPer100g, greaterThan(25));

    final acai = await foodRepo.searchFoods('acai');
    expect(acai, isNotEmpty);
  });

  test('DB v2->v3 upgrade refreshes full TACO catalog cleanly without erasing user logs or custom foods', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('nutricut_v2_to_v3_mig_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final dbPath = p.join(tempDir.path, 'legacy_v2.db');

    // Create a realistic legacy v2 DB containing stale TACO v2 row, a custom food, and a meal log
    final legacyDb = await openDatabase(
      dbPath,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE foods (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, brand TEXT, category TEXT NOT NULL,
            barcode TEXT, source TEXT NOT NULL, kcal_100g REAL NOT NULL, protein_100g REAL NOT NULL,
            carbs_100g REAL NOT NULL, fat_100g REAL NOT NULL, fiber_100g REAL NOT NULL DEFAULT 0,
            default_serving_g REAL NOT NULL DEFAULT 100, default_serving_label TEXT,
            aliases TEXT, normalized_search TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
          );
        ''');
        await db.execute('''
          CREATE TABLE meal_logs (
            id TEXT PRIMARY KEY, date TEXT NOT NULL, year_month TEXT NOT NULL,
            meal_type TEXT NOT NULL, food_id TEXT, food_name TEXT NOT NULL,
            grams REAL NOT NULL, kcal_100g REAL NOT NULL, protein_100g REAL NOT NULL,
            carbs_100g REAL NOT NULL, fat_100g REAL NOT NULL, fiber_100g REAL NOT NULL DEFAULT 0,
            source TEXT NOT NULL DEFAULT 'manual', notes TEXT,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
          );
        ''');
        await db.execute(
          'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);',
        );
        // Stale v2 TACO entry with legacy ID
        await db.insert('foods', {
          'id': 'taco_legacy_old',
          'name': 'Antigo TACO Fantasma',
          'category': 'Outros',
          'source': 'taco',
          'kcal_100g': 99.0,
          'protein_100g': 1.0,
          'carbs_100g': 1.0,
          'fat_100g': 1.0,
          'fiber_100g': 0.0,
          'default_serving_g': 100,
          'normalized_search': 'antigo taco fantasma',
          'updated_at': '2026-01-01T00:00:00Z',
        });
        // User custom food with punctuation in its old normalized_search
        await db.insert('foods', {
          'id': 'custom_user_99',
          'name': 'Bolo Fit, Caseiro (Aveia/Banana)',
          'brand': 'Caseiro',
          'category': 'Meus Alimentos',
          'source': 'custom',
          'kcal_100g': 185.0,
          'protein_100g': 9.5,
          'carbs_100g': 24.0,
          'fat_100g': 5.2,
          'fiber_100g': 3.1,
          'default_serving_g': 80,
          'normalized_search': 'bolo fit, caseiro (aveia/banana)',
          'updated_at': '2026-12-20T10:00:00Z',
        });
        // Existing daily meal log
        await db.insert('meal_logs', {
          'id': 'log-keep-1',
          'date': '2026-12-28',
          'year_month': '2026-12',
          'meal_type': 'breakfast',
          'food_id': 'custom_user_99',
          'food_name': 'Bolo Fit, Caseiro (Aveia/Banana)',
          'grams': 80,
          'kcal_100g': 185.0,
          'protein_100g': 9.5,
          'carbs_100g': 24.0,
          'fat_100g': 5.2,
          'fiber_100g': 3.1,
          'source': 'manual',
          'created_at': '2026-12-28T08:00:00Z',
          'updated_at': '2026-12-28T08:00:00Z',
        });
        await db.insert('app_meta', {'key': 'taco_seed_version', 'value': '2'});
      },
    );
    await legacyDb.close();

    // Open with AppDatabase v3
    final appDb = AppDatabase(
      overrideDbPath: dbPath,
      tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
    );
    addTearDown(appDb.close);

    final foodRepo = FoodRepositoryImpl(appDb);
    final logRepo = MealLogRepositoryImpl(appDb);

    // 1. Stale ghost TACO entry purged; full 597+ TACO catalog seeded cleanly
    expect(await foodRepo.findById('taco_legacy_old'), isNull);
    expect(await foodRepo.countFoods(), greaterThanOrEqualTo(598));
    expect((await foodRepo.findById('taco_203'))?.name, 'Jabuticaba, crua');

    // 2. User custom food preserved AND re-normalized without punctuation
    final custom = await foodRepo.findById('custom_user_99');
    expect(custom, isNotNull);
    expect(custom!.name, 'Bolo Fit, Caseiro (Aveia/Banana)');
    final customSearch = await foodRepo.searchFoods('bolo fit aveia banana');
    expect(customSearch, isNotEmpty);
    expect(customSearch.first.id, 'custom_user_99');

    // 3. Existing daily meal log preserved intact
    final logs = await logRepo.getLogsForDate('2026-12-28');
    expect(logs.length, 1);
    expect(logs.first.id, 'log-keep-1');
  });

  test('CRUD logs and custom foods enqueue correct partitioned GitHub paths', () async {
    final appDb = await createInMemoryDb();
    addTearDown(appDb.close);

    final foodRepo = FoodRepositoryImpl(appDb);
    final logRepo = MealLogRepositoryImpl(appDb);
    final savedMealRepo = SavedMealRepositoryImpl(appDb);
    final now = DateTime.utc(2026, 12, 28, 13, 0);

    // Save a custom food -> marks data/custom_foods.json dirty
    final custom = FoodItem(
      id: 'custom_test_1',
      name: 'Iogurte Proteico Teste',
      brand: 'MarcaX',
      category: 'Laticínios',
      barcode: '7890001112223',
      source: FoodSource.custom,
      kcalPer100g: 60,
      proteinPer100g: 10,
      carbsPer100g: 4,
      fatPer100g: 0.4,
      updatedAt: now,
    );
    await foodRepo.saveFood(custom);
    final foundByBarcode = await foodRepo.findByBarcode('7890001112223');
    expect(foundByBarcode?.name, 'Iogurte Proteico Teste');

    // Save a meal log -> marks logs/2026-12.json dirty
    final entry = MealLogEntry(
      id: 'uuid-log-1',
      date: '2026-12-28',
      mealType: MealType.lunch,
      foodId: custom.id,
      foodName: custom.name,
      grams: 160,
      kcalPer100g: 60,
      proteinPer100g: 10,
      carbsPer100g: 4,
      fatPer100g: 0.4,
      createdAt: now,
      updatedAt: now,
    );
    await logRepo.saveEntries([entry]);

    final dayLogs = await logRepo.getLogsForDate('2026-12-28');
    expect(dayLogs.length, 1);
    expect(dayLogs.first.protein, closeTo(16.0, 0.01));

    // Save favorite meal
    await savedMealRepo.saveSavedMeal(
      SavedMeal(
        id: 'fav-1',
        name: 'Lanche Proteico',
        defaultMealType: MealType.snack,
        items: [
          SavedMealItem(
            foodId: custom.id,
            foodName: custom.name,
            grams: 160,
            kcalPer100g: 60,
            proteinPer100g: 10,
            carbsPer100g: 4,
            fatPer100g: 0.4,
          ),
        ],
        updatedAt: now,
      ),
    );
    expect((await savedMealRepo.getSavedMeals()).length, 1);

    final dirtyPaths = await appDb.getDirtyPaths();
    expect(dirtyPaths, contains(AppConstants.githubCustomFoodsPath));
    expect(dirtyPaths, contains('logs/2026-12.json'));

    // Soft-delete hides entry from daily view while preserving tombstone for sync
    await logRepo.softDeleteEntry(entry.id);
    expect(await logRepo.getLogsForDate('2026-12-28'), isEmpty);
    final allMonthWithTombstones =
        await logRepo.getLogsForMonth('2026-12', includeDeleted: true);
    expect(allMonthWithTombstones.length, 1);
    expect(allMonthWithTombstones.first.isDeleted, isTrue);
  });
}
