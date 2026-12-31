import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/gemini_service.dart';
import 'package:nutricut/data/remote/github_sync_service.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/remote/web_nutrition_search_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';

// -----------------------------------------------------------------------------
// Infrastructure & Service Providers
// -----------------------------------------------------------------------------

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final secureStorageProvider = Provider<SecureStorageService>(
  (ref) => SecureStorageService(),
);

final foodRepositoryProvider = Provider<FoodRepository>(
  (ref) => FoodRepositoryImpl(ref.watch(appDatabaseProvider)),
);

final mealLogRepositoryProvider = Provider<MealLogRepository>(
  (ref) => MealLogRepositoryImpl(ref.watch(appDatabaseProvider)),
);

final settingsRepositoryProvider = Provider<SettingsRepositoryImpl>(
  (ref) => SettingsRepositoryImpl(ref.watch(appDatabaseProvider)),
);

final openFoodFactsServiceProvider = Provider<OpenFoodFactsService>(
  (ref) => OpenFoodFactsService(),
);

final webNutritionSearchServiceProvider = Provider<WebNutritionSearchService>(
  (ref) => GeminiWebNutritionSearchService(
    secureStorage: ref.watch(secureStorageProvider),
  ),
);

final nutritionLookupServiceProvider = Provider<NutritionLookupService>(
  (ref) => NutritionLookupService(
    foodRepo: ref.watch(foodRepositoryProvider),
    openFoodFacts: ref.watch(openFoodFactsServiceProvider),
    webSearch: ref.watch(webNutritionSearchServiceProvider),
  ),
);

final geminiDebugLogStoreProvider = Provider<GeminiDebugLogStore>((ref) {
  final store = GeminiDebugLogStore();
  ref.onDispose(store.dispose);
  return store;
});

final geminiServiceProvider = Provider<GeminiService>(
  (ref) => GeminiService(
    secureStorage: ref.watch(secureStorageProvider),
    nutritionLookup: ref.watch(nutritionLookupServiceProvider),
    debugLogStore: ref.watch(geminiDebugLogStoreProvider),
  ),
);

final githubSyncServiceProvider = Provider<GitHubSyncService>(
  (ref) => GitHubSyncService(
    appDb: ref.watch(appDatabaseProvider),
    secureStorage: ref.watch(secureStorageProvider),
    mealLogRepo: ref.watch(mealLogRepositoryProvider),
    foodRepo: ref.watch(foodRepositoryProvider),
    settingsRepo: ref.watch(settingsRepositoryProvider),
  ),
);

/// Formats the app version from platform package metadata (populated from
/// `pubspec.yaml` and CI `--build-name`/`--build-number`) as `v1.x.x`
/// (appending `· build N` when a build number is present for traceability).
String formatAppVersion(String version, {String? buildNumber}) {
  final cleanVersion = version.trim();
  if (cleanVersion.isEmpty) return '';
  final normalized =
      cleanVersion.startsWith('v') ? cleanVersion : 'v$cleanVersion';
  final cleanBuild = buildNumber?.trim() ?? '';
  if (cleanBuild.isNotEmpty) {
    return '$normalized · build $cleanBuild';
  }
  return normalized;
}

/// Single source of truth for the installed app version at runtime, sourced
/// directly from platform metadata generated from `pubspec.yaml` (and CI
/// `--build-name` / `--build-number`).
final appVersionProvider = FutureProvider<String>((ref) async {
  try {
    final info = await PackageInfo.fromPlatform();
    return formatAppVersion(info.version, buildNumber: info.buildNumber);
  } catch (_) {
    return '';
  }
});

// -----------------------------------------------------------------------------
// Credentials Presence Snapshot (Never exposes raw keys into widgets directly)
// -----------------------------------------------------------------------------

class CredentialsPresence {
  final bool hasGeminiKey;
  final bool hasGithubPat;

  const CredentialsPresence({
    this.hasGeminiKey = false,
    this.hasGithubPat = false,
  });
}

