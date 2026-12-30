import 'dart:convert';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';

enum FoodSource {
  taco('taco', 'TACO'),
  custom('custom', 'Personalizado'),
  openFoodFacts('openfoodfacts', 'Open Food Facts'),
  ai('ai', 'IA Gemini');

  const FoodSource(this.key, this.label);
  final String key;
  final String label;

  static FoodSource fromKey(String? value) {
    return FoodSource.values.firstWhere(
      (e) => e.key == value,
      orElse: () => FoodSource.custom,
    );
  }
}

/// Represents a nutritional food definition normalized per 100g/100ml.
/// Recipes are materialized directly as enriched `FoodItem` records in
/// `custom_foods` with non-empty [recipeIngredients] and positive [recipeYieldG].
class FoodItem {
  final String id;
  final String name;
  final String? brand;
  final String category;
  final String? barcode;
  final FoodSource source;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final double defaultServingG;
  final String? defaultServingLabel;
  final String? aliases;
  final double? recipeYieldG;
  final List<RecipeIngredient>? recipeIngredients;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? syncedAt;

  const FoodItem({
    required this.id,
    required this.name,
    this.brand,
    required this.category,
    this.barcode,
    required this.source,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.defaultServingG = 100,
    this.defaultServingLabel,
    this.aliases,
    this.recipeYieldG,
    this.recipeIngredients,
    required this.updatedAt,
    this.deletedAt,
    this.syncedAt,
  });

  bool get isDeleted => deletedAt != null;
  bool get isCustomSyncable => source != FoodSource.taco;
  bool get isRecipe =>
      recipeIngredients != null &&
      recipeIngredients!.isNotEmpty &&
      (recipeYieldG ?? 0) > 0;

  String get displayName =>
      (brand != null && brand!.trim().isNotEmpty) ? '$name ($brand)' : name;

  String get normalizedSearchIndex => TextNormalizer.normalize(
        [name, brand ?? '', category, aliases ?? '', barcode ?? ''].join(' '),
      );

  double _scale(double per100g, double grams) {
    if (!per100g.isFinite || !grams.isFinite || per100g <= 0 || grams <= 0) {
      return 0.0;
    }
    final v = (per100g * grams) / 100.0;
    return v.isFinite && v >= 0 ? v : 0.0;
  }

  double kcalForGrams(double grams) => _scale(kcalPer100g, grams);
  double proteinForGrams(double grams) => _scale(proteinPer100g, grams);
  double carbsForGrams(double grams) => _scale(carbsPer100g, grams);
  double fatForGrams(double grams) => _scale(fatPer100g, grams);
  double fiberForGrams(double grams) => _scale(fiberPer100g, grams);

  FoodItem copyWith({
    String? id,
    String? name,
    String? brand,
    String? category,
    String? barcode,
    bool clearBarcode = false,
    FoodSource? source,
    double? kcalPer100g,
    double? proteinPer100g,
    double? carbsPer100g,
    double? fatPer100g,
    double? fiberPer100g,
    double? defaultServingG,
    String? defaultServingLabel,
    String? aliases,
    double? recipeYieldG,
    bool clearRecipeYieldG = false,
    List<RecipeIngredient>? recipeIngredients,
    bool clearRecipeIngredients = false,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    DateTime? syncedAt,
    bool clearSyncedAt = false,
  }) {
    return FoodItem(
      id: id ?? this.id,
      name: name ?? this.name,
      brand: brand ?? this.brand,
      category: category ?? this.category,
      barcode: clearBarcode ? null : (barcode ?? this.barcode),
      source: source ?? this.source,
      kcalPer100g: kcalPer100g ?? this.kcalPer100g,
      proteinPer100g: proteinPer100g ?? this.proteinPer100g,
      carbsPer100g: carbsPer100g ?? this.carbsPer100g,
      fatPer100g: fatPer100g ?? this.fatPer100g,
      fiberPer100g: fiberPer100g ?? this.fiberPer100g,
      defaultServingG: defaultServingG ?? this.defaultServingG,
      defaultServingLabel: defaultServingLabel ?? this.defaultServingLabel,
      aliases: aliases ?? this.aliases,
      recipeYieldG: clearRecipeYieldG
          ? null
          : (recipeYieldG ?? this.recipeYieldG),
      recipeIngredients: clearRecipeIngredients
          ? null
          : (recipeIngredients ?? this.recipeIngredients),
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      syncedAt: clearSyncedAt ? null : (syncedAt ?? this.syncedAt),
    );
  }

  static double? _parseNullablePositiveDouble(dynamic raw) {
    if (raw == null) return null;
    double? parsed;
    if (raw is num) {
      parsed = raw.toDouble();
    } else if (raw is String) {
      parsed = double.tryParse(raw.replaceAll(',', '.').trim());
    }
    if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
    return parsed;
  }

