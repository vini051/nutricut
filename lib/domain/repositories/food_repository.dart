import 'package:nutricut/domain/entities/food_item.dart';

abstract class FoodRepository {
  Future<List<FoodItem>> searchFoods(String query, {int limit = 40});
  Future<FoodItem?> findByBarcode(String barcode);
  Future<FoodItem?> findById(String id);
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false});
  Future<void> saveFood(FoodItem item);
  Future<void> softDeleteFood(String id);
  Future<void> upsertMany(List<FoodItem> items);
  Future<int> countFoods();
}