class CredentialsPresenceNotifier extends AsyncNotifier<CredentialsPresence> {
  @override
  Future<CredentialsPresence> build() async {
    final storage = ref.watch(secureStorageProvider);
    final hasGemini = await storage.hasGeminiApiKey();
    final hasGithub = await storage.hasGithubPat();
    return CredentialsPresence(
      hasGeminiKey: hasGemini,
      hasGithubPat: hasGithub,
    );
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
  }
}

final credentialsPresenceProvider =
    AsyncNotifierProvider<CredentialsPresenceNotifier, CredentialsPresence>(
      CredentialsPresenceNotifier.new,
    );

// -----------------------------------------------------------------------------
// Selected Date Provider
// -----------------------------------------------------------------------------

class SelectedDateNotifier extends Notifier<DateTime> {
  @override
  DateTime build() => AppDateUtils.dateOnly(DateTime.now());

  void setDate(DateTime date) {
    state = AppDateUtils.dateOnly(date);
  }

  void goToPreviousDay() {
    state = state.subtract(const Duration(days: 1));
  }

  void goToNextDay() {
    state = state.add(const Duration(days: 1));
  }

  void goToToday() {
    state = AppDateUtils.dateOnly(DateTime.now());
  }
}

final selectedDateProvider = NotifierProvider<SelectedDateNotifier, DateTime>(
  SelectedDateNotifier.new,
);

// -----------------------------------------------------------------------------
// Settings Provider
// -----------------------------------------------------------------------------

class SettingsNotifier extends AsyncNotifier<UserSettings> {
  @override
  Future<UserSettings> build() async {
    return ref.watch(settingsRepositoryProvider).loadSettings();
  }

  Future<void> updateSettings(
    UserSettings updated, {
    bool triggerSync = true,
  }) async {
    final withTimestamp = updated.copyWith(updatedAt: DateTime.now().toUtc());
    await ref.read(settingsRepositoryProvider).saveSettings(withTimestamp);
    state = AsyncData(withTimestamp);
    if (triggerSync) {
      unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final current = state.value ?? UserSettings.defaults();
    await updateSettings(current.copyWith(themeMode: mode), triggerSync: false);
  }

  Future<void> dismissOnboarding() async {
    final current = state.value ?? UserSettings.defaults();
    await updateSettings(
      current.copyWith(onboardingDismissed: true),
      triggerSync: false,
    );
  }

  Future<void> reload() async {
    final loaded = await ref.read(settingsRepositoryProvider).loadSettings();
    state = AsyncData(loaded);
  }
}

final settingsProvider =
    AsyncNotifierProvider<SettingsNotifier, UserSettings>(SettingsNotifier.new);

// -----------------------------------------------------------------------------
// Daily Meal Logs Provider
// -----------------------------------------------------------------------------

class DailyLogsNotifier extends AsyncNotifier<List<MealLogEntry>> {
  static const _uuid = Uuid();

  @override
  Future<List<MealLogEntry>> build() async {
    final selectedDate = ref.watch(selectedDateProvider);
    final isoDate = AppDateUtils.toIsoDate(selectedDate);
    return ref.watch(mealLogRepositoryProvider).getLogsForDate(isoDate);
  }

