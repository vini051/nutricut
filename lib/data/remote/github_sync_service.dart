import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';
import 'package:nutricut/domain/repositories/saved_meal_repository.dart';

class _RemoteFileResult {
  final String sha;
  final Map<String, dynamic> json;
  const _RemoteFileResult({required this.sha, required this.json});
}

class SyncReport {
  final int pulledFiles;
  final int pushedFiles;
  final int mergedRecords;
  final String summary;

  const SyncReport({
    this.pulledFiles = 0,
    this.pushedFiles = 0,
    this.mergedRecords = 0,
    required this.summary,
  });
}

/// Decentralized Obsidian-style GitHub REST API v3 sync service.
///
/// Partitioned structure in the user's private repository:
/// - `logs/YYYY-MM.json` (monthly log slice, keeps payload < 50 KB)
/// - `data/custom_foods.json` (custom foods & saved favorite meals)
/// - `data/settings.json` (daily calorie & macro goals — NEVER credentials)
///
/// Uses SHA comparison + UUID v4 / `updated_at` Last-Write-Wins merge with
/// minimal soft-delete tombstones (`id` + `deleted_at`), 30-day TTL garbage
/// collection, `synced_at` tracking, and automatic HTTP 409/422 conflict retry.
class GitHubSyncService {
  static const Duration tombstoneTtl = Duration(days: 30);

  final AppDatabase _appDb;
  final SecureStorageService _secureStorage;
  final MealLogRepository _mealLogRepo;
  final FoodRepository _foodRepo;
  final SavedMealRepository _savedMealRepo;
  final SettingsRepositoryImpl _settingsRepo;
  final http.Client _client;
  final DateTime Function() _clock;

  GitHubSyncService({
    required this._appDb,
    required this._secureStorage,
    required this._mealLogRepo,
    required this._foodRepo,
    required this._savedMealRepo,
    required this._settingsRepo,
    http.Client? client,
    DateTime Function()? clock,
  })  : _client = client ?? http.Client(),
        _clock = clock ?? (() => DateTime.now().toUtc());

  DateTime _nowUtc() => _clock().toUtc();

  Future<bool> isConfigured() async {
    final settings = await _settingsRepo.loadSettings();
    final pat = await _secureStorage.getGithubPat();
    return settings.hasGithubRepoConfigured && pat != null && pat.isNotEmpty;
  }

