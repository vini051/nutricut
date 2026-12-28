import 'package:flutter_test/flutter_test.dart';
import 'package:nutricut/data/remote/github_sync_service.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

void main() {
  MealLogEntry makeLog({
    required String id,
    required double grams,
    required DateTime updatedAt,
    DateTime? deletedAt,
  }) {
    return MealLogEntry(
      id: id,
      date: '2026-12-28',
      mealType: MealType.lunch,
      foodName: 'Peito de frango grelhado',
      grams: grams,
      kcalPer100g: 159,
      proteinPer100g: 32,
      carbsPer100g: 0,
      fatPer100g: 2.5,
      createdAt: DateTime.utc(2026, 12, 28, 12, 0),
      updatedAt: updatedAt,
      deletedAt: deletedAt,
    );
  }

  group('GitHubSyncService UUID + updated_at LWW merge', () {
    test('merges local-only, remote-only, and conflicting records deterministically', () {
      final t1 = DateTime.utc(2026, 12, 28, 12, 0);
      final t2 = DateTime.utc(2026, 12, 28, 12, 5);
      final t3 = DateTime.utc(2026, 12, 28, 12, 10);

      final local = [
        // Local-only record -> should push to remote
        makeLog(id: 'local-only', grams: 150, updatedAt: t1),
        // Conflict where remote is newer -> remote wins
        makeLog(id: 'conflict-remote-newer', grams: 100, updatedAt: t1),
        // Conflict where local is newer -> local wins
        makeLog(id: 'conflict-local-newer', grams: 200, updatedAt: t3),
      ];

      final remote = [
        // Remote-only record -> should pull locally
        makeLog(id: 'remote-only', grams: 120, updatedAt: t1),
        // Conflict where remote is newer (soft deleted!) -> tombstone wins
        makeLog(
          id: 'conflict-remote-newer',
          grams: 100,
          updatedAt: t2,
          deletedAt: t2,
        ),
        // Conflict where remote is older -> ignored
        makeLog(id: 'conflict-local-newer', grams: 150, updatedAt: t2),
      ];

      final result = GitHubSyncService.mergeLogs(local, remote);

      expect(result.merged.length, 4);
      expect(result.remoteNeedsUpdate, isTrue);

      final byId = {for (final e in result.merged) e.id: e};
      expect(byId['local-only']!.grams, 150);
      expect(byId['remote-only']!.grams, 120);
      expect(byId['conflict-remote-newer']!.isDeleted, isTrue);
      expect(byId['conflict-local-newer']!.grams, 200);

      // Only remote-only and conflict-remote-newer need local SQLite upsert
      final localUpsertIds = result.toUpdateLocally.map((e) => e.id).toSet();
      expect(localUpsertIds, {'remote-only', 'conflict-remote-newer'});
    });

    test('local deletion tombstone beats older remote item and never resurrects on next pull', () {
      final createdAt = DateTime.utc(2026, 12, 28, 12, 0);
      final deletedAt = DateTime.utc(2026, 12, 28, 12, 15);

      // Local device deleted the entry (soft-delete tombstone with newer updatedAt)
      final local = [
        makeLog(
          id: 'deleted-item',
          grams: 150,
          updatedAt: deletedAt,
          deletedAt: deletedAt,
        ),
      ];

      // Remote GitHub still holds the older non-deleted version
      final staleRemote = [
        makeLog(
          id: 'deleted-item',
          grams: 150,
          updatedAt: createdAt,
        ),
      ];

      final firstSync = GitHubSyncService.mergeLogs(local, staleRemote);
      expect(firstSync.remoteNeedsUpdate, isTrue);
      expect(firstSync.toUpdateLocally, isEmpty);
      expect(firstSync.merged.single.isDeleted, isTrue);
      expect(firstSync.merged.single.deletedAt, deletedAt);

      // Next pull after push: remote now has the tombstone too -> stays deleted
      final secondSync = GitHubSyncService.mergeLogs(local, firstSync.merged);
      expect(secondSync.remoteNeedsUpdate, isFalse);
      expect(secondSync.merged.single.isDeleted, isTrue);
    });
  });
}