  Future<void> confirmDraftItems({
    required List<DraftMealItem> items,
    required MealType mealType,
    DateTime? targetDate,
    bool saveNewCustomFoods = false,
  }) async {
    if (items.isEmpty) return;
    final DateTime date = targetDate ?? ref.read(selectedDateProvider);
    final isoDate = AppDateUtils.toIsoDate(date);
    final now = DateTime.now().toUtc();

    final entries = <MealLogEntry>[];
    final foodRepo = ref.read(foodRepositoryProvider);

    for (final draft in items) {
      if (!draft.grams.isFinite || draft.grams <= 0) continue;
      String? foodId = draft.foodId;

      var savedToCustom = false;
      // Strict opt-in rule: NEVER save voice/photo/OFF/WEB_SEARCH/AI_ESTIMATE
      // items automatically into custom_foods. Persist ONLY when the user
      // explicitly opted in via per-item `draft.saveAsCustomFood == true`.
      if (draft.saveAsCustomFood && draft.isEligibleForCatalogSave) {
        final savedFood = await _persistDraftToCustomCatalog(
          foodRepo: foodRepo,
          draft: draft,
          now: now,
        );
        foodId = savedFood.id;
        savedToCustom = true;
      }

      final persistedSource = savedToCustom
          ? 'custom'
          : switch (draft.nutritionSource) {
              NutritionDataSource.taco => 'taco',
              NutritionDataSource.custom => 'custom',
              NutritionDataSource.openFoodFacts => 'open_food_facts',
              NutritionDataSource.webSearch => 'web_search',
              NutritionDataSource.aiEstimate => draft.source,
            };

      entries.add(
        MealLogEntry(
          id: _uuid.v4(),
          date: isoDate,
          mealType: mealType,
          foodId: foodId,
          foodName: draft.name,
          grams: draft.grams,
          kcalPer100g: draft.kcalPer100g,
          proteinPer100g: draft.proteinPer100g,
          carbsPer100g: draft.carbsPer100g,
          fatPer100g: draft.fatPer100g,
          fiberPer100g: draft.fiberPer100g,
          source: persistedSource,
          notes: draft.householdMeasureNote,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }

    if (entries.isEmpty) return;
    await ref.read(mealLogRepositoryProvider).saveEntries(entries);
    ref.invalidate(customFoodLookupMapProvider);
    await reload();
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
  }

  /// Decoupled catalog-only save ("Só salvar na base"): persists eligible
  /// items exclusively into `custom_foods` (performing barcode upsert when EAN
  /// is present) and triggers `/data/custom_foods.json` sync WITHOUT creating
  /// any consumption records in `meal_logs`.
  Future<int> saveDraftItemsToCatalogOnly(List<DraftMealItem> items) async {
    if (items.isEmpty) return 0;
    final now = DateTime.now().toUtc();
    final foodRepo = ref.read(foodRepositoryProvider);
    var savedCount = 0;

    for (final draft in items) {
      if (draft.name.trim().isEmpty) continue;
      await _persistDraftToCustomCatalog(
        foodRepo: foodRepo,
        draft: draft,
        now: now,
      );
      savedCount++;
    }

    if (savedCount > 0) {
      ref.invalidate(customFoodLookupMapProvider);
      unawaited(
        ref.read(syncControllerProvider.notifier).triggerBackgroundPush(),
      );
    }
    return savedCount;
  }

  Future<FoodItem> _persistDraftToCustomCatalog({
    required FoodRepository foodRepo,
    required DraftMealItem draft,
    required DateTime now,
  }) async {
    final cleanBarcode = draft.barcode?.trim();
    final hasBarcode = cleanBarcode != null && cleanBarcode.isNotEmpty;
    final cleanName = draft.name.trim();
    final cleanBrand = draft.brand?.trim();

    // Idempotent deduplication: reuse existing active custom food matching
    // barcode (when non-empty) OR normalized name + compatible brand.
    FoodItem? existingDuplicate;
    if (hasBarcode) {
      final byBarcode = await foodRepo.findByBarcode(cleanBarcode);
      if (byBarcode != null &&
          !byBarcode.isDeleted &&
          byBarcode.isCustomSyncable) {
        existingDuplicate = byBarcode;
      }
    }

    if (existingDuplicate == null &&
        draft.foodId != null &&
        draft.foodId!.isNotEmpty &&
        draft.nutritionSource == NutritionDataSource.custom) {
      final byId = await foodRepo.findById(draft.foodId!);
      if (byId != null && !byId.isDeleted && byId.isCustomSyncable) {
        existingDuplicate = byId;
      }
    }

    if (existingDuplicate == null && cleanName.isNotEmpty) {
      final activeCustoms = await foodRepo.getCustomFoods(includeDeleted: false);
      for (final existing in activeCustoms) {
        if (existing.isRecipe) continue;
        if (FoodRepositoryImpl.isSameNormalizedCustomFood(
          existingName: existing.name,
          existingBrand: existing.brand,
          candidateName: cleanName,
          candidateBrand: cleanBrand,
        )) {
          existingDuplicate = existing;
          break;
        }
      }
    }

    final resolvedId = existingDuplicate?.id ??
        ((draft.foodId != null &&
                draft.foodId!.isNotEmpty &&
                draft.nutritionSource == NutritionDataSource.custom)
            ? draft.foodId!
            : 'custom_${_uuid.v4()}');
    final resolvedBarcode = hasBarcode
        ? cleanBarcode
        : (existingDuplicate?.barcode?.trim().isNotEmpty == true
            ? existingDuplicate!.barcode!.trim()
            : null);
    final resolvedBrand = (cleanBrand != null && cleanBrand.isNotEmpty)
        ? cleanBrand
        : existingDuplicate?.brand;
    final defaultServingG =
        (draft.grams.isFinite && draft.grams > 0) ? draft.grams : 100.0;

    final candidate = FoodItem(
      id: resolvedId,
      name: cleanName,
      brand: resolvedBrand,
      category: existingDuplicate?.category ?? 'Meus Alimentos',
      barcode: resolvedBarcode,
      source: FoodSource.custom,
      kcalPer100g: draft.kcalPer100g,
      proteinPer100g: draft.proteinPer100g,
      carbsPer100g: draft.carbsPer100g,
      fatPer100g: draft.fatPer100g,
      fiberPer100g: draft.fiberPer100g,
      defaultServingG: defaultServingG,
      defaultServingLabel:
          draft.householdMeasureNote ?? existingDuplicate?.defaultServingLabel,
      aliases: existingDuplicate?.aliases,
      updatedAt: now,
      syncedAt: existingDuplicate?.syncedAt,
    );
    await foodRepo.saveFood(candidate);

    if (resolvedBarcode != null) {
      final persisted = await foodRepo.findByBarcode(resolvedBarcode);
      if (persisted != null) return persisted;
    }
    return candidate;
  }

  /// Persists a materialized recipe [FoodItem] into `custom_foods` and, when
  /// [logPortionGrams] (`> 0`) and [mealType] are supplied, logs **exactly 1**
  /// proportional [MealLogEntry] referencing the recipe's `foodId`.
  ///
  /// When [logPortionGrams] is `null` ("Só salvar receita" or editing an
  /// existing recipe), creates ZERO rows in `meal_logs` and never touches
  /// historical logs.
  Future<FoodItem> saveMaterializedRecipe({
    required FoodItem recipe,
    double? logPortionGrams,
    MealType? mealType,
    DateTime? targetDate,
  }) async {
    final now = DateTime.now().toUtc();
    final stampedRecipe = recipe.copyWith(
      source: FoodSource.custom,
      updatedAt: now,
      clearDeletedAt: true,
    );
    await ref.read(foodRepositoryProvider).saveFood(stampedRecipe);
    ref.invalidate(customFoodLookupMapProvider);

    if (logPortionGrams != null &&
        logPortionGrams.isFinite &&
        logPortionGrams > 0 &&
        mealType != null) {
      final DateTime date = targetDate ?? ref.read(selectedDateProvider);
      final isoDate = AppDateUtils.toIsoDate(date);
      final yieldLabel = stampedRecipe.recipeYieldG != null
          ? 'Receita (rend. ${stampedRecipe.recipeYieldG!.round()}g)'
          : 'Receita';
      final entry = MealLogEntry(
        id: _uuid.v4(),
        date: isoDate,
        mealType: mealType,
        foodId: stampedRecipe.id,
        foodName: stampedRecipe.name,
        grams: logPortionGrams,
        kcalPer100g: stampedRecipe.kcalPer100g,
        proteinPer100g: stampedRecipe.proteinPer100g,
        carbsPer100g: stampedRecipe.carbsPer100g,
        fatPer100g: stampedRecipe.fatPer100g,
        fiberPer100g: stampedRecipe.fiberPer100g,
        source: 'recipe',
        notes: yieldLabel,
        createdAt: now,
        updatedAt: now,
      );
      await ref.read(mealLogRepositoryProvider).saveEntries([entry]);
      await reload();
    }

    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    return stampedRecipe;
  }

  Future<void> updateEntry(MealLogEntry entry) async {
    await ref.read(mealLogRepositoryProvider).updateEntry(entry);
    await reload();
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
  }

  Future<void> deleteEntry(String id) async {
    await ref.read(mealLogRepositoryProvider).softDeleteEntry(id);
    await reload();
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
  }

  /// Copies [sourceEntries] into [targetDate] + [targetMealType], stamping fresh
  /// UUID v4 identifiers, `syncedAt = null`, and current UTC `createdAt`/`updatedAt`
  /// while preserving exact grams, foodId, foodName, source, notes, and macros.
  Future<List<MealLogEntry>> copyMealEntries({
    required List<MealLogEntry> sourceEntries,
    required DateTime targetDate,
    required MealType targetMealType,
  }) async {
    if (sourceEntries.isEmpty) return const [];

    final now = DateTime.now().toUtc();
    final targetIsoDate = AppDateUtils.toIsoDate(targetDate);
    final copies = sourceEntries
        .where((e) => !e.isDeleted)
        .map(
          (e) => MealLogEntry(
            id: _uuid.v4(),
            date: targetIsoDate,
            mealType: targetMealType,
            foodId: e.foodId,
            foodName: e.foodName,
            grams: e.grams,
            kcalPer100g: e.kcalPer100g,
            proteinPer100g: e.proteinPer100g,
            carbsPer100g: e.carbsPer100g,
            fatPer100g: e.fatPer100g,
            fiberPer100g: e.fiberPer100g,
            source: e.source,
            notes: e.notes,
            createdAt: now,
            updatedAt: now,
            deletedAt: null,
            syncedAt: null,
          ),
        )
        .toList();

    if (copies.isEmpty) return const [];

    await ref.read(mealLogRepositoryProvider).saveEntries(copies);

    final activeDate = ref.read(selectedDateProvider);
    if (AppDateUtils.isSameDay(activeDate, targetDate)) {
      await reload();
    }
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    return copies;
  }

  Future<void> reload() async {
    final isoDate = AppDateUtils.toIsoDate(ref.read(selectedDateProvider));
    final fresh =
        await ref.read(mealLogRepositoryProvider).getLogsForDate(isoDate);
    state = AsyncData(fresh);
  }
}

final dailyLogsProvider =
    AsyncNotifierProvider<DailyLogsNotifier, List<MealLogEntry>>(
      DailyLogsNotifier.new,
    );

/// Previous day's logs (`selectedDate - 1 day`) used to conditionally expose
/// the 1-tap **"Copiar de ontem"** shortcut on empty meal sections.
final yesterdayLogsProvider = FutureProvider<List<MealLogEntry>>((ref) async {
  final selectedDate = ref.watch(selectedDateProvider);
  ref.watch(dailyLogsProvider);
  final yesterday = DateTime(
    selectedDate.year,
    selectedDate.month,
    selectedDate.day - 1,
  );
  final iso = AppDateUtils.toIsoDate(yesterday);
  return ref.watch(mealLogRepositoryProvider).getLogsForDate(iso);
});

/// Computed daily macro totals from `dailyLogsProvider`.
final dailyTotalsProvider = Provider<MacroTotals>((ref) {
  final logs = ref.watch(dailyLogsProvider).value ?? const [];
  return MacroTotals.fromEntries(logs);
});

// -----------------------------------------------------------------------------
// GitHub Sync Orchestrator Provider (Startup Pull + Background Retry Queue)
// -----------------------------------------------------------------------------

class SyncController extends Notifier<SyncStatusState> {
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _inFlight = false;
  bool _disposed = false;

  @override
  SyncStatusState build() {
    _disposed = false;
    _init();
    ref.onDispose(() {
      _disposed = true;
      _connectivitySub?.cancel();
      _connectivitySub = null;
    });
    return const SyncStatusState(status: SyncStatusType.unconfigured);
  }

  Future<void> _init() async {
    final service = ref.read(githubSyncServiceProvider);
    final configured = await service.isConfigured();
    if (_disposed) return;
    final db = ref.read(appDatabaseProvider);
    final dirty = await db.getDirtyPaths();
    if (_disposed) return;
    final lastSync = await db.getLatestSyncTimestamp();
    if (_disposed) return;

    if (!configured) {
      state = SyncStatusState(
        status: SyncStatusType.unconfigured,
        pendingCount: dirty.length,
        lastSyncedAt: lastSync,
      );
      return;
    }

    // Listen for connectivity recovery to flush queued offline mutations
    try {
      _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
        if (_disposed) return;
        final online = results.any((r) => r != ConnectivityResult.none);
        if (online && state.pendingCount > 0 && !_inFlight) {
          unawaited(syncNow(silent: true));
        }
      });
    } catch (_) {}

    if (_disposed) {
      await _connectivitySub?.cancel();
      _connectivitySub = null;
      return;
    }

    state = SyncStatusState(
      status: dirty.isNotEmpty
          ? SyncStatusType.pendingOffline
          : SyncStatusType.synced,
      pendingCount: dirty.length,
      lastSyncedAt: lastSync,
    );

    // Startup smart pull/merge if online
    unawaited(syncNow(silent: true));
  }

