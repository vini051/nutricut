import 'package:flutter_test/flutter_test.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/user_settings.dart';

void main() {
  group('UserSettings cutting goals math', () {
    test('default 2180 kcal and 30/45/25% yields accurate macro grams', () {
      final settings = UserSettings.defaults();
      expect(settings.dailyKcalGoal, 2180);
      expect(settings.proteinPct, 30);
      expect(settings.carbsPct, 45);
      expect(settings.fatPct, 25);
      expect(settings.macroPctSum, 100);

      // 2180 * 0.30 / 4 = 163.5g protein
      expect(settings.proteinGoalGrams, closeTo(163.5, 0.01));
      // 2180 * 0.45 / 4 = 245.25g carbs
      expect(settings.carbsGoalGrams, closeTo(245.25, 0.01));
      // 2180 * 0.25 / 9 = 60.56g fat
      expect(settings.fatGoalGrams, closeTo(60.56, 0.02));
    });

    test('settings sync JSON never leaks secret fields', () {
      final json = UserSettings.defaults().toSyncJson();
      expect(json.containsKey('gemini_api_key'), isFalse);
      expect(json.containsKey('github_pat'), isFalse);
      expect(json['daily_kcal_goal'], 2180);
    });
  });

  group('TextNormalizer accent-insensitive Portuguese search', () {
    test('strips diacritics and normalizes whitespace', () {
      expect(TextNormalizer.normalize('Feijão Carioca'), 'feijao carioca');
      expect(TextNormalizer.normalize('Açaí na tigela'), 'acai na tigela');
      expect(TextNormalizer.normalize('Pão francês   quente'), 'pao frances quente');
      expect(TextNormalizer.normalize('Maçã Fuji'), 'maca fuji');
    });
  });

  group('MacroTotals and MealLogEntry portion scaling', () {
    test('scales macros accurately from per-100g values and skips tombstones', () {
      final now = DateTime.utc(2026, 12, 28, 12, 0);
      final chicken = MealLogEntry(
        id: '1',
        date: '2026-12-28',
        mealType: MealType.lunch,
        foodName: 'Peito de frango grelhado',
        grams: 150,
        kcalPer100g: 159,
        proteinPer100g: 32,
        carbsPer100g: 0,
        fatPer100g: 2.5,
        createdAt: now,
        updatedAt: now,
      );
      final deletedRice = MealLogEntry(
        id: '2',
        date: '2026-12-28',
        mealType: MealType.lunch,
        foodName: 'Arroz branco',
        grams: 100,
        kcalPer100g: 128,
        proteinPer100g: 2.5,
        carbsPer100g: 28.1,
        fatPer100g: 0.2,
        createdAt: now,
        updatedAt: now,
        deletedAt: now,
      );

      expect(chicken.kcal, closeTo(238.5, 0.01));
      expect(chicken.protein, closeTo(48.0, 0.01));

      final totals = MacroTotals.fromEntries([chicken, deletedRice]);
      expect(totals.kcal, closeTo(238.5, 0.01));
      expect(totals.protein, closeTo(48.0, 0.01));
      expect(totals.carbs, 0.0);
    });
  });

  group('AppDateUtils meal time suggestions', () {
    test('maps time of day to appropriate meal period', () {
      expect(
        AppDateUtils.suggestMealTypeForTime(DateTime(2026, 12, 28, 8, 30)),
        MealType.breakfast,
      );
      expect(
        AppDateUtils.suggestMealTypeForTime(DateTime(2026, 12, 28, 12, 45)),
        MealType.lunch,
      );
      expect(
        AppDateUtils.suggestMealTypeForTime(DateTime(2026, 12, 28, 16, 15)),
        MealType.snack,
      );
      expect(
        AppDateUtils.suggestMealTypeForTime(DateTime(2026, 12, 28, 20, 0)),
        MealType.dinner,
      );
      expect(
        AppDateUtils.suggestMealTypeForTime(DateTime(2026, 12, 28, 23, 10)),
        MealType.supper,
      );
    });
  });
}
