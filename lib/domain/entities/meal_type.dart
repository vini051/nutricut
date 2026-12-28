import 'package:material_ui/material_ui.dart';

/// The five standard Brazilian daily meal periods.
enum MealType {
  breakfast('breakfast', 'Café da Manhã', Icons.wb_sunny_outlined),
  lunch('lunch', 'Almoço', Icons.restaurant_outlined),
  snack('snack', 'Lanche', Icons.local_cafe_outlined),
  dinner('dinner', 'Jantar', Icons.nights_stay_outlined),
  supper('supper', 'Ceia', Icons.bedtime_outlined);

  const MealType(this.key, this.label, this.icon);

  final String key;
  final String label;
  final IconData icon;

  static MealType fromKey(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    for (final type in MealType.values) {
      if (type.key == normalized) return type;
    }
    // Portuguese aliases from AI outputs
    if (normalized.contains('cafe') || normalized.contains('café') || normalized.contains('manh')) {
      return MealType.breakfast;
    }
    if (normalized.contains('almo')) return MealType.lunch;
    if (normalized.contains('lanche') || normalized.contains('tarde')) return MealType.snack;
    if (normalized.contains('jantar')) return MealType.dinner;
    if (normalized.contains('ceia') || normalized.contains('noite')) return MealType.supper;
    return MealType.lunch;
  }
}
