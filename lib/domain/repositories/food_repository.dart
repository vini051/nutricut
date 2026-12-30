import 'package:nutricut/domain/entities/food_item.dart';

enum FoodSourceFilter { all, taco, custom, customSimple, recipes }

class ScoredFoodItem {
  final FoodItem item;
  final int rawScore;

  /// Normalized lexical adherence score in `[0.0, 1.0]`.
  final double matchScore;

  const ScoredFoodItem({
    required this.item,
    required this.rawScore,
    required this.matchScore,
  });
}

abstract class FoodRepository {
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  });

  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  });

  /// Returns recently logged active foods (derived from `meal_logs` ordered by
  /// most recent usage), optionally filtered by source.
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  });

  Future<FoodItem?> findByBarcode(String barcode);
  Future<FoodItem?> findById(String id);
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false});
  Future<void> saveFood(FoodItem item);
  Future<void> softDeleteFood(String id);
  Future<void> upsertMany(List<FoodItem> items);
  Future<void> markSynced(List<String> ids, DateTime syncedAt);
  Future<void> hardDeleteByIds(List<String> ids);
  Future<int> countFoods();
}
