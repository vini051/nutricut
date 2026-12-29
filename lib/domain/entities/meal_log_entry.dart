import 'package:nutricut/domain/entities/meal_type.dart';

/// A single confirmed food log entry stored in SQLite and synced to `/logs/YYYY-MM.json`.
/// Stores both per-100g nutrition snapshots and portion grams so historical logs remain
/// deterministic and editable offline without recalculating external references.
class MealLogEntry {
  final String id; // UUID v4
  final String date; // YYYY-MM-DD
  final MealType mealType;
  final String? foodId;
  final String foodName;
  final double grams;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final String source; // manual, audio_ai, vision_ai, barcode, favorite
  final String? notes;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt; // Soft-delete tombstone for cross-device GitHub merge
  final DateTime? syncedAt; // Local sync watermark (null => never pushed to GitHub)

  const MealLogEntry({
    required this.id,
    required this.date,
    required this.mealType,
    this.foodId,
    required this.foodName,
    required this.grams,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.source = 'manual',
    this.notes,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.syncedAt,
  });

  bool get isDeleted => deletedAt != null;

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

  String get yearMonth => date.length >= 7 ? date.substring(0, 7) : date;

  MealLogEntry copyWith({
    String? id,
    String? date,
    MealType? mealType,
    String? foodId,
    bool clearFoodId = false,
    String? foodName,
    double? grams,
    double? kcalPer100g,
    double? proteinPer100g,
    double? carbsPer100g,
    double? fatPer100g,
    double? fiberPer100g,
    String? source,
    String? notes,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    DateTime? syncedAt,
    bool clearSyncedAt = false,
  }) {
    return MealLogEntry(
      id: id ?? this.id,
      date: date ?? this.date,
      mealType: mealType ?? this.mealType,
      foodId: clearFoodId ? null : (foodId ?? this.foodId),
      foodName: foodName ?? this.foodName,
      grams: grams ?? this.grams,
      kcalPer100g: kcalPer100g ?? this.kcalPer100g,
      proteinPer100g: proteinPer100g ?? this.proteinPer100g,
      carbsPer100g: carbsPer100g ?? this.carbsPer100g,
      fatPer100g: fatPer100g ?? this.fatPer100g,
      fiberPer100g: fiberPer100g ?? this.fiberPer100g,
      source: source ?? this.source,
      notes: notes ?? this.notes,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      syncedAt: clearSyncedAt ? null : (syncedAt ?? this.syncedAt),
    );
  }

  Map<String, dynamic> toDbMap() => {
        'id': id,
        'date': date,
        'year_month': yearMonth,
        'meal_type': mealType.key,
        'food_id': foodId,
        'food_name': foodName,
        'grams': grams,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        'fiber_100g': fiberPer100g,
        'source': source,
        'notes': notes,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        'synced_at': syncedAt?.toUtc().toIso8601String(),
      };

  factory MealLogEntry.fromDbMap(Map<String, dynamic> map) => MealLogEntry(
        id: map['id'] as String,
        date: (map['date'] as String?) ?? '1970-01-01',
        mealType: MealType.fromKey(map['meal_type'] as String?),
        foodId: map['food_id'] as String?,
        foodName: (map['food_name'] as String?) ?? '',
        grams: ((map['grams'] as num?) ?? 0).toDouble(),
        kcalPer100g: ((map['kcal_100g'] as num?) ?? 0).toDouble(),
        proteinPer100g: ((map['protein_100g'] as num?) ?? 0).toDouble(),
        carbsPer100g: ((map['carbs_100g'] as num?) ?? 0).toDouble(),
        fatPer100g: ((map['fat_100g'] as num?) ?? 0).toDouble(),
        fiberPer100g: ((map['fiber_100g'] as num?) ?? 0).toDouble(),
        source: (map['source'] as String?) ?? 'manual',
        notes: map['notes'] as String?,
        createdAt: DateTime.tryParse((map['created_at'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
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
        'date': date,
        'meal_type': mealType.key,
        'food_id': foodId,
        'food_name': foodName,
        'grams': grams,
        'kcal_100g': kcalPer100g,
        'protein_100g': proteinPer100g,
        'carbs_100g': carbsPer100g,
        'fat_100g': fatPer100g,
        'fiber_100g': fiberPer100g,
        'source': source,
        'notes': notes,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        if (deletedAt != null) 'deleted_at': deletedAt!.toUtc().toIso8601String(),
      };

  Map<String, dynamic> toMinimalTombstoneJson() => {
        'id': id,
        'deleted_at': (deletedAt ?? updatedAt).toUtc().toIso8601String(),
      };

  factory MealLogEntry.fromMinimalTombstoneJson(
    Map<String, dynamic> json, {
    required String yearMonth,
    DateTime? syncedAt,
  }) {
    final deletedAt = DateTime.tryParse((json['deleted_at'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return MealLogEntry(
      id: json['id'] as String,
      date: '$yearMonth-01',
      mealType: MealType.snack,
      foodName: '',
      grams: 0,
      kcalPer100g: 0,
      proteinPer100g: 0,
      carbsPer100g: 0,
      fatPer100g: 0,
      createdAt: deletedAt.toUtc(),
      updatedAt: deletedAt.toUtc(),
      deletedAt: deletedAt.toUtc(),
      syncedAt: (syncedAt ?? deletedAt).toUtc(),
    );
  }

  factory MealLogEntry.fromSyncJson(
    Map<String, dynamic> json, {
    DateTime? syncedAt,
  }) {
    final parsed = MealLogEntry.fromDbMap(json);
    return parsed.copyWith(
      syncedAt: (syncedAt ?? parsed.updatedAt).toUtc(),
    );
  }
}

/// Aggregated macro totals for a day or a single meal section.
class MacroTotals {
  final double kcal;
  final double protein;
  final double carbs;
  final double fat;
  final double fiber;

  const MacroTotals({
    this.kcal = 0,
    this.protein = 0,
    this.carbs = 0,
    this.fat = 0,
    this.fiber = 0,
  });

  factory MacroTotals.fromEntries(Iterable<MealLogEntry> entries) {
    double k = 0, p = 0, c = 0, f = 0, fib = 0;
    for (final e in entries) {
      if (e.isDeleted) continue;
      k += e.kcal;
      p += e.protein;
      c += e.carbs;
      f += e.fat;
      fib += e.fiber;
    }
    return MacroTotals(kcal: k, protein: p, carbs: c, fat: f, fiber: fib);
  }
}
