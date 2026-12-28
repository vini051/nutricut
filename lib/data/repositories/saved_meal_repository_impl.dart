import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';
import 'package:nutricut/domain/repositories/saved_meal_repository.dart';

class SavedMealRepositoryImpl implements SavedMealRepository {
  final AppDatabase _appDb;

  SavedMealRepositoryImpl(this._appDb);

  @override
  Future<List<SavedMeal>> getSavedMeals({bool includeDeleted = false}) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'saved_meals',
      where: includeDeleted ? null : 'deleted_at IS NULL',
      orderBy: 'updated_at DESC',
    );
    return rows.map(SavedMeal.fromDbMap).toList();
  }

  @override
  Future<void> saveSavedMeal(SavedMeal meal) async {
    final db = await _appDb.database;
    await db.insert(
      'saved_meals',
      meal.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
  }

  @override
  Future<void> softDeleteSavedMeal(String id) async {
    final db = await _appDb.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'saved_meals',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
  }

  @override
  Future<void> upsertManyFromSync(List<SavedMeal> meals) async {
    if (meals.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final meal in meals) {
        batch.insert(
          'saved_meals',
          meal.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }
}
