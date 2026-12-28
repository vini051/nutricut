import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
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

  test('seeds >=150 TACO foods and supports accent-insensitive SQLite search', () async {
    final appDb = await createInMemoryDb();
    addTearDown(appDb.close);

    final foodRepo = FoodRepositoryImpl(appDb);
    final totalCount = await foodRepo.countFoods();
    expect(totalCount, greaterThanOrEqualTo(150));

    final feijao = await foodRepo.searchFoods('feijao carioca');
    expect(feijao, isNotEmpty);
    expect(feijao.first.name.toLowerCase(), contains('feijão carioca'));

    final frango = await foodRepo.searchFoods('frango grelhado');
    expect(frango, isNotEmpty);
    expect(frango.first.proteinPer100g, greaterThanOrEqualTo(30.0));

    final acai = await foodRepo.searchFoods('acai');
    expect(acai, isNotEmpty);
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
