double _sanitizeNonNegative(num? value) {
  if (value == null) return 0.0;
  final d = value.toDouble();
  if (!d.isFinite || d < 0) return 0.0;
  return d;
}

double _parseDynamicDouble(dynamic value, {double fallback = 0.0}) {
  if (value is num) return _sanitizeNonNegative(value);
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '.').trim());
    if (parsed != null && parsed.isFinite && parsed >= 0) return parsed;
  }
  return fallback;
}

/// Immutable value object representing a single sub-ingredient inside a
/// materialized recipe stored in `custom_foods`.
class RecipeIngredient {
  final String id;
  final String? foodId;
  final String name;

  /// Canonical nutrition source token:
  /// `TACO`, `CUSTOM`, `OPEN_FOOD_FACTS`, `WEB_SEARCH`, or `AI_ESTIMATE`.
  final String source;

  /// Ingredient mass inside the full recipe pot in grams (`> 0`).
  final double grams;

  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;

  RecipeIngredient({
    required this.id,
    this.foodId,
    required this.name,
    required String source,
    required double grams,
    required double kcalPer100g,
    required double proteinPer100g,
    required double carbsPer100g,
    required double fatPer100g,
    double fiberPer100g = 0.0,
  })  : source = normalizeSource(source),
        grams = _sanitizeNonNegative(grams),
        kcalPer100g = _sanitizeNonNegative(kcalPer100g),
        proteinPer100g = _sanitizeNonNegative(proteinPer100g),
        carbsPer100g = _sanitizeNonNegative(carbsPer100g),
        fatPer100g = _sanitizeNonNegative(fatPer100g),
        fiberPer100g = _sanitizeNonNegative(fiberPer100g);

  static String normalizeSource(String? raw) {
    final norm = (raw ?? '').trim().toUpperCase();
    switch (norm) {
      case 'TACO':
        return 'TACO';
      case 'CUSTOM':
      case 'BASE PESSOAL':
      case 'PERSONALIZADO':
        return 'CUSTOM';
      case 'OPEN_FOOD_FACTS':
      case 'OPENFOODFACTS':
      case 'OFF':
        return 'OPEN_FOOD_FACTS';
      case 'WEB_SEARCH':
      case 'WEB':
      case 'PESQUISA WEB':
        return 'WEB_SEARCH';
      default:
        if (norm.contains('TACO')) return 'TACO';
        if (norm.contains('CUSTOM')) return 'CUSTOM';
        if (norm.contains('OPEN_FOOD') || norm.contains('OPENFOOD')) {
          return 'OPEN_FOOD_FACTS';
        }
        if (norm.contains('WEB') || norm.contains('SEARCH')) {
          return 'WEB_SEARCH';
        }
        return 'AI_ESTIMATE';
    }
  }

  double _scale(double per100g) {
    if (!per100g.isFinite || !grams.isFinite || per100g <= 0 || grams <= 0) {
      return 0.0;
    }
    final v = (per100g * grams) / 100.0;
    return v.isFinite && v >= 0 ? v : 0.0;
  }

  double get totalKcal => _scale(kcalPer100g);
  double get totalProtein => _scale(proteinPer100g);
  double get totalCarbs => _scale(carbsPer100g);
  double get totalFat => _scale(fatPer100g);
  double get totalFiber => _scale(fiberPer100g);

  RecipeIngredient copyWith({
    String? id,
    String? foodId,
    bool clearFoodId = false,
    String? name,
    String? source,
    double? grams,
    double? kcalPer100g,
    double? proteinPer100g,
    double? carbsPer100g,
    double? fatPer100g,
    double? fiberPer100g,
  }) {
    return RecipeIngredient(
      id: id ?? this.id,
      foodId: clearFoodId ? null : (foodId ?? this.foodId),
      name: name ?? this.name,
      source: source ?? this.source,
      grams: grams ?? this.grams,
      kcalPer100g: kcalPer100g ?? this.kcalPer100g,
      proteinPer100g: proteinPer100g ?? this.proteinPer100g,
      carbsPer100g: carbsPer100g ?? this.carbsPer100g,
      fatPer100g: fatPer100g ?? this.fatPer100g,
      fiberPer100g: fiberPer100g ?? this.fiberPer100g,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        if (foodId != null && foodId!.isNotEmpty) 'food_id': foodId,
        'name': name,
        'source': source,
        'grams': grams,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        if (fiberPer100g > 0) 'fiber_100g': fiberPer100g,
      };

  factory RecipeIngredient.fromJson(Map<String, dynamic> json) {
    final rawId = (json['id'] as String?)?.trim() ?? '';
    final rawFoodId = (json['food_id'] as String?)?.trim();
    return RecipeIngredient(
      id: rawId.isEmpty ? 'ing_${json['name'] ?? ''}' : rawId,
      foodId: (rawFoodId != null && rawFoodId.isNotEmpty) ? rawFoodId : null,
      name: ((json['name'] as String?) ?? '').trim(),
      source: (json['source'] as String?) ?? 'AI_ESTIMATE',
      grams: _parseDynamicDouble(json['grams']),
      kcalPer100g: _parseDynamicDouble(
        json['kcal_100g'] ?? json['kcal_per_100g'],
      ),
      proteinPer100g: _parseDynamicDouble(
        json['protein_100g'] ?? json['protein_per_100g'],
      ),
      carbsPer100g: _parseDynamicDouble(
        json['carbs_100g'] ?? json['carbs_per_100g'],
      ),
      fatPer100g: _parseDynamicDouble(
        json['fat_100g'] ?? json['fat_per_100g'],
      ),
      fiberPer100g: _parseDynamicDouble(
        json['fiber_100g'] ?? json['fiber_per_100g'],
      ),
    );
  }
}
