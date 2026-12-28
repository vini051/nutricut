import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';

class FoodRepositoryImpl implements FoodRepository {
  final AppDatabase _appDb;

  FoodRepositoryImpl(this._appDb);

  @override
  Future<List<FoodItem>> searchFoods(String query, {int limit = 40}) async {
    final db = await _appDb.database;
    final normalized = TextNormalizer.normalize(query);

    if (normalized.isEmpty) {
      // Return custom foods first, then popular TACO staples
      final rows = await db.query(
        'foods',
        where: 'deleted_at IS NULL',
        orderBy:
            "CASE WHEN source != 'taco' THEN 0 ELSE 1 END, name COLLATE NOCASE ASC",
        limit: limit,
      );
      return rows.map(FoodItem.fromDbMap).toList();
    }

    // Multi-token accent-insensitive AND search (e.g. "frango grelhado" or "pao integral")
    final tokens = normalized.split(' ').where((t) => t.isNotEmpty).toList();
    final whereClauses = <String>['deleted_at IS NULL'];
    final whereArgs = <Object?>[];

    for (final token in tokens) {
      whereClauses.add('normalized_search LIKE ?');
      whereArgs.add('%$token%');
    }

    final rows = await db.query(
      'foods',
      where: whereClauses.join(' AND '),
      whereArgs: whereArgs,
      orderBy:
          "CASE WHEN source != 'taco' THEN 0 ELSE 1 END, LENGTH(name) ASC, name COLLATE NOCASE ASC",
      limit: limit * 2,
    );
    if (rows.isNotEmpty) {
      final ranked = _rankResults(
        rows.map(FoodItem.fromDbMap).toList(),
        normalized,
      );
      return ranked.take(limit).toList();
    }
    return [];
  }

  List<FoodItem> _rankResults(List<FoodItem> items, String normalizedQuery) {
    items.sort((a, b) {
      final aName = TextNormalizer.normalize(a.name);
      final bName = TextNormalizer.normalize(b.name);
      final aStarts = aName.startsWith(normalizedQuery) ? 0 : 1;
      final bStarts = bName.startsWith(normalizedQuery) ? 0 : 1;
      if (aStarts != bStarts) return aStarts.compareTo(bStarts);

      final aContainsName = aName.contains(normalizedQuery) ? 0 : 1;
      final bContainsName = bName.contains(normalizedQuery) ? 0 : 1;
      if (aContainsName != bContainsName) {
        return aContainsName.compareTo(bContainsName);
      }

      if (a.source != b.source) {
        if (a.source != FoodSource.taco) return -1;
        if (b.source != FoodSource.taco) return 1;
      }
      return a.name.length.compareTo(b.name.length);
    });
    return items;
  }

  @override
  Future<FoodItem?> findByBarcode(String barcode) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'foods',
      where: 'barcode = ? AND deleted_at IS NULL',
      whereArgs: [barcode.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FoodItem.fromDbMap(rows.first);
  }

  @override
  Future<FoodItem?> findById(String id) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'foods',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FoodItem.fromDbMap(rows.first);
  }

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async {
    final db = await _appDb.database;
    final where = includeDeleted
        ? "source != 'taco'"
        : "source != 'taco' AND deleted_at IS NULL";
    final rows = await db.query(
      'foods',
      where: where,
      orderBy: 'updated_at DESC',
    );
    return rows.map(FoodItem.fromDbMap).toList();
  }

  @override
  Future<void> saveFood(FoodItem item) async {
    final db = await _appDb.database;
    await db.insert(
      'foods',
      item.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (item.isCustomSyncable) {
      await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
    }
  }

  @override
  Future<void> softDeleteFood(String id) async {
    final db = await _appDb.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'foods',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
  }

  @override
  Future<void> upsertMany(List<FoodItem> items) async {
    if (items.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final item in items) {
        batch.insert(
          'foods',
          item.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<int> countFoods() async {
    final db = await _appDb.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM foods WHERE deleted_at IS NULL',
    );
    return (result.first['cnt'] as num?)?.toInt() ?? 0;
  }
}
