import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';

class MealLogRepositoryImpl implements MealLogRepository {
  final AppDatabase _appDb;

  MealLogRepositoryImpl(this._appDb);

  @override
  Future<List<MealLogEntry>> getLogsForDate(String isoDate) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'meal_logs',
      where: 'date = ? AND deleted_at IS NULL',
      whereArgs: [isoDate],
      orderBy: 'created_at ASC',
    );
    return rows.map(MealLogEntry.fromDbMap).toList();
  }

  @override
  Future<List<MealLogEntry>> getLogsForMonth(
    String yearMonth, {
    bool includeDeleted = true,
  }) async {
    final db = await _appDb.database;
    final where = includeDeleted
        ? 'year_month = ?'
        : 'year_month = ? AND deleted_at IS NULL';
    final rows = await db.query(
      'meal_logs',
      where: where,
      whereArgs: [yearMonth],
      orderBy: 'date ASC, created_at ASC',
    );
    return rows.map(MealLogEntry.fromDbMap).toList();
  }

  @override
  Future<List<String>> getDistinctLoggedMonths() async {
    final db = await _appDb.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT year_month FROM meal_logs ORDER BY year_month DESC',
    );
    return rows.map((r) => r['year_month'] as String).toList();
  }

  @override
  Future<void> saveEntries(List<MealLogEntry> entries) async {
    if (entries.isEmpty) return;
    final db = await _appDb.database;
    final affectedMonths = <String>{};

    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in entries) {
        affectedMonths.add(entry.yearMonth);
        batch.insert(
          'meal_logs',
          entry.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });

    for (final ym in affectedMonths) {
      await _appDb.markPathDirty(AppConstants.githubMonthlyLogPath(ym));
    }
  }

  @override
  Future<void> updateEntry(MealLogEntry entry) async {
    final db = await _appDb.database;
    DateTime? preservedSyncedAt = entry.syncedAt;
    if (preservedSyncedAt == null) {
      final existing = await db.query(
        'meal_logs',
        columns: ['synced_at'],
        where: 'id = ?',
        whereArgs: [entry.id],
        limit: 1,
      );
      if (existing.isNotEmpty && existing.first['synced_at'] != null) {
        preservedSyncedAt = DateTime.tryParse(
          existing.first['synced_at'] as String,
        );
      }
    }
    final updated = entry.copyWith(
      updatedAt: DateTime.now().toUtc(),
      syncedAt: preservedSyncedAt,
    );
    await db.insert(
      'meal_logs',
      updated.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _appDb.markPathDirty(
      AppConstants.githubMonthlyLogPath(updated.yearMonth),
    );
  }

  @override
  Future<void> softDeleteEntry(String id) async {
    final db = await _appDb.database;
    final existing = await db.query(
      'meal_logs',
      columns: ['year_month', 'synced_at'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) return;

    final syncedAtRaw = existing.first['synced_at'] as String?;
    final wasSynced = syncedAtRaw != null && syncedAtRaw.trim().isNotEmpty;
    if (!wasSynced) {
      // Never synced to GitHub: hard DELETE locally (zero tombstone generated).
      await db.delete('meal_logs', where: 'id = ?', whereArgs: [id]);
      return;
    }

    final ym = existing.first['year_month'] as String;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'meal_logs',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _appDb.markPathDirty(AppConstants.githubMonthlyLogPath(ym));
  }

  @override
  Future<void> upsertManyFromSync(List<MealLogEntry> entries) async {
    if (entries.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in entries) {
        batch.insert(
          'meal_logs',
          entry.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {
    if (ids.isEmpty) return;
    final db = await _appDb.database;
    final iso = syncedAt.toUtc().toIso8601String();
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in ids) {
        batch.update(
          'meal_logs',
          {'synced_at': iso},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in ids) {
        batch.delete('meal_logs', where: 'id = ?', whereArgs: [id]);
      }
      await batch.commit(noResult: true);
    });
  }
}
