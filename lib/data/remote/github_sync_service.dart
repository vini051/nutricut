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
/// soft-delete tombstones (`deleted_at`) and automatic HTTP 409 conflict retry.
class GitHubSyncService {
  final AppDatabase _appDb;
  final SecureStorageService _secureStorage;
  final MealLogRepository _mealLogRepo;
  final FoodRepository _foodRepo;
  final SavedMealRepository _savedMealRepo;
  final SettingsRepositoryImpl _settingsRepo;
  final http.Client _client;

  GitHubSyncService({
    required this._appDb,
    required this._secureStorage,
    required this._mealLogRepo,
    required this._foodRepo,
    required this._savedMealRepo,
    required this._settingsRepo,
    http.Client? client,
  }) : _client = client ?? http.Client();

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
      activeYearMonth ?? AppDateUtils.toYearMonth(DateTime.now()),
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

  Future<SyncReport> _syncCustomFoodsFile({
    required String owner,
    required String repo,
    required String branch,
    required String pat,
    required bool isDirty,
    required bool createIfMissing,
  }) async {
    const path = AppConstants.githubCustomFoodsPath;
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

    var mergedFoods = localFoods;
    var mergedMeals = localSavedMeals;
    var pulled = 0;
    var mergedCount = 0;
    var remoteDiffersAfterMerge = false;

    if (remote != null && (remote.sha != storedSha || isDirty)) {
      final remoteFoodsRaw =
          (remote.json['custom_foods'] as List<dynamic>? ?? []);
      final remoteMealsRaw =
          (remote.json['saved_meals'] as List<dynamic>? ?? []);

      final remoteFoods = remoteFoodsRaw
          .whereType<Map<String, dynamic>>()
          .map(FoodItem.fromSyncJson)
          .toList();
      final remoteMeals = remoteMealsRaw
          .whereType<Map<String, dynamic>>()
          .map(SavedMeal.fromSyncJson)
          .toList();

      final foodMerge = mergeCustomFoods(localFoods, remoteFoods);
      final mealMerge = mergeSavedMeals(localSavedMeals, remoteMeals);

      mergedFoods = foodMerge.merged;
      mergedMeals = mealMerge.merged;

      if (foodMerge.toUpdateLocally.isNotEmpty) {
        await _foodRepo.upsertMany(foodMerge.toUpdateLocally);
        mergedCount += foodMerge.toUpdateLocally.length;
      }
      if (mealMerge.toUpdateLocally.isNotEmpty) {
        await _savedMealRepo.upsertManyFromSync(mealMerge.toUpdateLocally);
        mergedCount += mealMerge.toUpdateLocally.length;
      }
      if (mergedCount > 0) pulled = 1;
      remoteDiffersAfterMerge =
          foodMerge.remoteNeedsUpdate || mealMerge.remoteNeedsUpdate;
    }

    final needsPush =
        isDirty ||
        remoteDiffersAfterMerge ||
        (remote == null && (createIfMissing || mergedFoods.isNotEmpty || mergedMeals.isNotEmpty));

    var pushed = 0;
    if (needsPush) {
      final newSha = await _putWithConflictRetry(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        path: path,
        initialSha: remote?.sha,
        commitMessage: 'nutricut: sync custom foods & favorite meals',
        buildPayload: (freshRemote) async {
          var latestFoods = mergedFoods;
          var latestMeals = mergedMeals;
          if (freshRemote != null) {
            final freshRemoteFoods =
                (freshRemote.json['custom_foods'] as List<dynamic>? ?? [])
                    .whereType<Map<String, dynamic>>()
                    .map(FoodItem.fromSyncJson)
                    .toList();
            final freshRemoteMeals =
                (freshRemote.json['saved_meals'] as List<dynamic>? ?? [])
                    .whereType<Map<String, dynamic>>()
                    .map(SavedMeal.fromSyncJson)
                    .toList();

            final remergedFoods = mergeCustomFoods(mergedFoods, freshRemoteFoods);
            final remergedMeals = mergeSavedMeals(mergedMeals, freshRemoteMeals);
            if (remergedFoods.toUpdateLocally.isNotEmpty) {
              await _foodRepo.upsertMany(remergedFoods.toUpdateLocally);
              mergedCount += remergedFoods.toUpdateLocally.length;
              pulled = 1;
            }
            if (remergedMeals.toUpdateLocally.isNotEmpty) {
              await _savedMealRepo.upsertManyFromSync(
                remergedMeals.toUpdateLocally,
              );
              mergedCount += remergedMeals.toUpdateLocally.length;
              pulled = 1;
            }
            latestFoods = remergedFoods.merged;
            latestMeals = remergedMeals.merged;
          }
          return {
            'schema_version': 1,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
            'custom_foods': latestFoods.map((f) => f.toSyncJson()).toList(),
            'saved_meals': latestMeals.map((m) => m.toSyncJson()).toList(),
          };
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

    var mergedLogs = localLogs;
    var pulled = 0;
    var mergedCount = 0;
    var remoteNeedsUpdate = false;

    if (remote != null && (remote.sha != storedSha || isDirty)) {
      final remoteEntriesRaw = (remote.json['entries'] as List<dynamic>? ?? []);
      final remoteEntries = remoteEntriesRaw
          .map((e) => MealLogEntry.fromSyncJson(e as Map<String, dynamic>))
          .toList();

      final merge = mergeLogs(localLogs, remoteEntries);
      mergedLogs = merge.merged;
      if (merge.toUpdateLocally.isNotEmpty) {
        await _mealLogRepo.upsertManyFromSync(merge.toUpdateLocally);
        mergedCount = merge.toUpdateLocally.length;
        pulled = 1;
      }
      remoteNeedsUpdate = merge.remoteNeedsUpdate;
    }

    final needsPush =
        isDirty ||
        remoteNeedsUpdate ||
        (remote == null && (createIfMissing || mergedLogs.isNotEmpty));

    var pushed = 0;
    if (needsPush) {
      final newSha = await _putWithConflictRetry(
        owner: owner,
        repo: repo,
        branch: branch,
        pat: pat,
        path: path,
        initialSha: remote?.sha,
        commitMessage: 'nutricut: sync logs/$yearMonth',
        buildPayload: (freshRemote) async {
          var latestLogs = mergedLogs;
          if (freshRemote != null) {
            final freshRemoteEntries =
                (freshRemote.json['entries'] as List<dynamic>? ?? [])
                    .map(
                      (e) => MealLogEntry.fromSyncJson(e as Map<String, dynamic>),
                    )
                    .toList();
            final remerged = mergeLogs(mergedLogs, freshRemoteEntries);
            if (remerged.toUpdateLocally.isNotEmpty) {
              await _mealLogRepo.upsertManyFromSync(remerged.toUpdateLocally);
            }
            latestLogs = remerged.merged;
          }
          return {
            'schema_version': 1,
            'year_month': yearMonth,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
            'entries': latestLogs.map((e) => e.toSyncJson()).toList(),
          };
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
