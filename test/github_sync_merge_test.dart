import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/github_sync_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/data/repositories/saved_meal_repository_impl.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/user_settings.dart';

class _SyncTestSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGithubPat() async => 'github_pat_test_secret_12345';

  @override
  Future<bool> hasGithubPat() async => true;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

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

  FoodItem makeCustomFood({
    required String id,
    required String name,
    required double kcalPer100g,
    required DateTime updatedAt,
    DateTime? deletedAt,
  }) {
    return FoodItem(
      id: id,
      name: name,
      category: 'Meus Alimentos',
      source: FoodSource.custom,
      kcalPer100g: kcalPer100g,
      proteinPer100g: 8,
      carbsPer100g: 30,
      fatPer100g: 10,
      defaultServingG: 50,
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

      final local = [
        makeLog(
          id: 'deleted-item',
          grams: 150,
          updatedAt: deletedAt,
          deletedAt: deletedAt,
        ),
      ];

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

      final secondSync = GitHubSyncService.mergeLogs(local, firstSync.merged);
      expect(secondSync.remoteNeedsUpdate, isFalse);
      expect(secondSync.merged.single.isDeleted, isTrue);
    });
  });

  group('Phase 3.4 — Custom Foods CRUD + Tombstone + 409/422 Conflict Re-merge + UTF-8', () {
    test('mergeCustomFoods preserves tombstones against stale remote snapshots and breaks exact timestamp ties in favor of deletion', () {
      final t1 = DateTime.utc(2026, 12, 28, 10, 0);
      final t2 = DateTime.utc(2026, 12, 28, 11, 0);

      final local = [
        // Deleted locally after remote snapshot
        makeCustomFood(
          id: 'cf_deleted_local',
          name: 'Pão de Queijo',
          kcalPer100g: 310,
          updatedAt: t2,
          deletedAt: t2,
        ),
        // Exact timestamp tie where local is tombstoned -> tombstone must win
        makeCustomFood(
          id: 'cf_tie_local_del',
          name: 'Bolo Fit',
          kcalPer100g: 200,
          updatedAt: t2,
          deletedAt: t2,
        ),
        // Exact timestamp tie where remote is tombstoned -> tombstone must win
        makeCustomFood(
          id: 'cf_tie_remote_del',
          name: 'Granola Caseira',
          kcalPer100g: 420,
          updatedAt: t2,
        ),
      ];

      final staleRemote = [
        makeCustomFood(
          id: 'cf_deleted_local',
          name: 'Pão de Queijo',
          kcalPer100g: 310,
          updatedAt: t1,
        ),
        makeCustomFood(
          id: 'cf_tie_local_del',
          name: 'Bolo Fit',
          kcalPer100g: 200,
          updatedAt: t2,
        ),
        makeCustomFood(
          id: 'cf_tie_remote_del',
          name: 'Granola Caseira',
          kcalPer100g: 420,
          updatedAt: t2,
          deletedAt: t2,
        ),
      ];

      final res = GitHubSyncService.mergeCustomFoods(local, staleRemote);
      final byId = {for (final f in res.merged) f.id: f};

      expect(byId['cf_deleted_local']!.isDeleted, isTrue);
      expect(byId['cf_tie_local_del']!.isDeleted, isTrue);
      expect(byId['cf_tie_remote_del']!.isDeleted, isTrue);
      expect(res.remoteNeedsUpdate, isTrue);
      expect(
        res.toUpdateLocally.map((f) => f.id).toSet(),
        {'cf_tie_remote_del'},
      );
    });

    test(
      'SQLite edit + softDelete tombstone survives stale remote snapshot, 409/422 conflict re-merge, and UTF-8 Base64 accents',
      () async {
        final appDb = AppDatabase(
          overrideDbPath: inMemoryDatabasePath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);

        final foodRepo = FoodRepositoryImpl(appDb);
        final logRepo = MealLogRepositoryImpl(appDb);
        final savedMealRepo = SavedMealRepositoryImpl(appDb);
        final settingsRepo = SettingsRepositoryImpl(appDb);

        // Configure repo settings
        final t0 = DateTime.utc(2026, 12, 28, 9, 0);
        await settingsRepo.saveSettings(
          UserSettings.defaults().copyWith(
            githubOwner: 'vini051',
            githubRepo: 'nutricut-data',
            githubBranch: 'main',
            updatedAt: t0,
          ),
        );

        // 1. Create custom food in SQLite
        final created = makeCustomFood(
          id: 'custom_pao_queijo',
          name: 'Pão de Queijo Artesanal',
          kcalPer100g: 300,
          updatedAt: t0,
        );
        await foodRepo.saveFood(created);

        // 2. Edit custom food (same ID, updated macros & name with accents)
        final tEdit = DateTime.utc(2026, 12, 28, 10, 0);
        await foodRepo.saveFood(
          created.copyWith(
            name: 'Pão de Queijo Mineiro',
            kcalPer100g: 325,
            updatedAt: tEdit,
          ),
        );
        final edited = await foodRepo.findById('custom_pao_queijo');
        expect(edited?.name, 'Pão de Queijo Mineiro');
        expect(edited?.kcalPer100g, 325);

        // 3. Soft-delete custom food -> generates tombstone & marks custom_foods.json dirty
        await foodRepo.softDeleteFood('custom_pao_queijo');
        expect(await foodRepo.getCustomFoods(includeDeleted: false), isEmpty);
        final withTombstones = await foodRepo.getCustomFoods(includeDeleted: true);
        expect(withTombstones.length, 1);
        expect(withTombstones.single.isDeleted, isTrue);
        expect(withTombstones.single.deletedAt, isNotNull);
        expect(
          await appDb.getDirtyPaths(),
          contains(AppConstants.githubCustomFoodsPath),
        );

        // 4. Simulate remote GitHub state:
        //    - Initially holds stale non-deleted "Pão de Queijo Artesanal" (sha_v1)
        //    - First PUT to custom_foods.json returns 409 Conflict because another device
        //      pushed "Açúcar Mascavo Orgânico" (sha_v2)!
        //    - Second PUT returns 422 SHA mismatch (sha_v3) adding "Maçã Caramelizada"!
        //    - Third PUT succeeds with 200!
        var customFoodsSha = 'sha_v1';
        var customFoodsPutAttempts = 0;
        Map<String, dynamic> remoteCustomFoodsPayload = {
          'schema_version': 1,
          'updated_at': t0.toIso8601String(),
          'custom_foods': [
            created.toSyncJson(), // stale alive version!
          ],
          'saved_meals': <dynamic>[],
        };
        Map<String, dynamic>? finalPushedCustomFoodsJson;

        String encodeGithubBase64(Map<String, dynamic> jsonMap) =>
            base64Encode(utf8.encode(jsonEncode(jsonMap)));

        final mockGithub = MockClient((request) async {
          final path = request.url.path;

          if (path.endsWith('/contents/data/settings.json')) {
            if (request.method == 'GET') {
              return http.Response(
                jsonEncode({
                  'sha': 'sha_settings_1',
                  'content': encodeGithubBase64(
                    UserSettings.defaults().copyWith(updatedAt: t0).toSyncJson(),
                  ),
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({'content': {'sha': 'sha_settings_2'}}),
              200,
            );
          }

          if (path.endsWith('/contents/data/custom_foods.json')) {
            if (request.method == 'GET') {
              return http.Response(
                jsonEncode({
                  'sha': customFoodsSha,
                  'content': encodeGithubBase64(remoteCustomFoodsPayload),
                }),
                200,
              );
            }
            if (request.method == 'PUT') {
              customFoodsPutAttempts++;
              final reqBody = jsonDecode(request.body) as Map<String, dynamic>;
              if (customFoodsPutAttempts == 1) {
                // Concurrent remote write #1 -> 409 Conflict
                customFoodsSha = 'sha_v2';
                remoteCustomFoodsPayload = {
                  'schema_version': 1,
                  'updated_at': DateTime.utc(2026, 12, 28, 12, 0).toIso8601String(),
                  'custom_foods': [
                    created.toSyncJson(),
                    makeCustomFood(
                      id: 'remote_acucar',
                      name: 'Açúcar Mascavo Orgânico',
                      kcalPer100g: 376,
                      updatedAt: DateTime.utc(2026, 12, 28, 12, 0),
                    ).toSyncJson(),
                  ],
                  'saved_meals': <dynamic>[],
                };
                return http.Response('{"message":"sha does not match"}', 409);
              }
              if (customFoodsPutAttempts == 2) {
                // Concurrent remote write #2 -> 422 Unprocessable SHA mismatch
                customFoodsSha = 'sha_v3';
                remoteCustomFoodsPayload = {
                  'schema_version': 1,
                  'updated_at': DateTime.utc(2026, 12, 28, 12, 5).toIso8601String(),
                  'custom_foods': [
                    created.toSyncJson(),
                    makeCustomFood(
                      id: 'remote_acucar',
                      name: 'Açúcar Mascavo Orgânico',
                      kcalPer100g: 376,
                      updatedAt: DateTime.utc(2026, 12, 28, 12, 0),
                    ).toSyncJson(),
                    makeCustomFood(
                      id: 'remote_maca',
                      name: 'Maçã Assada com Canela',
                      kcalPer100g: 75,
                      updatedAt: DateTime.utc(2026, 12, 28, 12, 5),
                    ).toSyncJson(),
                  ],
                  'saved_meals': <dynamic>[],
                };
                return http.Response(
                  '{"message":"Invalid request. sha was supplied and does not match"}',
                  422,
                );
              }

              // Attempt 3 succeeds: decode UTF-8 Base64 body sent by app!
              expect(reqBody['sha'], 'sha_v3');
              final decodedBytes = base64Decode(reqBody['content'] as String);
              final decodedStr = utf8.decode(decodedBytes);
              finalPushedCustomFoodsJson =
                  jsonDecode(decodedStr) as Map<String, dynamic>;
              customFoodsSha = 'sha_v4';
              remoteCustomFoodsPayload = finalPushedCustomFoodsJson!;
              return http.Response(
                jsonEncode({'content': {'sha': customFoodsSha}}),
                200,
              );
            }
          }

          // Monthly logs slice -> 404 (none remotely)
          if (path.contains('/contents/logs/')) {
            if (request.method == 'GET') {
              return http.Response('{"message":"Not Found"}', 404);
            }
            return http.Response(
              jsonEncode({'content': {'sha': 'sha_log_1'}}),
              200,
            );
          }

          return http.Response('{"message":"Not Found"}', 404);
        });

        final syncService = GitHubSyncService(
          appDb: appDb,
          secureStorage: _SyncTestSecureStorage(),
          mealLogRepo: logRepo,
          foodRepo: foodRepo,
          savedMealRepo: savedMealRepo,
          settingsRepo: settingsRepo,
          client: mockGithub,
        );

        await syncService.syncAll();

        // Verify 409 + 422 re-merge retried cleanly and succeeded on attempt 3
        expect(customFoodsPutAttempts, 3);
        expect(finalPushedCustomFoodsJson, isNotNull);

        final pushedFoods = (finalPushedCustomFoodsJson!['custom_foods'] as List)
            .cast<Map<String, dynamic>>()
            .map(FoodItem.fromSyncJson)
            .toList();
        final byId = {for (final f in pushedFoods) f.id: f};

        // 1. Deleted item stayed tombstoned (NEVER resurrected by stale remote!)
        expect(byId['custom_pao_queijo']?.isDeleted, isTrue);
        expect(byId['custom_pao_queijo']?.name, 'Pão de Queijo Mineiro');

        // 2. Concurrent remote items preserved with exact Portuguese UTF-8 accents!
        expect(byId['remote_acucar']?.name, 'Açúcar Mascavo Orgânico');
        expect(byId['remote_maca']?.name, 'Maçã Assada com Canela');

        // 3. Local SQLite reflects the re-merged state accurately
        final activeLocal = await foodRepo.getCustomFoods(includeDeleted: false);
        expect(
          activeLocal.map((f) => f.id).toSet(),
          {'remote_acucar', 'remote_maca'},
        );
      },
    );
  });
}
