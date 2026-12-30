import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/saved_meal_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';

class _InMemorySortFoodRepo implements FoodRepository {
  final List<FoodItem> _foods;
  final Set<String> _loggedIds;

  _InMemorySortFoodRepo({
    required this._foods,
    this._loggedIds = const {},
  });

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    return _foods
        .where((f) => _loggedIds.contains(f.id))
        .take(limit)
        .toList();
  }

  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final scored = await searchFoodsScored(query, limit: limit, filter: filter);
    return scored.map((e) => e.item).toList();
  }

  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final filtered = _foods.where((f) {
      if (filter == FoodSourceFilter.taco) return f.source == FoodSource.taco;
      if (filter == FoodSourceFilter.custom) return f.source != FoodSource.taco;
      return true;
    }).toList();

    if (query.trim().isEmpty && filter == FoodSourceFilter.custom) {
      filtered.sort(
        (a, b) => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      );
      return [
        for (final f in filtered.take(limit))
          ScoredFoodItem(item: f, rawScore: 1, matchScore: 1.0),
      ];
    }

    return [
      for (final f in filtered.take(limit))
        ScoredFoodItem(item: f, rawScore: 1, matchScore: 0.5),
    ];
  }

  @override
  Future<int> countFoods() async => _foods.length;

  @override
  Future<FoodItem?> findByBarcode(String barcode) async => null;

  @override
  Future<FoodItem?> findById(String id) async => null;

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async =>
      _foods.where((f) => f.source != FoodSource.taco).toList();

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveFood(FoodItem item) async {
    _foods.removeWhere((f) => f.id == item.id);
    _foods.add(item);
  }

  @override
  Future<void> softDeleteFood(String id) async {}

  @override
  Future<void> upsertMany(List<FoodItem> items) async {}
}

class _InMemorySavedMealRepo implements SavedMealRepository {
  @override
  Future<List<SavedMeal>> getSavedMeals({bool includeDeleted = false}) async =>
      const [];

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> saveSavedMeal(SavedMeal meal) async {}

  @override
  Future<void> softDeleteSavedMeal(String id) async {}

  @override
  Future<void> upsertManyFromSync(List<SavedMeal> meals) async {}
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  testWidgets(
    'ManualSearchScreen selecting Meus chip with empty query renders newest custom food as the first card',
    (tester) async {
      final oldestLogged = FoodItem(
        id: 'custom_a',
        name: 'Alimento A Antigo',
        category: 'Meus Alimentos',
        source: FoodSource.custom,
        kcalPer100g: 100,
        proteinPer100g: 10,
        carbsPer100g: 10,
        fatPer100g: 2,
        updatedAt: DateTime.utc(2026, 12, 20, 10, 0),
      );
      final middle = FoodItem(
        id: 'custom_b',
        name: 'Alimento B Meio',
        category: 'Meus Alimentos',
        source: FoodSource.custom,
        kcalPer100g: 120,
        proteinPer100g: 12,
        carbsPer100g: 12,
        fatPer100g: 3,
        updatedAt: DateTime.utc(2026, 12, 25, 10, 0),
      );
      final newest = FoodItem(
        id: 'custom_c',
        name: 'Alimento C Mais Recente',
        category: 'Meus Alimentos',
        source: FoodSource.custom,
        kcalPer100g: 140,
        proteinPer100g: 14,
        carbsPer100g: 14,
        fatPer100g: 4,
        updatedAt: DateTime.utc(2026, 12, 29, 18, 0),
      );

      final fakeFoodRepo = _InMemorySortFoodRepo(
        foods: [oldestLogged, middle, newest],
        loggedIds: const {'custom_a'},
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            foodRepositoryProvider.overrideWithValue(fakeFoodRepo),
            savedMealRepositoryProvider.overrideWithValue(_InMemorySavedMealRepo()),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const ManualSearchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to "Meus" chip with empty query
      await tester.tap(find.byKey(const Key('search_filter_custom')));
      await tester.pumpAndSettle();

      final yC = tester.getTopLeft(find.text('Alimento C Mais Recente')).dy;
      final yB = tester.getTopLeft(find.text('Alimento B Meio')).dy;
      final yA = tester.getTopLeft(find.text('Alimento A Antigo')).dy;

      // Visually rendered strictly top-to-bottom: [C, B, A]
      expect(yC, lessThan(yB));
      expect(yB, lessThan(yA));
    },
  );
}
