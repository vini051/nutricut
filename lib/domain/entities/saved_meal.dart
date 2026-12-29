import 'dart:convert';
import 'package:nutricut/domain/entities/meal_type.dart';

/// A single ingredient/item inside a reusable "Prato Favorito" (SavedMeal).
class SavedMealItem {
  final String? foodId;
  final String foodName;
  final double grams;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;

  const SavedMealItem({
    this.foodId,
    required this.foodName,
    required this.grams,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
  });

  double _scale(double per100g) {
    if (!per100g.isFinite || !grams.isFinite || per100g <= 0 || grams <= 0) {
      return 0.0;
    }
    final v = (per100g * grams) / 100.0;
    return v.isFinite && v >= 0 ? v : 0.0;
  }

  double get kcal => _scale(kcalPer100g);
  double get protein => _scale(proteinPer100g);
  double get carbs => _scale(carbsPer100g);
  double get fat => _scale(fatPer100g);
  double get fiber => _scale(fiberPer100g);

  Map<String, dynamic> toJson() => {
        'food_id': foodId,
        'food_name': foodName,
        'grams': grams,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        'fiber_100g': fiberPer100g,
      };

  factory SavedMealItem.fromJson(Map<String, dynamic> json) => SavedMealItem(
        foodId: json['food_id'] as String?,
        foodName: json['food_name'] as String,
        grams: (json['grams'] as num).toDouble(),
        kcalPer100g: (json['kcal_100g'] as num).toDouble(),
        proteinPer100g: (json['protein_100g'] as num).toDouble(),
        carbsPer100g: (json['carbs_100g'] as num).toDouble(),
        fatPer100g: (json['fat_100g'] as num).toDouble(),
        fiberPer100g: ((json['fiber_100g'] as num?) ?? 0).toDouble(),
      );
}

/// Reusable 1-tap "Prato Favorito" synced inside `/data/custom_foods.json`.
class SavedMeal {
  final String id; // UUID v4
  final String name;
  final MealType defaultMealType;
  final List<SavedMealItem> items;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? syncedAt;

  const SavedMeal({
    required this.id,
    required this.name,
    required this.defaultMealType,
    required this.items,
    required this.updatedAt,
    this.deletedAt,
    this.syncedAt,
  });

  bool get isDeleted => deletedAt != null;

  double get totalKcal => items.fold(0, (sum, i) => sum + i.kcal);
  double get totalProtein => items.fold(0, (sum, i) => sum + i.protein);
  double get totalCarbs => items.fold(0, (sum, i) => sum + i.carbs);
  double get totalFat => items.fold(0, (sum, i) => sum + i.fat);

  SavedMeal copyWith({
    String? id,
    String? name,
    MealType? defaultMealType,
    List<SavedMealItem>? items,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    DateTime? syncedAt,
    bool clearSyncedAt = false,
  }) {
    return SavedMeal(
      id: id ?? this.id,
      name: name ?? this.name,
      defaultMealType: defaultMealType ?? this.defaultMealType,
      items: items ?? this.items,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      syncedAt: clearSyncedAt ? null : (syncedAt ?? this.syncedAt),
    );
  }

  Map<String, dynamic> toDbMap() => {
        'id': id,
        'name': name,
        'default_meal_type': defaultMealType.key,
        'items_json': jsonEncode(items.map((e) => e.toJson()).toList()),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        'synced_at': syncedAt?.toUtc().toIso8601String(),
      };

  factory SavedMeal.fromDbMap(Map<String, dynamic> map) {
    final rawJson = (map['items_json'] as String?) ?? '[]';
    final decoded = jsonDecode(rawJson) as List<dynamic>;
    return SavedMeal(
      id: map['id'] as String,
      name: (map['name'] as String?) ?? '',
      defaultMealType: MealType.fromKey(map['default_meal_type'] as String?),
      items: decoded
          .map((e) => SavedMealItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      updatedAt: DateTime.tryParse((map['updated_at'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      deletedAt: map['deleted_at'] != null
          ? DateTime.tryParse(map['deleted_at'] as String)
          : null,
      syncedAt: map['synced_at'] != null
          ? DateTime.tryParse(map['synced_at'] as String)
          : null,
    );
  }

  Map<String, dynamic> toSyncJson() => {
        'id': id,
        'name': name,
        'default_meal_type': defaultMealType.key,
        'items': items.map((e) => e.toJson()).toList(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (deletedAt != null) 'deleted_at': deletedAt!.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toMinimalTombstoneJson() => {
        'id': id,
        'deleted_at': (deletedAt ?? updatedAt).toUtc().toIso8601String(),
      };

  factory SavedMeal.fromMinimalTombstoneJson(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final deletedAt = DateTime.tryParse((json['deleted_at'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return SavedMeal(
      id: json['id'] as String,
      name: '',
      defaultMealType: MealType.lunch,
      items: const [],
      updatedAt: deletedAt.toUtc(),
      deletedAt: deletedAt.toUtc(),
      syncedAt: (syncedAt ?? deletedAt).toUtc(),
    );
  }

  factory SavedMeal.fromSyncJson(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final rawItems = (json['items'] as List<dynamic>? ?? []);
    final updatedAt = DateTime.tryParse((json['updated_at'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return SavedMeal(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? '',
      defaultMealType: MealType.fromKey(json['default_meal_type'] as String?),
      items: rawItems
          .map((e) => SavedMealItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      updatedAt: updatedAt,
      deletedAt: json['deleted_at'] != null
          ? DateTime.tryParse(json['deleted_at'] as String)
          : null,
      syncedAt: (syncedAt ?? updatedAt).toUtc(),
    );
  }
}
