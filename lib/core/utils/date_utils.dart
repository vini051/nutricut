import 'package:intl/intl.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

/// Date formatting, partition keys (YYYY-MM), and meal period time heuristics.
class AppDateUtils {
  AppDateUtils._();

  static DateTime dateOnly(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

  static String toIsoDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String toYearMonth(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    return '$y-$m';
  }

  static String yearMonthFromIsoDate(String isoDate) {
    if (isoDate.length >= 7) {
      return isoDate.substring(0, 7);
    }
    return toYearMonth(DateTime.now());
  }

  static DateTime fromIsoDate(String isoDate) {
    final parts = isoDate.split('-');
    if (parts.length == 3) {
      return DateTime(
        int.parse(parts[0]),
        int.parse(parts[1]),
        int.parse(parts[2]),
      );
    }
    return dateOnly(DateTime.now());
  }

  static bool isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String friendlyDateLabel(DateTime date, {DateTime? now}) {
    final ref = dateOnly(now ?? DateTime.now());
    final target = dateOnly(date);
    final diff = target.difference(ref).inDays;
    if (diff == 0) return 'Hoje';
    if (diff == -1) return 'Ontem';
    if (diff == 1) return 'Amanhã';
    final formatted = DateFormat('EEE, d MMM', 'pt_BR').format(target);
    return formatted[0].toUpperCase() + formatted.substring(1);
  }

  static String fullDateSubtitle(DateTime date) {
    final formatted = DateFormat("d 'de' MMMM 'de' y", 'pt_BR').format(date);
    return formatted;
  }

  /// Suggests the most likely meal period based on local wall-clock hour.
  static MealType suggestMealTypeForTime([DateTime? dateTime]) {
    final hour = (dateTime ?? DateTime.now()).hour;
    if (hour >= 5 && hour < 11) return MealType.breakfast;
    if (hour >= 11 && hour < 15) return MealType.lunch;
    if (hour >= 15 && hour < 18) return MealType.snack;
    if (hour >= 18 && hour < 22) return MealType.dinner;
    return MealType.supper;
  }
}
