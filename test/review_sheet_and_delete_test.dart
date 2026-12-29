import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

void main() {
  DraftMealItem sampleChicken({double grams = 100}) => DraftMealItem(
        tempId: 'item-1',
        name: 'Peito de frango grelhado',
        grams: grams,
        kcalPer100g: 160,
        proteinPer100g: 32,
        carbsPer100g: 0,
        fatPer100g: 2.5,
        source: 'audio_ai',
        canSaveAsCustomFood: true,
      );

  testWidgets('fast-add buttons update focused grams TextField immediately in sync with macros', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: ReviewItemsSheet(
            initialItems: [sampleChicken(grams: 100)],
            initialMealType: MealType.lunch,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fieldFinder = find.byKey(const Key('review_grams_field_item-1'));
    expect(fieldFinder, findsOneWidget);

    // Focus the grams TextField (cursor blinking in edit mode)
    await tester.tap(fieldFinder);
    await tester.pump();
    final focusedField = tester.widget<TextField>(fieldFinder);
    expect(focusedField.focusNode?.hasFocus, isTrue);
    expect(focusedField.controller?.text, '100');

    // Tap +50g while field is focused -> text MUST update immediately to 150
    await tester.tap(find.text('+50g'));
    await tester.pump();
    expect(focusedField.controller?.text, '150');
    expect(find.textContaining('240 kcal'), findsWidgets);

    // Tap +10g while still focused -> 160
    await tester.tap(find.text('+10g'));
    await tester.pump();
    expect(focusedField.controller?.text, '160');

    // Tap -10g while still focused -> 150
    await tester.tap(find.text('-10g'));
    await tester.pump();
    expect(focusedField.controller?.text, '150');
  });

  testWidgets('save custom foods switch has explicit high-contrast inactive styling in dark mode', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: ReviewItemsSheet(
            initialItems: [sampleChicken(grams: 100)],
            initialMealType: MealType.lunch,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchFinder = find.byKey(const Key('review_save_custom_foods_switch'));
    expect(switchFinder, findsOneWidget);
    final switchWidget = tester.widget<Switch>(switchFinder);
    expect(switchWidget.value, isFalse);
    expect(switchWidget.inactiveThumbColor, const Color(0xFF9CA3AF));
    expect(switchWidget.inactiveTrackColor, const Color(0xFF2A2F3A));
    expect(
      switchWidget.trackOutlineColor?.resolve(<WidgetState>{}),
      const Color(0xFF4B5563),
    );
  });

  testWidgets('editing existing entry allows reducing to 0g and confirms as logical delete', (tester) async {
    ReviewConfirmResult? result;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  result = await ReviewItemsSheet.show(
                    context,
                    items: [sampleChicken(grams: 10)],
                    mealType: MealType.lunch,
                    isEditingExisting: true,
                    confirmLabel: 'Salvar Alteração',
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();

    // Discreet trash icon must be visible even for a single existing item
    expect(find.byKey(const Key('review_delete_item_item-1')), findsOneWidget);

    // Tap -10g from 10g -> reaches 0g (never forced to 1g!)
    await tester.tap(find.text('-10g'));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.byKey(const Key('review_grams_field_item-1')),
    );
    expect(field.controller?.text, '0');
    expect(find.text('Excluir registro (0g)'), findsOneWidget);

    await tester.tap(find.text('Excluir registro (0g)'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.deleteRequested, isTrue);
    expect(result!.items, isEmpty);
  });

  testWidgets('tapping discreet trash icon in Edit Mode requests immediate deletion', (tester) async {
    ReviewConfirmResult? result;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  result = await ReviewItemsSheet.show(
                    context,
                    items: [sampleChicken(grams: 150)],
                    mealType: MealType.dinner,
                    isEditingExisting: true,
                  );
                },
                child: const Text('Editar'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Editar'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('review_delete_item_item-1')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.deleteRequested, isTrue);
  });

  testWidgets('ReviewItemsSheet renders visual badges for all 5 sources including WEB_SEARCH', (tester) async {
    final items = [
      sampleChicken(grams: 100).copyWith(
        tempId: 'c1',
        name: 'Whey Caseiro',
        nutritionSource: NutritionDataSource.custom,
      ),
      sampleChicken(grams: 100).copyWith(
        tempId: 't1',
        name: 'Arroz Branco',
        nutritionSource: NutritionDataSource.taco,
      ),
      sampleChicken(grams: 100).copyWith(
        tempId: 'o1',
        name: 'YoPRO Morango',
        nutritionSource: NutritionDataSource.openFoodFacts,
      ),
      sampleChicken(grams: 100).copyWith(
        tempId: 'w1',
        name: 'Tacacá Paraense',
        nutritionSource: NutritionDataSource.webSearch,
      ),
      sampleChicken(grams: 100).copyWith(
        tempId: 'a1',
        name: 'Bolo Caseiro',
        nutritionSource: NutritionDataSource.aiEstimate,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: ReviewItemsSheet(
            initialItems: items,
            initialMealType: MealType.snack,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('source_badge_CUSTOM')), findsOneWidget);
    expect(find.text('Base Pessoal'), findsOneWidget);
    expect(find.byKey(const Key('source_badge_TACO')), findsOneWidget);
    expect(find.text('TACO'), findsOneWidget);

    // Scroll down incrementally for items 3, 4 and 5
    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const Key('source_badge_OPEN_FOOD_FACTS')),
      150,
      scrollable: list,
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('source_badge_OPEN_FOOD_FACTS')),
      findsOneWidget,
    );
    expect(find.text('OpenFoodFacts'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('source_badge_WEB_SEARCH')),
      150,
      scrollable: list,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('source_badge_WEB_SEARCH')), findsOneWidget);
    expect(find.text('Pesquisa Web'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('source_badge_AI_ESTIMATE')),
      150,
      scrollable: list,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('source_badge_AI_ESTIMATE')), findsOneWidget);
    expect(find.text('Estimativa IA'), findsOneWidget);
  });

  testWidgets('horizontal meal chips auto-scroll to pre-selected Ceia on open and recenter on manual selection', (tester) async {
    // Narrow mobile viewport (360dp wide) so Jantar/Ceia would overflow right edge without auto-scroll
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme(),
        home: Scaffold(
          body: ReviewItemsSheet(
            initialItems: [sampleChicken(grams: 120)],
            initialMealType: MealType.supper,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollFinder = find.byKey(const Key('review_meal_chips_scroll'));
    final scrollRect = tester.getRect(scrollFinder);
    final ceiaRect = tester.getRect(find.text('Ceia'));

    // Pre-selected "Ceia" must have auto-scrolled fully inside the visible viewport
    expect(ceiaRect.left, greaterThanOrEqualTo(scrollRect.left));
    expect(ceiaRect.right, lessThanOrEqualTo(scrollRect.right));

    // Tap "Lanche" manually -> must animate and stay fully visible & centered
    final lancheFinder = find.text('Lanche');
    await tester.tap(lancheFinder);
    await tester.pumpAndSettle();

    final lancheRect = tester.getRect(lancheFinder);
    expect(lancheRect.left, greaterThanOrEqualTo(scrollRect.left));
    expect(lancheRect.right, lessThanOrEqualTo(scrollRect.right));
  });
}
