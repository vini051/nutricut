import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

/// Origin of the nutritional values attached to a draft item in review.
/// Matches the 5-tier Agentic RAG source precedence:
/// CUSTOM > TACO > OPEN_FOOD_FACTS > WEB_SEARCH > AI_ESTIMATE.
enum NutritionDataSource {
  custom('CUSTOM', 'Base Pessoal'),
  taco('TACO', 'TACO'),
  openFoodFacts('OPEN_FOOD_FACTS', 'OpenFoodFacts'),
  webSearch('WEB_SEARCH', 'Pesquisa Web'),
  aiEstimate('AI_ESTIMATE', 'Estimativa IA');

  const NutritionDataSource(this.apiValue, this.displayLabel);

  final String apiValue;
  final String displayLabel;

  static NutritionDataSource fromApiValue(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    for (final value in NutritionDataSource.values) {
      if (value.apiValue == normalized) return value;
    }
    if (normalized.contains('CUSTOM') || normalized.contains('PESSOAL')) {
      return NutritionDataSource.custom;
    }
    if (normalized.contains('TACO')) {
      return NutritionDataSource.taco;
    }
    if (normalized.contains('OPEN_FOOD') || normalized.contains('OFF')) {
      return NutritionDataSource.openFoodFacts;
    }
    if (normalized.contains('WEB') ||
        normalized.contains('SEARCH') ||
        normalized.contains('TBCA')) {
      return NutritionDataSource.webSearch;
    }
    return NutritionDataSource.aiEstimate;
  }

  static NutritionDataSource fromFoodSource(FoodSource source) {
    switch (source) {
      case FoodSource.taco:
        return NutritionDataSource.taco;
      case FoodSource.custom:
        return NutritionDataSource.custom;
      case FoodSource.openFoodFacts:
        return NutritionDataSource.openFoodFacts;
      case FoodSource.ai:
        return NutritionDataSource.aiEstimate;
    }
  }
}

/// Mutable draft item shown in the Human-in-the-Loop review bottom sheet before
/// saving to SQLite. Recalculates live macros whenever `grams` changes.
class DraftMealItem {
  final String tempId;
  final String? foodId;
  final String name;
  final String? brand;
  final String? barcode;
  final double grams;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final String? householdMeasureNote;
  final String source; // input method: audio_ai, vision_ai, barcode, manual, favorite
  final NutritionDataSource nutritionSource;
  final bool canSaveAsCustomFood;

  const DraftMealItem({
    required this.tempId,
    this.foodId,
    required this.name,
    this.brand,
    this.barcode,
    required this.grams,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.householdMeasureNote,
    this.source = 'manual',
    this.nutritionSource = NutritionDataSource.aiEstimate,
    this.canSaveAsCustomFood = false,
  });

  double get kcal => (kcalPer100g * grams) / 100.0;
  double get protein => (proteinPer100g * grams) / 100.0;
  double get carbs => (carbsPer100g * grams) / 100.0;
  double get fat => (fatPer100g * grams) / 100.0;
  double get fiber => (fiberPer100g * grams) / 100.0;

  DraftMealItem copyWith({
    String? tempId,
    String? foodId,
    String? name,
    String? brand,
    String? barcode,
    double? grams,
    double? kcalPer100g,
    double? proteinPer100g,
    double? carbsPer100g,
    double? fatPer100g,
    double? fiberPer100g,
    String? householdMeasureNote,
    String? source,
    NutritionDataSource? nutritionSource,
    bool? canSaveAsCustomFood,
  }) {
    return DraftMealItem(
      tempId: tempId ?? this.tempId,
      foodId: foodId ?? this.foodId,
      name: name ?? this.name,
      brand: brand ?? this.brand,
      barcode: barcode ?? this.barcode,
      grams: grams ?? this.grams,
      kcalPer100g: kcalPer100g ?? this.kcalPer100g,
      proteinPer100g: proteinPer100g ?? this.proteinPer100g,
      carbsPer100g: carbsPer100g ?? this.carbsPer100g,
      fatPer100g: fatPer100g ?? this.fatPer100g,
      fiberPer100g: fiberPer100g ?? this.fiberPer100g,
      householdMeasureNote: householdMeasureNote ?? this.householdMeasureNote,
      source: source ?? this.source,
      nutritionSource: nutritionSource ?? this.nutritionSource,
      canSaveAsCustomFood: canSaveAsCustomFood ?? this.canSaveAsCustomFood,
    );
  }

  factory DraftMealItem.fromFoodItem(
    FoodItem food, {
    required String tempId,
    double? grams,
    String source = 'manual',
    bool canSaveAsCustomFood = false,
  }) {
    return DraftMealItem(
      tempId: tempId,
      foodId: food.id,
      name: food.displayName,
      brand: food.brand,
      barcode: food.barcode,
      grams: grams ?? food.defaultServingG,
      kcalPer100g: food.kcalPer100g,
      proteinPer100g: food.proteinPer100g,
      carbsPer100g: food.carbsPer100g,
      fatPer100g: food.fatPer100g,
      fiberPer100g: food.fiberPer100g,
      householdMeasureNote: food.defaultServingLabel,
      source: source,
      nutritionSource: NutritionDataSource.fromFoodSource(food.source),
      canSaveAsCustomFood: canSaveAsCustomFood,
    );
  }
}

/// Result returned by Gemini audio, dish vision, or text fallback parsing.
class AiMealParseResult {
  final String? verbatimTranscript;
  final MealType suggestedMealType;
  final List<DraftMealItem> items;
  final String? confidenceNote;

  const AiMealParseResult({
    this.verbatimTranscript,
    required this.suggestedMealType,
    required this.items,
    this.confidenceNote,
  });
}

/// Structured OCR extraction of a packaged product's nutrition facts label per 100g.
class NutritionLabelOcrResult {
  final String name;
  final String? brand;
  final String category;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final double servingG;
  final String? servingLabel;

  const NutritionLabelOcrResult({
    required this.name,
    this.brand,
    this.category = 'Embalados',
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.servingG = 100,
    this.servingLabel,
  });
}
