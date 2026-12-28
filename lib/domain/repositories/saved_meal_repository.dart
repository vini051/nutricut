import 'package:nutricut/domain/entities/saved_meal.dart';

abstract class SavedMealRepository {
  Future<List<SavedMeal>> getSavedMeals({bool includeDeleted = false});
  Future<void> saveSavedMeal(SavedMeal meal);
  Future<void> softDeleteSavedMeal(String id);
  Future<void> upsertManyFromSync(List<SavedMeal> meals);
}
