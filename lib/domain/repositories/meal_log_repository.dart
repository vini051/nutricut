import 'package:nutricut/domain/entities/meal_log_entry.dart';

abstract class MealLogRepository {
  Future<List<MealLogEntry>> getLogsForDate(String isoDate);
  Future<List<MealLogEntry>> getLogsForMonth(
    String yearMonth, {
    bool includeDeleted = true,
  });
  Future<List<String>> getDistinctLoggedMonths();
  Future<void> saveEntries(List<MealLogEntry> entries);
  Future<void> updateEntry(MealLogEntry entry);
  Future<void> softDeleteEntry(String id);
  Future<void> upsertManyFromSync(List<MealLogEntry> entries);
  Future<void> markSynced(List<String> ids, DateTime syncedAt);
  Future<void> hardDeleteByIds(List<String> ids);
}