  /// Called after any local mutation: pushes in background if online, or keeps
  /// queued in SQLite `sync_metadata` for automatic retry when signal returns.
  Future<void> triggerBackgroundPush() async {
    if (_disposed) return;
    final service = ref.read(githubSyncServiceProvider);
    final configured = await service.isConfigured();
    if (_disposed) return;
    final dirty = await ref.read(appDatabaseProvider).getDirtyPaths();
    if (_disposed) return;

    if (!configured) {
      state = state.copyWith(
        status: SyncStatusType.unconfigured,
        pendingCount: dirty.length,
      );
      return;
    }

    final online = await service.hasNetworkConnectivity();
    if (_disposed) return;
    if (!online) {
      state = state.copyWith(
        status: SyncStatusType.pendingOffline,
        pendingCount: dirty.length,
        message: 'Alterações salvas localmente. Sincronizará ao reconectar.',
      );
      return;
    }

    await syncNow(silent: true);
  }

  /// Manual or automatic bidirectional GitHub sync.
  Future<SyncReport?> syncNow({bool silent = false}) async {
    if (_inFlight || _disposed) return null;
    final service = ref.read(githubSyncServiceProvider);
    final configured = await service.isConfigured();
    if (_disposed) return null;
    if (!configured) {
      state = const SyncStatusState(
        status: SyncStatusType.unconfigured,
        message: 'Configure o repositório GitHub nas Configurações.',
      );
      return null;
    }

    final online = await service.hasNetworkConnectivity();
    if (_disposed) return null;
    final dirty = await ref.read(appDatabaseProvider).getDirtyPaths();
    if (_disposed) return null;
    if (!online) {
      state = state.copyWith(
        status: SyncStatusType.pendingOffline,
        pendingCount: dirty.length,
        message: 'Sem conexão com a internet.',
      );
      return null;
    }

    _inFlight = true;
    state = state.copyWith(
      status: SyncStatusType.syncing,
      clearMessage: true,
    );

    try {
      final activeYm = AppDateUtils.toYearMonth(ref.read(selectedDateProvider));
      final report = await service.syncAll(activeYearMonth: activeYm);
      if (_disposed) return report;
      final remainingDirty = await ref.read(appDatabaseProvider).getDirtyPaths();
      if (_disposed) return report;

      // Reload UI providers if remote updates were merged locally
      if (report.pulledFiles > 0) {
        ref.invalidate(customFoodLookupMapProvider);
        await ref.read(settingsProvider.notifier).reload();
        await ref.read(dailyLogsProvider.notifier).reload();
      }
      if (_disposed) return report;

      state = SyncStatusState(
        status: remainingDirty.isEmpty
            ? SyncStatusType.synced
            : SyncStatusType.pendingOffline,
        lastSyncedAt: DateTime.now(),
        pendingCount: remainingDirty.length,
        message: report.summary,
      );
      return report;
    } on AppException catch (e) {
      if (!_disposed) {
        final remainingDirty =
            await ref.read(appDatabaseProvider).getDirtyPaths();
        if (!_disposed) {
          final isOfflineErr = e.type == AppErrorType.network;
          state = state.copyWith(
            status: isOfflineErr
                ? SyncStatusType.pendingOffline
                : SyncStatusType.error,
            pendingCount: remainingDirty.length,
            message: e.message,
          );
        }
      }
      if (!silent) rethrow;
      return null;
    } catch (e) {
      if (!_disposed) {
        final remainingDirty =
            await ref.read(appDatabaseProvider).getDirtyPaths();
        if (!_disposed) {
          state = state.copyWith(
            status: SyncStatusType.error,
            pendingCount: remainingDirty.length,
            message: 'Falha ao sincronizar: $e',
          );
        }
      }
      if (!silent) rethrow;
      return null;
    } finally {
      _inFlight = false;
    }
  }