  Future<bool> hasNetworkConnectivity() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      // Desktop / test fallback: let HTTP layer decide
      return true;
    }
  }

  /// Validates repository access, initializes `/logs` and `/data` structure if
  /// missing on GitHub, and runs a full bidirectional sync.
  Future<SyncReport> testAndSyncNow({
    String? ownerOverride,
    String? repoOverride,
    String? branchOverride,
    String? patOverride,
  }) async {
    final settings = await _settingsRepo.loadSettings();
    final owner = (ownerOverride ?? settings.githubOwner).trim();
    final repo = (repoOverride ?? settings.githubRepo).trim();
    final branch = (branchOverride ?? settings.githubBranch).trim().isEmpty
        ? AppConstants.defaultGithubBranch
        : (branchOverride ?? settings.githubBranch).trim();
    final pat = (patOverride != null && patOverride.trim().isNotEmpty)
        ? patOverride.trim()
        : await _secureStorage.getGithubPat();

    if (owner.isEmpty || repo.isEmpty || pat == null || pat.isEmpty) {
      throw const AppException(
        'Configuração do GitHub incompleta.',
        details: 'Informe Usuário/Owner, Repositório e Personal Access Token (PAT).',
        type: AppErrorType.githubAuth,
      );
    }

    // 1. Validate PAT & Repository access
    final repoUri = Uri.parse('${AppConstants.githubApiBaseUrl}/repos/$owner/$repo');
    final repoResp = await _send(() => _client.get(repoUri, headers: _headers(pat)));
    if (repoResp.statusCode == 401 || repoResp.statusCode == 403) {
      throw const AppException(
        'Token GitHub (PAT) inválido ou sem permissão Contents (Read/Write).',
        type: AppErrorType.githubAuth,
      );
    }
    if (repoResp.statusCode == 404) {
      throw AppException(
        'Repositório "$owner/$repo" não encontrado.',
        details: 'Verifique se o nome está correto e se o PAT tem acesso a repositórios privados.',
        type: AppErrorType.notFound,
      );
    }
    if (repoResp.statusCode < 200 || repoResp.statusCode >= 300) {
      throw AppException(
        'Erro ao validar repositório GitHub (HTTP ${repoResp.statusCode}).',
        type: AppErrorType.network,
      );
    }

    // 2. Run full bidirectional sync (auto-creating missing /logs and /data files)
    return syncAll(
      ownerOverride: owner,
      repoOverride: repo,
      branchOverride: branch,
      patOverride: pat,
      createMissingFiles: true,
    );
  }

  /// Synchronizes current month, any dirty queued partitions, custom foods/saved
  /// meals, and settings.
  Future<SyncReport> syncAll({
    String? ownerOverride,
    String? repoOverride,
    String? branchOverride,
    String? patOverride,
    String? activeYearMonth,
    bool createMissingFiles = false,
  }) async {
    final settings = await _settingsRepo.loadSettings();
    final owner = (ownerOverride ?? settings.githubOwner).trim();
    final repo = (repoOverride ?? settings.githubRepo).trim();
    final branch = (branchOverride ?? settings.githubBranch).trim().isEmpty
        ? AppConstants.defaultGithubBranch
        : (branchOverride ?? settings.githubBranch).trim();
    final pat = (patOverride != null && patOverride.trim().isNotEmpty)
        ? patOverride.trim()
        : await _secureStorage.getGithubPat();

    if (owner.isEmpty || repo.isEmpty || pat == null || pat.isEmpty) {
      throw const AppException(
        'Sincronização GitHub não configurada.',
        type: AppErrorType.githubAuth,
      );
    }

    final dirtyPaths = (await _appDb.getDirtyPaths()).toSet();
    final monthsToSync = <String>{
      activeYearMonth ?? AppDateUtils.toYearMonth(_nowUtc().toLocal()),
    };

    for (final path in dirtyPaths) {
      if (path.startsWith('logs/') && path.endsWith('.json')) {
        monthsToSync.add(path.substring(5, path.length - 5));
      }
    }

    var pulled = 0;
    var pushed = 0;
    var merged = 0;

    // 1. Sync /data/settings.json
    final settingsRes = await _syncSettingsFile(
      owner: owner,
      repo: repo,
      branch: branch,
      pat: pat,
      isDirty: dirtyPaths.contains(AppConstants.githubSettingsPath),
      createIfMissing: createMissingFiles,
    );
    pulled += settingsRes.pulledFiles;
    pushed += settingsRes.pushedFiles;
    merged += settingsRes.mergedRecords;

    // 2. Sync /data/custom_foods.json (custom foods + saved meals)
    final foodsRes = await _syncCustomFoodsFile(
      owner: owner,
      repo: repo,
      branch: branch,
      pat: pat,
      isDirty: dirtyPaths.contains(AppConstants.githubCustomFoodsPath),
      createIfMissing: createMissingFiles,
    );
    pulled += foodsRes.pulledFiles;
    pushed += foodsRes.pushedFiles;
    merged += foodsRes.mergedRecords;

    // 3. Sync /logs/YYYY-MM.json for active month & dirty months
    for (final ym in monthsToSync) {
      final path = AppConstants.githubMonthlyLogPath(ym);
      final logRes = await _syncMonthlyLogFile(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        yearMonth: ym,
        isDirty: dirtyPaths.contains(path),
        createIfMissing: createMissingFiles,
      );
      pulled += logRes.pulledFiles;
      pushed += logRes.pushedFiles;
      merged += logRes.mergedRecords;
    }

    return SyncReport(
      pulledFiles: pulled,
      pushedFiles: pushed,
      mergedRecords: merged,
      summary:
          'Sincronizado ($pulled baixados, $pushed enviados, $merged itens mesclados).',
    );
  }

  /// Fast background push for dirty queued partitions after a local write.
  Future<SyncReport> pushDirtyOnly() async {
    final dirtyPaths = await _appDb.getDirtyPaths();
    if (dirtyPaths.isEmpty) {
      return const SyncReport(summary: 'Tudo atualizado.');
    }
    return syncAll(createMissingFiles: true);
  }

  Future<SyncReport> _syncSettingsFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required bool isDirty,
    required bool createIfMissing,
  }) async {
    const path = AppConstants.githubSettingsPath;
    final storedSha = await _appDb.getStoredSha(path);
    final remote = await _getRemoteFile(
      owner: owner,
      repo: repo,
      branch: branch,
      pat: pat,
      path: path,
    );

    var local = await _settingsRepo.loadSettings();
    var pulled = 0;
    var pushed = 0;

    if (remote != null && remote.sha != storedSha) {
      final merged = local.mergeFromSyncJson(remote.json);
      if (merged.updatedAt != local.updatedAt) {
        await _settingsRepo.saveFromSync(merged);
        local = merged;
        pulled = 1;
      }
    }

    final needsPush =
        isDirty ||
        (remote == null && createIfMissing) ||
        (remote != null &&
            local.updatedAt.isAfter(
              DateTime.tryParse((remote.json['updated_at'] as String?) ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            ));

    if (needsPush) {
      final newSha = await _putWithConflictRetry(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        path: path,
        initialSha: remote?.sha,
        commitMessage: 'nutricut: sync settings',
        buildPayload: (freshRemote) async {
          var latestSettings = local;
          if (freshRemote != null) {
            final remerged = local.mergeFromSyncJson(freshRemote.json);
            if (remerged.updatedAt != local.updatedAt) {
              await _settingsRepo.saveFromSync(remerged);
              latestSettings = remerged;
              pulled = 1;
            }
          }
          return latestSettings.toSyncJson();
        },
      );
      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: newSha,
        dirty: false,
      );
      pushed = 1;
    } else if (remote != null) {
      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: remote.sha,
        dirty: false,
      );
    }

    return SyncReport(
      pulledFiles: pulled,
      pushedFiles: pushed,
      mergedRecords: pulled,
      summary: 'settings',
    );
  }

  /// Parses `data/custom_foods.json` custom foods with full backward
  /// compatibility: supports both v2 (`custom_foods` active-only + minimal
  /// `tombstones`) and legacy v1 (soft-deleted full objects inside `custom_foods`).
  static ({List<FoodItem> items, bool hadLegacyDeleted}) parseRemoteCustomFoods(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final byId = <String, FoodItem>{};
    var hadLegacyDeleted = false;

    final rawFoods = (json['custom_foods'] as List<dynamic>? ?? []);
    for (final raw in rawFoods) {
      if (raw is! Map<String, dynamic>) continue;
      final item = FoodItem.fromSyncJson(raw, syncedAt: syncedAt);
      if (item.isDeleted) hadLegacyDeleted = true;
      byId[item.id] = item;
    }

    final rawTombstones = <dynamic>[
      ...(json['tombstones'] as List<dynamic>? ?? const []),
      ...(json['custom_food_tombstones'] as List<dynamic>? ?? const []),
    ];
    for (final raw in rawTombstones) {
      if (raw is! Map<String, dynamic>) continue;
      final rawId = (raw['id'] as String?)?.trim() ?? '';
      if (rawId.isEmpty) continue;
      final tomb = FoodItem.fromMinimalTombstoneJson(raw, syncedAt: syncedAt);
      final existing = byId[tomb.id];
      if (existing == null || !tomb.updatedAt.isBefore(existing.updatedAt)) {
        byId[tomb.id] = tomb;
      }
    }

    return (items: byId.values.toList(), hadLegacyDeleted: hadLegacyDeleted);
  }

  /// Parses `saved_meals` with full backward compatibility: supports both v2
  /// (`saved_meals` active-only + minimal `saved_meal_tombstones`) and legacy v1.
  static ({List<SavedMeal> items, bool hadLegacyDeleted}) parseRemoteSavedMeals(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final byId = <String, SavedMeal>{};
    var hadLegacyDeleted = false;

    final rawMeals = (json['saved_meals'] as List<dynamic>? ?? []);
    for (final raw in rawMeals) {
      if (raw is! Map<String, dynamic>) continue;
      final meal = SavedMeal.fromSyncJson(raw, syncedAt: syncedAt);
      if (meal.isDeleted) hadLegacyDeleted = true;
      byId[meal.id] = meal;
    }

    final rawTombstones =
        (json['saved_meal_tombstones'] as List<dynamic>? ?? const []);
    for (final raw in rawTombstones) {
      if (raw is! Map<String, dynamic>) continue;
      final rawId = (raw['id'] as String?)?.trim() ?? '';
      if (rawId.isEmpty) continue;
      final tomb = SavedMeal.fromMinimalTombstoneJson(raw, syncedAt: syncedAt);
      final existing = byId[tomb.id];
      if (existing == null || !tomb.updatedAt.isBefore(existing.updatedAt)) {
        byId[tomb.id] = tomb;
      }
    }

    return (items: byId.values.toList(), hadLegacyDeleted: hadLegacyDeleted);
  }

  /// Parses `logs/YYYY-MM.json` with full backward compatibility: supports both
  /// v2 (`entries` active-only + minimal `tombstones`) and legacy v1.
  static ({List<MealLogEntry> items, bool hadLegacyDeleted})
      parseRemoteLogEntries(
    Map<String, dynamic> json, {
    required String yearMonth,
    DateTime? syncedAt,
  }) {
    final byId = <String, MealLogEntry>{};
    var hadLegacyDeleted = false;

    final rawEntries = (json['entries'] as List<dynamic>? ?? []);
    for (final raw in rawEntries) {
      if (raw is! Map<String, dynamic>) continue;
      final entry = MealLogEntry.fromSyncJson(raw, syncedAt: syncedAt);
      if (entry.isDeleted) hadLegacyDeleted = true;
      byId[entry.id] = entry;
    }

    final rawTombstones = (json['tombstones'] as List<dynamic>? ?? const []);
    for (final raw in rawTombstones) {
      if (raw is! Map<String, dynamic>) continue;
      final rawId = (raw['id'] as String?)?.trim() ?? '';
      if (rawId.isEmpty) continue;
      final tomb = MealLogEntry.fromMinimalTombstoneJson(
        raw,
        yearMonth: yearMonth,
        syncedAt: syncedAt,
      );
      final existing = byId[tomb.id];
      if (existing == null || !tomb.updatedAt.isBefore(existing.updatedAt)) {
        byId[tomb.id] = tomb;
      }
    }

    return (items: byId.values.toList(), hadLegacyDeleted: hadLegacyDeleted);
  }

  /// Partitions merged records into active items, retained minimal tombstones,
  /// and expired tombstones eligible for 30-day TTL garbage collection (only
  /// when `nowUtc.difference(deletedAt) > ttl` AND `id` is not active locally
  /// or remotely).
  static CompactedSyncPartition<T> compactPartition<T>({
    required List<T> merged,
    required List<T> local,
    required List<T> remote,
    required String Function(T) idOf,
    required DateTime? Function(T) deletedAtOf,
    required DateTime nowUtc,
    Duration ttl = tombstoneTtl,
  }) {
    final activeLocalIds = <String>{
      for (final item in local)
        if (deletedAtOf(item) == null) idOf(item),
    };
    final activeRemoteIds = <String>{
      for (final item in remote)
        if (deletedAtOf(item) == null) idOf(item),
    };
    final remoteIds = <String>{for (final item in remote) idOf(item)};

    final active = <T>[];
    final retainedTombstones = <T>[];
    final expiredTombstoneIds = <String>[];
    var remoteHadExpired = false;

    for (final item in merged) {
      final deletedAt = deletedAtOf(item);
      if (deletedAt == null) {
        active.add(item);
        continue;
      }
      final id = idOf(item);
      final isExpired = nowUtc.difference(deletedAt.toUtc()) > ttl;
      final isActiveAnywhere =
          activeLocalIds.contains(id) || activeRemoteIds.contains(id);

      if (isExpired && !isActiveAnywhere) {
        expiredTombstoneIds.add(id);
        if (remoteIds.contains(id)) {
          remoteHadExpired = true;
        }
      } else {
        retainedTombstones.add(item);
      }
    }

    return CompactedSyncPartition<T>(
      active: active,
      retainedTombstones: retainedTombstones,
      expiredTombstoneIds: expiredTombstoneIds,
      remoteHadExpiredTombstones: remoteHadExpired,
    );
  }

  Future<SyncReport> _syncCustomFoodsFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required bool isDirty,
    required bool createIfMissing,
  }) async {
    const path = AppConstants.githubCustomFoodsPath;
    final nowUtc = _nowUtc();
    final storedSha = await _appDb.getStoredSha(path);
    final remote = await _getRemoteFile(
      owner: owner,
      repo: repo,
      branch: branch,
      pat: pat,
      path: path,
    );

    final localFoods = await _foodRepo.getCustomFoods(includeDeleted: true);
    final localSavedMeals = await _savedMealRepo.getSavedMeals(
      includeDeleted: true,
    );

    final hasExpiredLocal = localFoods.any(
          (f) => f.isDeleted && nowUtc.difference(f.deletedAt!.toUtc()) > tombstoneTtl,
        ) ||
        localSavedMeals.any(
          (m) => m.isDeleted && nowUtc.difference(m.deletedAt!.toUtc()) > tombstoneTtl,
        );

    var mergedFoods = localFoods;
    var mergedMeals = localSavedMeals;
    var remoteFoods = const <FoodItem>[];
    var remoteMeals = const <SavedMeal>[];
    var pulled = 0;
    var mergedCount = 0;
    var remoteDiffersAfterMerge = false;
    var hadLegacyRemoteFormat = false;

    if (remote != null &&
        (remote.sha != storedSha || isDirty || hasExpiredLocal)) {
      final parsedFoods = parseRemoteCustomFoods(remote.json, syncedAt: nowUtc);
      final parsedMeals = parseRemoteSavedMeals(remote.json, syncedAt: nowUtc);
      remoteFoods = parsedFoods.items;
      remoteMeals = parsedMeals.items;
      hadLegacyRemoteFormat =
          parsedFoods.hadLegacyDeleted || parsedMeals.hadLegacyDeleted;

      final foodMerge = mergeCustomFoods(localFoods, remoteFoods);
      final mealMerge = mergeSavedMeals(localSavedMeals, remoteMeals);

      mergedFoods = foodMerge.merged;
      mergedMeals = mealMerge.merged;

      final preCompactFoods = compactPartition<FoodItem>(
        merged: mergedFoods,
        local: localFoods,
        remote: remoteFoods,
        idOf: (f) => f.id,
        deletedAtOf: (f) => f.deletedAt,
        nowUtc: nowUtc,
      );
      final preCompactMeals = compactPartition<SavedMeal>(
        merged: mergedMeals,
        local: localSavedMeals,
        remote: remoteMeals,
        idOf: (m) => m.id,
        deletedAtOf: (m) => m.deletedAt,
        nowUtc: nowUtc,
      );

      final expiredFoodSet = preCompactFoods.expiredTombstoneIds.toSet();
      final expiredMealSet = preCompactMeals.expiredTombstoneIds.toSet();

      final foodsToUpsert = foodMerge.toUpdateLocally
          .where((f) => !expiredFoodSet.contains(f.id))
          .toList();
      final mealsToUpsert = mealMerge.toUpdateLocally
          .where((m) => !expiredMealSet.contains(m.id))
          .toList();

      if (foodsToUpsert.isNotEmpty) {
        await _foodRepo.upsertMany(foodsToUpsert);
        mergedCount += foodsToUpsert.length;
      }
      if (mealsToUpsert.isNotEmpty) {
        await _savedMealRepo.upsertManyFromSync(mealsToUpsert);
        mergedCount += mealsToUpsert.length;
      }
      if (mergedCount > 0) pulled = 1;
      remoteDiffersAfterMerge =
          foodMerge.remoteNeedsUpdate ||
          mealMerge.remoteNeedsUpdate ||
          preCompactFoods.remoteHadExpiredTombstones ||
          preCompactMeals.remoteHadExpiredTombstones ||
          hadLegacyRemoteFormat;
    }

    var compactedFoods = compactPartition<FoodItem>(
      merged: mergedFoods,
      local: localFoods,
      remote: remoteFoods,
      idOf: (f) => f.id,
      deletedAtOf: (f) => f.deletedAt,
      nowUtc: nowUtc,
    );
    var compactedMeals = compactPartition<SavedMeal>(
      merged: mergedMeals,
      local: localSavedMeals,
      remote: remoteMeals,
      idOf: (m) => m.id,
      deletedAtOf: (m) => m.deletedAt,
      nowUtc: nowUtc,
    );

    final needsPush =
        isDirty ||
        remoteDiffersAfterMerge ||
        (remote == null &&
            (createIfMissing ||
                compactedFoods.retainedAll.isNotEmpty ||
                compactedMeals.retainedAll.isNotEmpty));

    var pushed = 0;
    if (needsPush) {
      var pushedFoodIds = compactedFoods.retainedAll.map((f) => f.id).toList();
      var pushedMealIds = compactedMeals.retainedAll.map((m) => m.id).toList();
      var expiredFoodIds = List<String>.from(compactedFoods.expiredTombstoneIds);
      var expiredMealIds = List<String>.from(compactedMeals.expiredTombstoneIds);

      final newSha = await _putWithConflictRetry(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        path: path,
        initialSha: remote?.sha,
        commitMessage: 'nutricut: sync custom foods & favorite meals',
        buildPayload: (freshRemote) async {
          var latestFoodsCompacted = compactedFoods;
          var latestMealsCompacted = compactedMeals;
          final payloadNowUtc = _nowUtc();

          if (freshRemote != null) {
            final parsedFreshFoods = parseRemoteCustomFoods(
              freshRemote.json,
              syncedAt: payloadNowUtc,
            );
            final parsedFreshMeals = parseRemoteSavedMeals(
              freshRemote.json,
              syncedAt: payloadNowUtc,
            );

            final remergedFoods = mergeCustomFoods(
              mergedFoods,
              parsedFreshFoods.items,
            );
            final remergedMeals = mergeSavedMeals(
              mergedMeals,
              parsedFreshMeals.items,
            );

            latestFoodsCompacted = compactPartition<FoodItem>(
              merged: remergedFoods.merged,
              local: mergedFoods,
              remote: parsedFreshFoods.items,
              idOf: (f) => f.id,
              deletedAtOf: (f) => f.deletedAt,
              nowUtc: payloadNowUtc,
            );
            latestMealsCompacted = compactPartition<SavedMeal>(
              merged: remergedMeals.merged,
              local: mergedMeals,
              remote: parsedFreshMeals.items,
              idOf: (m) => m.id,
              deletedAtOf: (m) => m.deletedAt,
              nowUtc: payloadNowUtc,
            );

            final expFoodSet = latestFoodsCompacted.expiredTombstoneIds.toSet();
            final expMealSet = latestMealsCompacted.expiredTombstoneIds.toSet();

            final freshFoodsToUpsert = remergedFoods.toUpdateLocally
                .where((f) => !expFoodSet.contains(f.id))
                .toList();
            final freshMealsToUpsert = remergedMeals.toUpdateLocally
                .where((m) => !expMealSet.contains(m.id))
                .toList();

            if (freshFoodsToUpsert.isNotEmpty) {
              await _foodRepo.upsertMany(freshFoodsToUpsert);
              mergedCount += freshFoodsToUpsert.length;
              pulled = 1;
            }
            if (freshMealsToUpsert.isNotEmpty) {
              await _savedMealRepo.upsertManyFromSync(freshMealsToUpsert);
              mergedCount += freshMealsToUpsert.length;
              pulled = 1;
            }
          }

          pushedFoodIds =
              latestFoodsCompacted.retainedAll.map((f) => f.id).toList();
          pushedMealIds =
              latestMealsCompacted.retainedAll.map((m) => m.id).toList();
          expiredFoodIds =
              List<String>.from(latestFoodsCompacted.expiredTombstoneIds);
          expiredMealIds =
              List<String>.from(latestMealsCompacted.expiredTombstoneIds);

          return {
            'schema_version': 2,
            'updated_at': payloadNowUtc.toIso8601String(),
            'custom_foods': latestFoodsCompacted.active
                .map((f) => f.toSyncJson())
                .toList(),
            'tombstones': latestFoodsCompacted.retainedTombstones
                .map((f) => f.toMinimalTombstoneJson())
                .toList(),
            'saved_meals': latestMealsCompacted.active
                .map((m) => m.toSyncJson())
                .toList(),
            'saved_meal_tombstones': latestMealsCompacted.retainedTombstones
                .map((m) => m.toMinimalTombstoneJson())
                .toList(),
          };
        },
      );

      // Push confirmed: stamp `synced_at` on pushed records and physically
      // garbage-collect expired tombstones from local SQLite.
      final pushSyncedAt = _nowUtc();
      await _foodRepo.markSynced(pushedFoodIds, pushSyncedAt);
      await _foodRepo.hardDeleteByIds(expiredFoodIds);
      await _savedMealRepo.markSynced(pushedMealIds, pushSyncedAt);
      await _savedMealRepo.hardDeleteByIds(expiredMealIds);

      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: newSha,
        dirty: false,
      );
      pushed = 1;
    } else if (remote != null) {
      // Remote is already up-to-date and does not contain expired tombstones:
      // safely clean up any expired local tombstones.
      if (compactedFoods.expiredTombstoneIds.isNotEmpty) {
        await _foodRepo.hardDeleteByIds(compactedFoods.expiredTombstoneIds);
      }
      if (compactedMeals.expiredTombstoneIds.isNotEmpty) {
        await _savedMealRepo.hardDeleteByIds(compactedMeals.expiredTombstoneIds);
      }
      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: remote.sha,
        dirty: false,
      );
    }

    return SyncReport(
      pulledFiles: pulled,
      pushedFiles: pushed,
      mergedRecords: mergedCount,
      summary: 'custom_foods',
    );
  }

  Future<SyncReport> _syncMonthlyLogFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required String yearMonth,
    required bool isDirty,
    required bool createIfMissing,
  }) async {
    final path = AppConstants.githubMonthlyLogPath(yearMonth);
    final nowUtc = _nowUtc();
    final storedSha = await _appDb.getStoredSha(path);
    final remote = await _getRemoteFile(
      owner: owner,
      repo: repo,
      branch: branch,
      pat: pat,
      path: path,
    );

    final localLogs = await _mealLogRepo.getLogsForMonth(
      yearMonth,
      includeDeleted: true,
    );
    final hasExpiredLocal = localLogs.any(
      (e) => e.isDeleted && nowUtc.difference(e.deletedAt!.toUtc()) > tombstoneTtl,
    );

    var mergedLogs = localLogs;
    var remoteEntries = const <MealLogEntry>[];
    var pulled = 0;
    var mergedCount = 0;
    var remoteNeedsUpdate = false;
    var hadLegacyRemoteFormat = false;

    if (remote != null &&
        (remote.sha != storedSha || isDirty || hasExpiredLocal)) {
      final parsedRemote = parseRemoteLogEntries(
        remote.json,
        yearMonth: yearMonth,
        syncedAt: nowUtc,
      );
      remoteEntries = parsedRemote.items;
      hadLegacyRemoteFormat = parsedRemote.hadLegacyDeleted;

      final merge = mergeLogs(localLogs, remoteEntries);
      mergedLogs = merge.merged;

      final preCompact = compactPartition<MealLogEntry>(
        merged: mergedLogs,
        local: localLogs,
        remote: remoteEntries,
        idOf: (e) => e.id,
        deletedAtOf: (e) => e.deletedAt,
        nowUtc: nowUtc,
      );
      final expiredSet = preCompact.expiredTombstoneIds.toSet();
      final logsToUpsert = merge.toUpdateLocally
          .where((e) => !expiredSet.contains(e.id))
          .toList();

      if (logsToUpsert.isNotEmpty) {
        await _mealLogRepo.upsertManyFromSync(logsToUpsert);
        mergedCount = logsToUpsert.length;
        pulled = 1;
      }
      remoteNeedsUpdate =
          merge.remoteNeedsUpdate ||
          preCompact.remoteHadExpiredTombstones ||
          hadLegacyRemoteFormat;
    }

    final compactedLogs = compactPartition<MealLogEntry>(
      merged: mergedLogs,
      local: localLogs,
      remote: remoteEntries,
      idOf: (e) => e.id,
      deletedAtOf: (e) => e.deletedAt,
      nowUtc: nowUtc,
    );

    final needsPush =
        isDirty ||
        remoteNeedsUpdate ||
        (remote == null &&
            (createIfMissing || compactedLogs.retainedAll.isNotEmpty));

    var pushed = 0;
    if (needsPush) {
      var pushedLogIds = compactedLogs.retainedAll.map((e) => e.id).toList();
      var expiredLogIds = List<String>.from(compactedLogs.expiredTombstoneIds);

      final newSha = await _putWithConflictRetry(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        path: path,
        initialSha: remote?.sha,
        commitMessage: 'nutricut: sync logs/$yearMonth',
        buildPayload: (freshRemote) async {
          var latestCompacted = compactedLogs;
          final payloadNowUtc = _nowUtc();

          if (freshRemote != null) {
            final parsedFresh = parseRemoteLogEntries(
              freshRemote.json,
              yearMonth: yearMonth,
              syncedAt: payloadNowUtc,
            );
            final remerged = mergeLogs(mergedLogs, parsedFresh.items);
            latestCompacted = compactPartition<MealLogEntry>(
              merged: remerged.merged,
              local: mergedLogs,
              remote: parsedFresh.items,
              idOf: (e) => e.id,
              deletedAtOf: (e) => e.deletedAt,
              nowUtc: payloadNowUtc,
            );
            final expSet = latestCompacted.expiredTombstoneIds.toSet();
            final freshToUpsert = remerged.toUpdateLocally
                .where((e) => !expSet.contains(e.id))
                .toList();
            if (freshToUpsert.isNotEmpty) {
              await _mealLogRepo.upsertManyFromSync(freshToUpsert);
              mergedCount += freshToUpsert.length;
              pulled = 1;
            }
          }

          pushedLogIds = latestCompacted.retainedAll.map((e) => e.id).toList();
          expiredLogIds = List<String>.from(latestCompacted.expiredTombstoneIds);

          return {
            'schema_version': 2,
            'year_month': yearMonth,
            'updated_at': payloadNowUtc.toIso8601String(),
            'entries':
                latestCompacted.active.map((e) => e.toSyncJson()).toList(),
            'tombstones': latestCompacted.retainedTombstones
                .map((e) => e.toMinimalTombstoneJson())
                .toList(),
          };
        },
      );

      // Push confirmed: stamp `synced_at` on pushed entries and physically
      // garbage-collect expired tombstones from local SQLite.
      final pushSyncedAt = _nowUtc();
      await _mealLogRepo.markSynced(pushedLogIds, pushSyncedAt);
      await _mealLogRepo.hardDeleteByIds(expiredLogIds);

      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: newSha,
        dirty: false,
      );
      pushed = 1;
    } else if (remote != null) {
      if (compactedLogs.expiredTombstoneIds.isNotEmpty) {
        await _mealLogRepo.hardDeleteByIds(compactedLogs.expiredTombstoneIds);
      }
      await _appDb.updateSyncMetadata(
        filePath: path,
        remoteSha: remote.sha,
        dirty: false,
      );
    }

    return SyncReport(
      pulledFiles: pulled,
      pushedFiles: pushed,
      mergedRecords: mergedCount,
      summary: path,
    );
  }

  /// Pure deterministic UUID + `updated_at` Last-Write-Wins merge for meal logs.
  static MergeResult<MealLogEntry> mergeLogs(
    List<MealLogEntry> local,
    List<MealLogEntry> remote,
  ) {
    final localMap = {for (final e in local) e.id: e};
    final remoteMap = {for (final e in remote) e.id: e};
    final allIds = {...localMap.keys, ...remoteMap.keys};

    final merged = <MealLogEntry>[];
    final toUpdateLocally = <MealLogEntry>[];
    var remoteNeedsUpdate = false;

    for (final id in allIds) {
      final l = localMap[id];
      final r = remoteMap[id];
      if (l != null && r == null) {
        merged.add(l);
        remoteNeedsUpdate = true;
      } else if (l == null && r != null) {
        merged.add(r);
        toUpdateLocally.add(r);
      } else if (l != null && r != null) {
        if (r.updatedAt.isAfter(l.updatedAt)) {
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.updatedAt.isAfter(r.updatedAt)) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else if (r.isDeleted && !l.isDeleted) {
          // Tombstone wins on exact timestamp tie so deletions never resurrect
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.isDeleted && !r.isDeleted) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else {
          merged.add(l);
        }
      }
    }

    merged.sort((a, b) {
      final dateCmp = a.date.compareTo(b.date);
      if (dateCmp != 0) return dateCmp;
      return a.createdAt.compareTo(b.createdAt);
    });

    return MergeResult(
      merged: merged,
      toUpdateLocally: toUpdateLocally,
      remoteNeedsUpdate: remoteNeedsUpdate,
    );
  }

  /// Pure deterministic UUID + `updated_at` merge for custom foods.
  static MergeResult<FoodItem> mergeCustomFoods(
    List<FoodItem> local,
    List<FoodItem> remote,
  ) {
    final localMap = {for (final e in local) e.id: e};
    final remoteMap = {for (final e in remote) e.id: e};
    final allIds = {...localMap.keys, ...remoteMap.keys};

    final merged = <FoodItem>[];
    final toUpdateLocally = <FoodItem>[];
    var remoteNeedsUpdate = false;

    for (final id in allIds) {
      final l = localMap[id];
      final r = remoteMap[id];
      if (l != null && r == null) {
        merged.add(l);
        remoteNeedsUpdate = true;
      } else if (l == null && r != null) {
        merged.add(r);
        toUpdateLocally.add(r);
      } else if (l != null && r != null) {
        if (r.updatedAt.isAfter(l.updatedAt)) {
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.updatedAt.isAfter(r.updatedAt)) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else if (r.isDeleted && !l.isDeleted) {
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.isDeleted && !r.isDeleted) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else {
          merged.add(l);
        }
      }
    }

    return MergeResult(
      merged: merged,
      toUpdateLocally: toUpdateLocally,
      remoteNeedsUpdate: remoteNeedsUpdate,
    );
  }

  /// Pure deterministic UUID + `updated_at` merge for saved favorite meals.
  static MergeResult<SavedMeal> mergeSavedMeals(
    List<SavedMeal> local,
    List<SavedMeal> remote,
  ) {
    final localMap = {for (final e in local) e.id: e};
    final remoteMap = {for (final e in remote) e.id: e};
    final allIds = {...localMap.keys, ...remoteMap.keys};

    final merged = <SavedMeal>[];
    final toUpdateLocally = <SavedMeal>[];
    var remoteNeedsUpdate = false;

    for (final id in allIds) {
      final l = localMap[id];
      final r = remoteMap[id];
      if (l != null && r == null) {
        merged.add(l);
        remoteNeedsUpdate = true;
      } else if (l == null && r != null) {
        merged.add(r);
        toUpdateLocally.add(r);
      } else if (l != null && r != null) {
        if (r.updatedAt.isAfter(l.updatedAt)) {
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.updatedAt.isAfter(r.updatedAt)) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else if (r.isDeleted && !l.isDeleted) {
          merged.add(r);
          toUpdateLocally.add(r);
        } else if (l.isDeleted && !r.isDeleted) {
          merged.add(l);
          remoteNeedsUpdate = true;
        } else {
          merged.add(l);
        }
      }
    }

    return MergeResult(
      merged: merged,
      toUpdateLocally: toUpdateLocally,
      remoteNeedsUpdate: remoteNeedsUpdate,
    );
  }

  Future<_RemoteFileResult?> _getRemoteFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required String path,
  }) async {
    final uri = Uri.parse(
      '${AppConstants.githubApiBaseUrl}/repos/$owner/$repo/contents/$path?ref=$branch',
    );
    final resp = await _send(
      () => _client.get(uri, headers: _headers(pat)),
      secretToRedact: pat,
    );

    if (resp.statusCode == 404) return null;
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const AppException(
        'Falha de autenticação no GitHub.',
        details: 'Verifique se o PAT não expirou e possui escopo Contents (Read/Write).',
        type: AppErrorType.githubAuth,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw AppException(
        'Erro ao ler $path no GitHub (HTTP ${resp.statusCode}).',
        type: AppErrorType.network,
      );
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final sha = decoded['sha'] as String;
    final rawBase64 = ((decoded['content'] as String?) ?? '')
        .replaceAll('\n', '')
        .replaceAll('\r', '');
    final jsonString = utf8.decode(base64Decode(rawBase64));
    final parsed = jsonString.trim().isEmpty
        ? <String, dynamic>{}
        : jsonDecode(jsonString) as Map<String, dynamic>;

    return _RemoteFileResult(sha: sha, json: parsed);
  }

  Future<String> _putWithConflictRetry({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required String path,
    required String? initialSha,
    required String commitMessage,
    required Future<Map<String, dynamic>> Function(_RemoteFileResult? freshRemote)
        buildPayload,
    int maxConflictRetries = 2,
  }) async {
    var currentSha = initialSha;
    _RemoteFileResult? fresh;

    for (var attempt = 0; attempt <= maxConflictRetries; attempt++) {
      final payload = await buildPayload(fresh);
      try {
        return await _putRemoteFile(
          owner: owner,
          repo: repo,
          branch: branch,
          pat: pat,
          path: path,
          content: payload,
          sha: currentSha,
          commitMessage: attempt == 0 ? commitMessage : '$commitMessage (merge)',
        );
      } on AppException catch (e) {
        if (e.type != AppErrorType.githubConflict ||
            attempt >= maxConflictRetries) {
          rethrow;
        }
        // HTTP 409 / 422 SHA conflict: re-fetch latest remote, re-merge, and retry
        fresh = await _getRemoteFile(
          owner: owner,
          repo: repo,
          branch: branch,
          pat: pat,
          path: path,
        );
        currentSha = fresh?.sha;
      }
    }

    throw const AppException(
      'Conflito de versão (SHA) persistente no GitHub.',
      type: AppErrorType.githubConflict,
    );
  }

  Future<String> _putRemoteFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required String path,
    required Map<String, dynamic> content,
    required String? sha,
    required String commitMessage,
  }) async {
    final uri = Uri.parse(
      '${AppConstants.githubApiBaseUrl}/repos/$owner/$repo/contents/$path',
    );
    final prettyJson = const JsonEncoder.withIndent('  ').convert(content);
    final encodedContent = base64Encode(utf8.encode('$prettyJson\n'));

    final body = <String, dynamic>{
      'message': commitMessage,
      'content': encodedContent,
      'branch': branch,
    };
    if (sha != null && sha.isNotEmpty) {
      body['sha'] = sha;
    }

    final resp = await _send(
      () => _client.put(uri, headers: _headers(pat), body: jsonEncode(body)),
      secretToRedact: pat,
    );

    final lowerBody = resp.body.toLowerCase();
    final isShaConflict = resp.statusCode == 409 ||
        (resp.statusCode == 422 &&
            (lowerBody.contains('sha') ||
                lowerBody.contains('does not match') ||
                lowerBody.contains('invalid request')));
    if (isShaConflict) {
      throw const AppException(
        'Conflito de versão (SHA) detectado no GitHub.',
        type: AppErrorType.githubConflict,
      );
    }
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const AppException(
        'Sem permissão de escrita no repositório GitHub.',
        type: AppErrorType.githubAuth,
      );
    }
    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw AppException(
        'Falha ao gravar $path no GitHub (HTTP ${resp.statusCode}).',
        details: GeminiDebugLogStore.sanitizeSecretText(
          resp.body,
          knownSecrets: [pat],
        ),
        type: AppErrorType.network,
      );
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final contentObj = decoded['content'] as Map<String, dynamic>?;
    return (contentObj?['sha'] as String?) ?? '';
  }

  Map<String, String> _headers(String pat) => {
        'Authorization': 'Bearer $pat',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'Content-Type': 'application/json',
        'User-Agent': AppConstants.userAgent,
      };

  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    String? secretToRedact,
  }) async {
    try {
      return await request().timeout(const Duration(seconds: 25));
    } catch (e) {
      throw AppException(
        'Erro de rede ao comunicar com o GitHub.',
        details: GeminiDebugLogStore.sanitizeSecretText(
          e.toString(),
          knownSecrets: secretToRedact != null ? [secretToRedact] : const [],
        ),
        type: AppErrorType.network,
      );
    }
  }
}

class MergeResult<T> {
  final List<T> merged;
  final List<T> toUpdateLocally;
  final bool remoteNeedsUpdate;

  const MergeResult({
    required this.merged,
    required this.toUpdateLocally,
    required this.remoteNeedsUpdate,
  });
}

class CompactedSyncPartition<T> {
  final List<T> active;
  final List<T> retainedTombstones;
  final List<String> expiredTombstoneIds;
  final bool remoteHadExpiredTombstones;

  const CompactedSyncPartition({
    required this.active,
    required this.retainedTombstones,
    required this.expiredTombstoneIds,
    required this.remoteHadExpiredTombstones,
  });

  List<T> get retainedAll => [...active, ...retainedTombstones];
}