  static List<RecipeIngredient>? _parseRecipeIngredients(dynamic raw) {
    if (raw == null) return null;
    List<dynamic>? list;
    if (raw is List) {
      list = raw;
    } else if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) list = decoded;
      } catch (_) {
        return null;
      }
    }
    if (list == null || list.isEmpty) return null;
    final items = <RecipeIngredient>[];
    for (final entry in list) {
      if (entry is Map<String, dynamic>) {
        final ing = RecipeIngredient.fromJson(entry);
        if (ing.name.isNotEmpty && ing.grams > 0) {
          items.add(ing);
        }
      } else if (entry is Map) {
        final ing = RecipeIngredient.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (ing.name.isNotEmpty && ing.grams > 0) {
          items.add(ing);
        }
      }
    }
    return items.isEmpty ? null : List.unmodifiable(items);
  }

  Map<String, dynamic> toDbMap() => {
        'id': id,
        'name': name,
        'brand': brand,
        'category': category,
        'barcode': barcode,
        'source': source.key,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        'fiber_100g': fiberPer100g,
        'default_serving_g': defaultServingG,
        'default_serving_label': defaultServingLabel,
        'aliases': aliases,
        'normalized_search': normalizedSearchIndex,
        'recipe_yield_g': isRecipe ? recipeYieldG : null,
        'recipe_ingredients_json': isRecipe
            ? jsonEncode(
                recipeIngredients!.map((e) => e.toJson()).toList(),
              )
            : null,
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        'synced_at': syncedAt?.toUtc().toIso8601String(),
      };

  factory FoodItem.fromDbMap(Map<String, dynamic> map) => FoodItem(
        id: map['id'] as String,
        name: (map['name'] as String?) ?? '',
        brand: map['brand'] as String?,
        category: (map['category'] as String?) ?? 'Outros',
        barcode: map['barcode'] as String?,
        source: FoodSource.fromKey(map['source'] as String?),
        kcalPer100g: ((map['kcal_100g'] as num?) ?? 0).toDouble(),
        proteinPer100g: ((map['protein_100g'] as num?) ?? 0).toDouble(),
        carbsPer100g: ((map['carbs_100g'] as num?) ?? 0).toDouble(),
        fatPer100g: ((map['fat_100g'] as num?) ?? 0).toDouble(),
        fiberPer100g: ((map['fiber_100g'] as num?) ?? 0).toDouble(),
        defaultServingG: ((map['default_serving_g'] as num?) ?? 100).toDouble(),
        defaultServingLabel: map['default_serving_label'] as String?,
        aliases: map['aliases'] as String?,
        recipeYieldG: _parseNullablePositiveDouble(map['recipe_yield_g']),
        recipeIngredients: _parseRecipeIngredients(
          map['recipe_ingredients'] ?? map['recipe_ingredients_json'],
        ),
        updatedAt: DateTime.tryParse((map['updated_at'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        deletedAt: map['deleted_at'] != null
            ? DateTime.tryParse(map['deleted_at'] as String)
            : null,
        syncedAt: map['synced_at'] != null
            ? DateTime.tryParse(map['synced_at'] as String)
            : null,
      );

  Map<String, dynamic> toSyncJson() => {
        'id': id,
        'name': name,
        'brand': brand,
        'category': category,
        'barcode': barcode,
        'source': source.key,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        'fiber_100g': fiberPer100g,
        'default_serving_g': defaultServingG,
        'default_serving_label': defaultServingLabel,
        'aliases': aliases,
        if (isRecipe) 'recipe_yield_g': recipeYieldG,
        if (isRecipe)
          'recipe_ingredients':
              recipeIngredients!.map((e) => e.toJson()).toList(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (deletedAt != null) 'deleted_at': deletedAt!.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toMinimalTombstoneJson() => {
        'id': id,
        'deleted_at': (deletedAt ?? updatedAt).toUtc().toIso8601String(),
      };

  factory FoodItem.fromMinimalTombstoneJson(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final deletedAt = DateTime.tryParse((json['deleted_at'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return FoodItem(
      id: json['id'] as String,
      name: '',
      category: 'Meus Alimentos',
      source: FoodSource.custom,
      kcalPer100g: 0,
      proteinPer100g: 0,
      carbsPer100g: 0,
      fatPer100g: 0,
      updatedAt: deletedAt.toUtc(),
      deletedAt: deletedAt.toUtc(),
      syncedAt: (syncedAt ?? deletedAt).toUtc(),
    );
  }

  factory FoodItem.fromSyncJson(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final parsed = FoodItem.fromDbMap(json);
    return parsed.copyWith(
      syncedAt: (syncedAt ?? parsed.updatedAt).toUtc(),
    );
  }

  factory FoodItem.fromTacoAssetJson(Map<String, dynamic> json) => FoodItem(
        id: json['id'] as String,
        name: json['name'] as String,
        category: (json['category'] as String?) ?? 'TACO',
        source: FoodSource.taco,
        kcalPer100g: (json['kcal'] as num).toDouble(),
        proteinPer100g: (json['protein'] as num).toDouble(),
        carbsPer100g: (json['carbs'] as num).toDouble(),
        fatPer100g: (json['fat'] as num).toDouble(),
        fiberPer100g: ((json['fiber'] as num?) ?? 0).toDouble(),
        defaultServingG: ((json['default_serving_g'] as num?) ?? 100).toDouble(),
        defaultServingLabel: json['default_serving_label'] as String?,
        aliases: json['aliases'] as String?,
        updatedAt: DateTime.utc(2026, 1, 1),
      );
}