  /// Triggered from Settings -> "Testar e Sincronizar Agora".
  Future<SyncReport> testAndSyncNow({
    required String owner,
    required String repo,
    required String branch,
    String? patOverride,
  }) async {
    _inFlight = true;
    if (!_disposed) {
      state = state.copyWith(status: SyncStatusType.syncing, clearMessage: true);
    }
    try {
      final report = await ref.read(githubSyncServiceProvider).testAndSyncNow(
            ownerOverride: owner,
            repoOverride: repo,
            branchOverride: branch,
            patOverride: patOverride,
          );
      if (!_disposed) {
        ref.invalidate(customFoodLookupMapProvider);
        await ref.read(settingsProvider.notifier).reload();
        await ref.read(dailyLogsProvider.notifier).reload();
      }
      if (!_disposed) {
        state = SyncStatusState(
          status: SyncStatusType.synced,
          lastSyncedAt: DateTime.now(),
          pendingCount: 0,
          message: report.summary,
        );
      }
      return report;
    } catch (e) {
      if (!_disposed) {
        final dirty = await ref.read(appDatabaseProvider).getDirtyPaths();
        if (!_disposed) {
          state = state.copyWith(
            status: SyncStatusType.error,
            pendingCount: dirty.length,
            message: e.toString(),
          );
        }
      }
      rethrow;
    } finally {
      _inFlight = false;
    }
  }
}

final syncControllerProvider =
    NotifierProvider<SyncController, SyncStatusState>(SyncController.new);

// -----------------------------------------------------------------------------
// O(1) Custom Food & Recipe Lookup Map (Home semantic icon resolution, no N+1)
// -----------------------------------------------------------------------------

final customFoodLookupMapProvider = FutureProvider<Map<String, FoodItem>>((
  ref,
) async {
  try {
    final foods = await ref
        .watch(foodRepositoryProvider)
        .getCustomFoods(includeDeleted: false);
    return {for (final f in foods) f.id: f};
  } catch (_) {
    return const <String, FoodItem>{};
  }
});

// -----------------------------------------------------------------------------
// Recoverable Pending AI Input Provider (Preserves audio/photo/text on 503/offline)
// -----------------------------------------------------------------------------

class PendingAiInputNotifier extends Notifier<PendingAiInput?> {
  @override
  PendingAiInput? build() => null;

  void preserve(PendingAiInput input) {
    state = input;
  }

  void clear() {
    state = null;
  }
}

final pendingAiInputProvider =
    NotifierProvider<PendingAiInputNotifier, PendingAiInput?>(
      PendingAiInputNotifier.new,
    );
