import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';

/// Materialized nutritional calculation result for a recipe at a specific
/// cooked/ready [yieldG] weight.
class RecipeNutritionSummary {
  final double rawTotalGrams;
  final double yieldG;
  final double totalKcal;
  final double totalProtein;
  final double totalCarbs;
  final double totalFat;
  final double totalFiber;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final bool isValid;

  /// Non-blocking physical sanity alert: pure lipid oil is ~900 kcal/100g, so
  /// any density > 900 kcal/100g signals an implausibly low [yieldG] or typo.
  final bool isDensityPhysicallySuspicious;

  const RecipeNutritionSummary({
    required this.rawTotalGrams,
    required this.yieldG,
    required this.totalKcal,
    required this.totalProtein,
    required this.totalCarbs,
    required this.totalFat,
    required this.totalFiber,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    required this.fiberPer100g,
    required this.isValid,
    required this.isDensityPhysicallySuspicious,
  });

  static const RecipeNutritionSummary empty = RecipeNutritionSummary(
    rawTotalGrams: 0,
    yieldG: 0,
    totalKcal: 0,
    totalProtein: 0,
    totalCarbs: 0,
    totalFat: 0,
    totalFiber: 0,
    kcalPer100g: 0,
    proteinPer100g: 0,
    carbsPer100g: 0,
    fatPer100g: 0,
    fiberPer100g: 0,
    isValid: false,
    isDensityPhysicallySuspicious: false,
  );

  /// Calculates absolute macros for a served portion of [portionGrams].
  MacroTotals macrosForPortion(double portionGrams) {
    if (!isValid || !portionGrams.isFinite || portionGrams <= 0) {
      return const MacroTotals();
    }
    double scale(double per100g) {
      final v = (per100g * portionGrams) / 100.0;
      return v.isFinite && v >= 0 ? v : 0.0;
    }

    return MacroTotals(
      kcal: scale(kcalPer100g),
      protein: scale(proteinPer100g),
      carbs: scale(carbsPer100g),
      fat: scale(fatPer100g),
      fiber: scale(fiberPer100g),
    );
  }
}

/// Pure, deterministic Dart engine for materializing a recipe's per-100g
/// nutritional density from its raw/prepared ingredients and final ready yield.
class RecipeNutritionCalculator {
  RecipeNutritionCalculator._();

  static const double suspiciousKcalPer100gThreshold = 900.0;

  static double _safeNonNeg(double value) {
    if (!value.isFinite || value < 0) return 0.0;
    return value;
  }

  static double _round1(double value) {
    final safe = _safeNonNeg(value);
    return (safe * 10.0).round() / 10.0;
  }

  static double _round2(double value) {
    final safe = _safeNonNeg(value);
    return (safe * 100.0).round() / 100.0;
  }

  /// Computes total raw mass, full-pot absolute nutrients, and materialized
  /// per-100g density (`(total / yieldG) * 100`), defensively shielded against
  /// `yieldG <= 0`, division by zero, `NaN`, and `Infinity`.
  static RecipeNutritionSummary calculate({
    required List<RecipeIngredient> ingredients,
    required double yieldG,
  }) {
    var rawTotalGrams = 0.0;
    var totalKcal = 0.0;
    var totalProtein = 0.0;
    var totalCarbs = 0.0;
    var totalFat = 0.0;
    var totalFiber = 0.0;
    var validIngredientCount = 0;

    for (final ing in ingredients) {
      final g = _safeNonNeg(ing.grams);
      if (g <= 0) continue;
      validIngredientCount++;
      rawTotalGrams += g;
      totalKcal += _safeNonNeg(ing.totalKcal);
      totalProtein += _safeNonNeg(ing.totalProtein);
      totalCarbs += _safeNonNeg(ing.totalCarbs);
      totalFat += _safeNonNeg(ing.totalFat);
      totalFiber += _safeNonNeg(ing.totalFiber);
    }

    final safeYield = (yieldG.isFinite && yieldG > 0) ? yieldG : 0.0;
    final hasValidDensity = validIngredientCount > 0 && safeYield > 0;

    double per100(double total) {
      if (!hasValidDensity) return 0.0;
      final v = (total / safeYield) * 100.0;
      if (!v.isFinite || v < 0) return 0.0;
      return v;
    }

    final rawKcalPer100g = per100(totalKcal);
    final kcalPer100g = _round1(rawKcalPer100g);
    final proteinPer100g = _round2(per100(totalProtein));
    final carbsPer100g = _round2(per100(totalCarbs));
    final fatPer100g = _round2(per100(totalFat));
    final fiberPer100g = _round2(per100(totalFiber));

    return RecipeNutritionSummary(
      rawTotalGrams: _round1(rawTotalGrams),
      yieldG: safeYield,
      totalKcal: _round1(totalKcal),
      totalProtein: _round2(totalProtein),
      totalCarbs: _round2(totalCarbs),
      totalFat: _round2(totalFat),
      totalFiber: _round2(totalFiber),
      kcalPer100g: kcalPer100g,
      proteinPer100g: proteinPer100g,
      carbsPer100g: carbsPer100g,
      fatPer100g: fatPer100g,
      fiberPer100g: fiberPer100g,
      isValid: hasValidDensity,
      isDensityPhysicallySuspicious:
          hasValidDensity && rawKcalPer100g > suspiciousKcalPer100gThreshold,
    );
  }
}
