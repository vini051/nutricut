import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  DraftMealItem sampleChicken({double grams = 100}) => DraftMealItem(
        tempId: 'item-1',
        name: 'Peito de frango grelhado',
        grams: grams,
        kcalPer100g: 160,
        proteinPer100g: 32,
        carbsPer100g: 0,
        fatPer100g: 2.5,
        source: 'audio_ai',
        nutritionSource: NutritionDataSource.aiEstimate,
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

  testWidgets('per-item opt-in save switch defaults OFF with explicit high-contrast inactive styling in dark mode', (tester) async {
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

    final switchFinder = find.byKey(const Key('review_save_item_item-1'));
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
        canSaveAsCustomFood: false,
      ),
      sampleChicken(grams: 100).copyWith(
        tempId: 't1',
        name: 'Arroz Branco',
        nutritionSource: NutritionDataSource.taco,
        canSaveAsCustomFood: false,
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

    expect(ceiaRect.left, greaterThanOrEqualTo(scrollRect.left));
    expect(ceiaRect.right, lessThanOrEqualTo(scrollRect.right));

    final lancheFinder = find.text('Lanche');
    await tester.tap(lancheFinder);
    await tester.pumpAndSettle();

    final lancheRect = tester.getRect(lancheFinder);
    expect(lancheRect.left, greaterThanOrEqualTo(scrollRect.left));
    expect(lancheRect.right, lessThanOrEqualTo(scrollRect.right));
  });

  group('Phase 3.5 — ReviewItemsSheet swap, item removal, macro edit & opt-in persistence', () {
    testWidgets(
      'swapping food via in-memory alternatives and local SQLite search preserves exact grams and recalculates sticky Total',
      (tester) async {
        final tacoApple = DraftMealItem(
          tempId: 'swap-1',
          foodId: 'taco_210',
          name: 'Maçã, Fuji, com casca, crua',
          grams: 130,
          kcalPer100g: 56,
          proteinPer100g: 0.3,
          carbsPer100g: 15.2,
          fatPer100g: 0.0,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.taco,
          canSaveAsCustomFood: false,
          alternatives: const [
            NutritionAlternative(
              id: 'custom_maca_1',
              name: 'Maçã Gala Orgânica',
              source: NutritionDataSource.custom,
              matchScore: 0.88,
              kcalPer100g: 62,
              proteinPer100g: 0.4,
              carbsPer100g: 16.0,
              fatPer100g: 0.2,
              fiberPer100g: 2.0,
              defaultServingG: 130,
            ),
          ],
        );

        final localBanana = FoodItem(
          id: 'taco_176',
          name: 'Banana, prata, crua',
          category: 'Frutas',
          source: FoodSource.taco,
          kcalPer100g: 98,
          proteinPer100g: 1.3,
          carbsPer100g: 26.0,
          fatPer100g: 0.1,
          updatedAt: DateTime.utc(2026, 12, 29),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: ReviewItemsSheet(
                initialItems: [tacoApple],
                initialMealType: MealType.snack,
                onSearchLocalFoods: (query) async {
                  if (query.toLowerCase().contains('banana')) {
                    return [localBanana];
                  }
                  return const [];
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initial total: 56 * 1.3 = 72.8 -> 73 kcal
        expect(find.text('73 kcal'), findsOneWidget);
        expect(find.byKey(const Key('source_badge_TACO')), findsOneWidget);

        // 1. Tap "Trocar" -> select in-memory CUSTOM alternative ("Maçã Gala Orgânica")
        await tester.tap(find.byKey(const Key('review_swap_item_swap-1')));
        await tester.pumpAndSettle();

        expect(find.text('Alternativas da busca'), findsOneWidget);
        expect(find.text('Maçã Gala Orgânica'), findsOneWidget);
        await tester.tap(find.text('Maçã Gala Orgânica'));
        await tester.pumpAndSettle();

        // Grams MUST stay 130, name & badge switch to CUSTOM, Total recalculates to 62 * 1.3 = 81 kcal!
        final gramsField = tester.widget<TextField>(
          find.byKey(const Key('review_grams_field_swap-1')),
        );
        expect(gramsField.controller?.text, '130');
        expect(find.text('Maçã Gala Orgânica'), findsOneWidget);
        expect(find.byKey(const Key('source_badge_CUSTOM')), findsOneWidget);
        expect(find.text('81 kcal'), findsOneWidget);

        // 2. Tap "Trocar" again -> use live local SQLite search section ("Buscar na base local")
        await tester.tap(find.byKey(const Key('review_swap_item_swap-1')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('swap_local_search_field')),
          'banana',
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();

        expect(find.text('Banana, prata, crua'), findsOneWidget);
        await tester.tap(find.text('Banana, prata, crua'));
        await tester.pumpAndSettle();

        // Grams STILL 130, badge switches back to TACO, Total recalculates to 98 * 1.3 = 127 kcal!
        final gramsFieldAfter = tester.widget<TextField>(
          find.byKey(const Key('review_grams_field_swap-1')),
        );
        expect(gramsFieldAfter.controller?.text, '130');
        expect(find.text('Banana, prata, crua'), findsOneWidget);
        expect(find.byKey(const Key('source_badge_TACO')), findsOneWidget);
        expect(find.text('127 kcal'), findsOneWidget);
      },
    );

    testWidgets(
      'removing individual items recalculates Total and disables Confirm button when all items are removed',
      (tester) async {
        final items = [
          sampleChicken(grams: 100).copyWith(
            tempId: 'rem-1',
            name: 'Frango Grelhado',
            kcalPer100g: 160,
            nutritionSource: NutritionDataSource.taco,
            canSaveAsCustomFood: false,
          ),
          sampleChicken(grams: 100).copyWith(
            tempId: 'rem-2',
            name: 'Arroz Cozido',
            kcalPer100g: 128,
            proteinPer100g: 2.5,
            carbsPer100g: 28,
            fatPer100g: 0.2,
            nutritionSource: NutritionDataSource.taco,
            canSaveAsCustomFood: false,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: ReviewItemsSheet(
                initialItems: items,
                initialMealType: MealType.lunch,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initial Total = 160 + 128 = 288 kcal
        expect(find.text('288 kcal'), findsOneWidget);

        // Remove 2nd item -> Total becomes 160 kcal
        await tester.tap(find.byKey(const Key('review_delete_item_rem-2')));
        await tester.pumpAndSettle();
        expect(find.text('Arroz Cozido'), findsNothing);
        expect(find.text('160 kcal'), findsOneWidget);

        final btnBefore = tester.widget<FilledButton>(
          find.byKey(const Key('review_confirm_button')),
        );
        expect(btnBefore.onPressed, isNotNull);

        // Remove last remaining item -> Total becomes 0 kcal & Confirm button MUST be disabled!
        await tester.tap(find.byKey(const Key('review_delete_item_rem-1')));
        await tester.pumpAndSettle();
        expect(find.text('Todos os itens foram removidos.'), findsOneWidget);
        expect(find.text('0 kcal'), findsOneWidget);

        final btnAfter = tester.widget<FilledButton>(
          find.byKey(const Key('review_confirm_button')),
        );
        expect(btnAfter.onPressed, isNull);
      },
    );

    testWidgets(
      'editing external item macros updates card and sticky Total immediately',
      (tester) async {
        final aiItem = sampleChicken(grams: 100).copyWith(
          tempId: 'edit-ext-1',
          name: 'Bolo Caseiro',
          kcalPer100g: 200,
          proteinPer100g: 5,
          carbsPer100g: 30,
          fatPer100g: 6,
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: ReviewItemsSheet(
                initialItems: [aiItem],
                initialMealType: MealType.snack,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('200 kcal'), findsOneWidget);

        await tester.tap(find.byKey(const Key('review_edit_macros_edit-ext-1')));
        await tester.pumpAndSettle();

        // Update name and kcal/100g inside the external macros editor sheet
        final textFields = find.byType(TextFormField);
        await tester.enterText(textFields.at(0), 'Bolo de Cenoura Fit');
        await tester.enterText(textFields.at(1), '260');
        await tester.tap(find.byKey(const Key('edit_draft_apply_button')));
        await tester.pumpAndSettle();

        expect(find.text('Bolo de Cenoura Fit'), findsOneWidget);
        expect(find.text('260 kcal'), findsOneWidget);
      },
    );

    testWidgets(
      'ReviewItemsSheet per-item "Salvar nos Meus Alimentos" toggle stays OFF by default and flips saveAsCustomFood only when toggled ON',
      (tester) async {
        final webItem = DraftMealItem(
          tempId: 'opt-web',
          name: 'Kombucha Gengibre',
          grams: 300,
          kcalPer100g: 15,
          proteinPer100g: 0,
          carbsPer100g: 3.5,
          fatPer100g: 0,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.webSearch,
          canSaveAsCustomFood: true,
          saveAsCustomFood: false,
        );
        final aiItem = DraftMealItem(
          tempId: 'opt-ai',
          name: 'Panqueca Especial da Casa',
          grams: 120,
          kcalPer100g: 190,
          proteinPer100g: 12,
          carbsPer100g: 24,
          fatPer100g: 5,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: true,
          saveAsCustomFood: false,
        );

        ReviewConfirmResult? firstResult;
        ReviewConfirmResult? secondResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FilledButton(
                      onPressed: () async {
                        firstResult = await ReviewItemsSheet.show(
                          context,
                          items: [webItem],
                          mealType: MealType.snack,
                        );
                      },
                      child: const Text('Abrir OFF'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        secondResult = await ReviewItemsSheet.show(
                          context,
                          items: [aiItem],
                          mealType: MealType.breakfast,
                        );
                      },
                      child: const Text('Abrir ON'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // Case A: Confirm WEB_SEARCH item with toggle left OFF (default)
        await tester.tap(find.text('Abrir OFF'));
        await tester.pumpAndSettle();
        final offSwitch = tester.widget<Switch>(
          find.byKey(const Key('review_save_item_opt-web')),
        );
        expect(offSwitch.value, isFalse);

        await tester.tap(find.byKey(const Key('review_confirm_button')));
        await tester.pumpAndSettle();
        expect(firstResult, isNotNull);
        expect(firstResult!.saveCustomFoods, isFalse);
        expect(firstResult!.items.single.saveAsCustomFood, isFalse);

        // Case B: Confirm AI_ESTIMATE item after explicitly toggling ON
        await tester.tap(find.text('Abrir ON'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('review_save_item_opt-ai')));
        await tester.pumpAndSettle();
        final onSwitch = tester.widget<Switch>(
          find.byKey(const Key('review_save_item_opt-ai')),
        );
        expect(onSwitch.value, isTrue);

        await tester.tap(find.byKey(const Key('review_confirm_button')));
        await tester.pumpAndSettle();
        expect(secondResult, isNotNull);
        expect(secondResult!.saveCustomFoods, isTrue);
        expect(secondResult!.items.single.saveAsCustomFood, isTrue);
      },
    );

    test(
      'DailyLogsNotifier.confirmDraftItems persists to SQLite custom_foods strictly on opt-in (OFF = 0 writes, ON = 1 write)',
      () async {
        final appDb = AppDatabase(
          overrideDbPath: inMemoryDatabasePath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);

        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(appDb),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        final foodRepo = FoodRepositoryImpl(appDb);

        // 1. Confirm WEB_SEARCH item with opt-in OFF -> logs meal, writes ZERO custom_foods!
        await container.read(dailyLogsProvider.notifier).confirmDraftItems(
              items: [
                DraftMealItem(
                  tempId: 'opt-web',
                  name: 'Kombucha Gengibre',
                  grams: 300,
                  kcalPer100g: 15,
                  proteinPer100g: 0,
                  carbsPer100g: 3.5,
                  fatPer100g: 0,
                  source: 'audio_ai',
                  nutritionSource: NutritionDataSource.webSearch,
                  canSaveAsCustomFood: true,
                  saveAsCustomFood: false,
                ),
              ],
              mealType: MealType.snack,
              saveNewCustomFoods: true, // Even legacy flag must NOT override per-item opt-in!
            );
        expect(await foodRepo.getCustomFoods(includeDeleted: true), isEmpty);

        // 2. Confirm AI_ESTIMATE item with per-item opt-in ON -> writes 1 custom_food & marks dirty!
        await container.read(dailyLogsProvider.notifier).confirmDraftItems(
              items: [
                DraftMealItem(
                  tempId: 'opt-ai',
                  name: 'Panqueca Especial da Casa',
                  grams: 120,
                  kcalPer100g: 190,
                  proteinPer100g: 12,
                  carbsPer100g: 24,
                  fatPer100g: 5,
                  source: 'audio_ai',
                  nutritionSource: NutritionDataSource.aiEstimate,
                  canSaveAsCustomFood: true,
                  saveAsCustomFood: true,
                ),
              ],
              mealType: MealType.breakfast,
              saveNewCustomFoods: true,
            );

        final savedCustoms = await foodRepo.getCustomFoods(includeDeleted: true);
        expect(savedCustoms.length, 1);
        expect(savedCustoms.single.name, 'Panqueca Especial da Casa');
        expect(savedCustoms.single.source, FoodSource.custom);
        expect(
          await appDb.getDirtyPaths(),
          contains(AppConstants.githubCustomFoodsPath),
        );
      },
    );
  });

  group('Patch Consolidado — Editar Registro swap & ReviewItemsSheet empty-state recovery', () {
    testWidgets(
      'Editar Registro shows source badge and Trocar button, swaps saved item preserving exact 5.2g and recalculating Total',
      (tester) async {
        final aiDraft = DraftMealItem(
          tempId: 'log-saved-1',
          name: 'Molho Estimado IA',
          grams: 5.2,
          kcalPer100g: 300,
          proteinPer100g: 1.0,
          carbsPer100g: 5.0,
          fatPer100g: 30.0,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: false,
        );

        final customFood = FoodItem(
          id: 'custom_maionese_1',
          name: 'Maionese Caseira Light',
          category: 'Meus Alimentos',
          source: FoodSource.custom,
          kcalPer100g: 150,
          proteinPer100g: 2.0,
          carbsPer100g: 10.0,
          fatPer100g: 11.0,
          updatedAt: DateTime.utc(2026, 12, 29),
        );

        ReviewConfirmResult? editResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      editResult = await ReviewItemsSheet.show(
                        context,
                        items: [aiDraft],
                        mealType: MealType.lunch,
                        headerBadgeText: 'Editar Porção',
                        confirmLabel: 'Salvar Alteração',
                        isEditingExisting: true,
                        onSearchLocalFoods: (_) async => [customFood],
                      );
                    },
                    child: const Text('Editar Log'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Editar Log'));
        await tester.pumpAndSettle();

        // Source badge and Trocar button MUST be visible in Editar Registro
        expect(find.byKey(const Key('source_badge_AI_ESTIMATE')), findsOneWidget);
        expect(find.byKey(const Key('review_swap_item_log-saved-1')), findsOneWidget);
        // Initial total: 300 * 5.2 / 100 = 15.6 -> 16 kcal
        expect(find.text('16 kcal'), findsOneWidget);

        // Tap Trocar -> pick custom food from local SQLite search
        await tester.tap(find.byKey(const Key('review_swap_item_log-saved-1')));
        await tester.pumpAndSettle();
        expect(find.text('A porção atual (5.2g) será mantida.'), findsOneWidget);

        await tester.tap(find.text('Maionese Caseira Light'));
        await tester.pumpAndSettle();

        // Exact decimal grams 5.2 MUST be preserved, badge updates to Base Pessoal, Total = 150 * 5.2 / 100 = 7.8 -> 8 kcal
        final gramsField = tester.widget<TextField>(
          find.byKey(const Key('review_grams_field_log-saved-1')),
        );
        expect(gramsField.controller?.text, '5.2');
        expect(find.byKey(const Key('source_badge_CUSTOM')), findsOneWidget);
        expect(find.text('8 kcal'), findsOneWidget);

        // Confirm save
        await tester.tap(find.byKey(const Key('review_confirm_button')));
        await tester.pumpAndSettle();

        expect(editResult, isNotNull);
        expect(editResult!.deleteRequested, isFalse);
        expect(editResult!.items.single.foodId, 'custom_maionese_1');
        expect(editResult!.items.single.name, 'Maionese Caseira Light');
        expect(editResult!.items.single.grams, closeTo(5.2, 0.001));
        expect(editResult!.items.single.nutritionSource, NutritionDataSource.custom);
      },
    );

    test(
      'persisting swapped Editar Registro entry into SQLite preserves exact grams, updates foodId/macros/source, advances updatedAt UTC, and marks month dirty',
      () async {
        final appDb = AppDatabase(
          overrideDbPath: inMemoryDatabasePath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);

        final logRepo = MealLogRepositoryImpl(appDb);
        final oldTime = DateTime.utc(2026, 12, 28, 12, 0);
        final original = MealLogEntry(
          id: 'log-swap-persist-1',
          date: '2026-12-29',
          mealType: MealType.lunch,
          foodId: null,
          foodName: 'Molho Estimado IA',
          grams: 5.2,
          kcalPer100g: 300,
          proteinPer100g: 1,
          carbsPer100g: 5,
          fatPer100g: 30,
          source: 'audio_ai',
          createdAt: oldTime,
          updatedAt: oldTime,
        );
        await logRepo.saveEntries([original]);
        await appDb.updateSyncMetadata(
          filePath: 'logs/2026-12.json',
          remoteSha: 'sha_initial',
          dirty: false,
        );

        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(appDb),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        final swappedDraft = DraftMealItem(
          tempId: original.id,
          foodId: 'custom_maionese_1',
          name: 'Maionese Caseira Light',
          grams: 5.2,
          kcalPer100g: 150,
          proteinPer100g: 2.0,
          carbsPer100g: 10.0,
          fatPer100g: 11.0,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.custom,
        );

        final updated = applyEditedDraftToMealLog(
          original: original,
          edited: swappedDraft,
          mealType: MealType.dinner,
        );
        await container.read(dailyLogsProvider.notifier).updateEntry(updated);

        final stored = (await logRepo.getLogsForDate('2026-12-29')).single;
        expect(stored.id, original.id);
        expect(stored.foodId, 'custom_maionese_1');
        expect(stored.foodName, 'Maionese Caseira Light');
        expect(stored.grams, closeTo(5.2, 0.001));
        expect(stored.kcalPer100g, 150);
        expect(stored.proteinPer100g, 2.0);
        expect(stored.carbsPer100g, 10.0);
        expect(stored.fatPer100g, 11.0);
        expect(stored.source, 'custom');
        expect(stored.mealType, MealType.dinner);
        expect(stored.updatedAt.isUtc, isTrue);
        expect(stored.updatedAt.isAfter(oldTime), isTrue);
        expect(await appDb.getDirtyPaths(), contains('logs/2026-12.json'));
      },
    );

    testWidgets(
      'removing all items in ReviewItemsSheet offers Restaurar and + Adicionar da base, re-enabling Confirm and recalculating Total',
      (tester) async {
        final localRice = FoodItem(
          id: 'taco_003',
          name: 'Arroz, tipo 1, cozido',
          category: 'Cereais',
          source: FoodSource.taco,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          defaultServingG: 150,
          updatedAt: DateTime.utc(2026, 12, 29),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: ReviewItemsSheet(
                initialItems: [
                  sampleChicken(grams: 100).copyWith(
                    tempId: 'rec-1',
                    name: 'Frango Grelhado',
                    kcalPer100g: 160,
                    nutritionSource: NutritionDataSource.taco,
                    canSaveAsCustomFood: false,
                  ),
                ],
                initialMealType: MealType.lunch,
                onSearchLocalFoods: (_) async => [localRice],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('160 kcal'), findsOneWidget);
        expect(find.byKey(const Key('review_add_from_base_button')), findsOneWidget);

        // 1. Remove the only item -> enters recoverable empty state; Confirm disabled
        await tester.tap(find.byKey(const Key('review_delete_item_rec-1')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('review_empty_state')), findsOneWidget);
        expect(find.byKey(const Key('review_restore_items_button')), findsOneWidget);
        expect(
          find.byKey(const Key('review_add_from_base_empty_button')),
          findsOneWidget,
        );
        expect(
          tester.widget<FilledButton>(find.byKey(const Key('review_confirm_button'))).onPressed,
          isNull,
        );

        // 2. Tap Restaurar -> item returns, Total = 160 kcal, Confirm re-enabled!
        await tester.tap(find.byKey(const Key('review_restore_items_button')));
        await tester.pumpAndSettle();

        expect(find.text('Frango Grelhado'), findsOneWidget);
        expect(find.text('160 kcal'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byKey(const Key('review_confirm_button'))).onPressed,
          isNotNull,
        );

        // 3. Remove again -> tap + Adicionar da base from empty state -> pick Rice (150g * 1.28 = 192 kcal)
        await tester.tap(find.byKey(const Key('review_delete_item_rec-1')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('review_add_from_base_empty_button')));
        await tester.pumpAndSettle();

        expect(find.text('Adicionar da Base Local'), findsOneWidget);
        await tester.tap(find.text('Arroz, tipo 1, cozido'));
        await tester.pumpAndSettle();

        expect(find.text('Arroz, tipo 1, cozido'), findsOneWidget);
        expect(find.text('192 kcal'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(find.byKey(const Key('review_confirm_button'))).onPressed,
          isNotNull,
        );
      },
    );
  });

  group('Prompt Cirúrgico — Só salvar na base (N) no ReviewItemsSheet', () {
    testWidgets(
      'button is hidden for intact TACO / unedited CUSTOM items and appears after manual edit',
      (tester) async {
        final intactTaco = DraftMealItem(
          tempId: 'taco-intact',
          foodId: 'taco_003',
          name: 'Arroz, tipo 1, cozido',
          grams: 150,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.taco,
          canSaveAsCustomFood: false,
        );
        final intactCustom = DraftMealItem(
          tempId: 'custom-intact',
          foodId: 'custom_1',
          name: 'Whey Caseiro',
          grams: 30,
          kcalPer100g: 390,
          proteinPer100g: 78,
          carbsPer100g: 8,
          fatPer100g: 4,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.custom,
          canSaveAsCustomFood: false,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: ReviewItemsSheet(
                initialItems: [intactTaco, intactCustom],
                initialMealType: MealType.lunch,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hidden when only intact TACO and unedited CUSTOM exist
        expect(
          find.byKey(const Key('review_save_catalog_only_button')),
          findsNothing,
        );

        // Manually editing the TACO item makes it eligible -> button appears as (1)!
        await tester.tap(find.byKey(const Key('review_edit_macros_taco-intact')));
        await tester.pumpAndSettle();

        final textFields = find.byType(TextFormField);
        await tester.enterText(textFields.at(0), 'Arroz Temperado Especial');
        await tester.tap(find.byKey(const Key('edit_draft_apply_button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('review_save_catalog_only_button')),
          findsOneWidget,
        );
        expect(find.text('Só salvar na base (1)'), findsOneWidget);
      },
    );

    testWidgets(
      'with 1 OPEN_FOOD_FACTS barcode item, switch starts ON and Só salvar na base (1) saves directly; turning switch OFF hides the button',
      (tester) async {
        final barcodeItem = DraftMealItem(
          tempId: 'off-barcode-1',
          name: 'Iogurte Proteico Zero',
          brand: 'MarcaFit',
          barcode: '7891000222333',
          grams: 160,
          kcalPer100g: 62,
          proteinPer100g: 10,
          carbsPer100g: 4.5,
          fatPer100g: 0.4,
          source: 'barcode',
          nutritionSource: NutritionDataSource.openFoodFacts,
          canSaveAsCustomFood: true,
        );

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
                        items: [barcodeItem],
                        mealType: MealType.snack,
                        headerBadgeText: 'Open Food Facts',
                      );
                    },
                    child: const Text('Abrir Barcode'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir Barcode'));
        await tester.pumpAndSettle();

        // OPEN_FOOD_FACTS switch starts ON by default
        final optInSwitch = tester.widget<Switch>(
          find.byKey(const Key('review_save_item_off-barcode-1')),
        );
        expect(optInSwitch.value, isTrue);

        // Secondary button shows (1) directly
        expect(find.text('Só salvar na base (1)'), findsOneWidget);

        // Turning switch OFF hides the button coherently (N == 0)
        await tester.tap(find.byKey(const Key('review_save_item_off-barcode-1')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('review_save_catalog_only_button')),
          findsNothing,
        );

        // Turning switch back ON restores Só salvar na base (1) and saves cleanly
        await tester.tap(find.byKey(const Key('review_save_item_off-barcode-1')));
        await tester.pumpAndSettle();
        expect(find.text('Só salvar na base (1)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('review_save_catalog_only_button')));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.saveToCatalogOnly, isTrue);
        expect(result!.items.length, 1);
        expect(result!.items.single.barcode, '7891000222333');
      },
    );

    test(
      'DailyLogsNotifier.saveDraftItemsToCatalogOnly saves exclusively to custom_foods with 0 meal_logs writes',
      () async {
        final appDb = AppDatabase(
          overrideDbPath: inMemoryDatabasePath,
          tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
        );
        addTearDown(appDb.close);

        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(appDb),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        final foodRepo = FoodRepositoryImpl(appDb);
        final logRepo = MealLogRepositoryImpl(appDb);

        final draft = DraftMealItem(
          tempId: 'label-ocr-1',
          name: 'Barra Proteica Crisp',
          brand: 'NutriBar',
          barcode: '7895555666777',
          grams: 45,
          kcalPer100g: 360,
          proteinPer100g: 30,
          carbsPer100g: 34,
          fatPer100g: 11,
          source: 'label_ocr',
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: true,
          saveAsCustomFood: false,
        );

        final savedCount = await container
            .read(dailyLogsProvider.notifier)
            .saveDraftItemsToCatalogOnly([draft]);

        expect(savedCount, 1);
        final customFoods = await foodRepo.getCustomFoods(includeDeleted: true);
        expect(customFoods.length, 1);
        expect(customFoods.single.name, 'Barra Proteica Crisp');
        expect(customFoods.single.barcode, '7895555666777');
        expect(
          await appDb.getDirtyPaths(),
          contains(AppConstants.githubCustomFoodsPath),
        );

        // STRICT proof: ZERO rows inserted into meal_logs!
        final allMonths = await logRepo.getDistinctLoggedMonths();
        expect(allMonths, isEmpty);
      },
    );

    testWidgets(
      'with 2+ eligible items, counter (N) strictly reflects switches ON and hides when N == 0',
      (tester) async {
        final ext1 = DraftMealItem(
          tempId: 'ext-1',
          name: 'Molho Especial',
          grams: 30,
          kcalPer100g: 180,
          proteinPer100g: 2,
          carbsPer100g: 12,
          fatPer100g: 14,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.webSearch,
          canSaveAsCustomFood: true,
        );
        final ext2 = DraftMealItem(
          tempId: 'ext-2',
          name: 'Bolo Fit Caseiro',
          grams: 80,
          kcalPer100g: 210,
          proteinPer100g: 10,
          carbsPer100g: 26,
          fatPer100g: 7,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: true,
        );
        final intactTaco = DraftMealItem(
          tempId: 'taco-3',
          foodId: 'taco_003',
          name: 'Arroz, tipo 1, cozido',
          grams: 120,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.taco,
          canSaveAsCustomFood: false,
        );

        ReviewConfirmResult? defaultResult;
        ReviewConfirmResult? bothResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FilledButton(
                      onPressed: () async {
                        defaultResult = await ReviewItemsSheet.show(
                          context,
                          items: [ext1, ext2, intactTaco],
                          mealType: MealType.lunch,
                        );
                      },
                      child: const Text('Abrir Padrão'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        bothResult = await ReviewItemsSheet.show(
                          context,
                          items: [ext1, ext2, intactTaco],
                          mealType: MealType.lunch,
                        );
                      },
                      child: const Text('Abrir Ambos'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // Case 1: WEB_SEARCH starts ON, AI_ESTIMATE starts OFF -> shows (1) and saves ONLY ext-1
        await tester.tap(find.text('Abrir Padrão'));
        await tester.pumpAndSettle();
        expect(find.text('Só salvar na base (1)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('review_save_catalog_only_button')));
        await tester.pumpAndSettle();
        expect(defaultResult, isNotNull);
        expect(defaultResult!.saveToCatalogOnly, isTrue);
        expect(defaultResult!.items.map((e) => e.tempId).toList(), ['ext-1']);

        // Case 2: Turning ext-1 OFF hides the button (N == 0); turning both ON shows (2) and saves both
        await tester.tap(find.text('Abrir Ambos'));
        await tester.pumpAndSettle();
        expect(find.text('Só salvar na base (1)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('review_save_item_ext-1')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('review_save_catalog_only_button')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('review_save_item_ext-1')));
        await tester.pumpAndSettle();
        final ext2Switch = find.byKey(const Key('review_save_item_ext-2'));
        await tester.scrollUntilVisible(
          ext2Switch,
          150,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(ext2Switch);
        await tester.pumpAndSettle();
        expect(find.text('Só salvar na base (2)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('review_save_catalog_only_button')));
        await tester.pumpAndSettle();
        expect(bothResult, isNotNull);
        expect(bothResult!.saveToCatalogOnly, isTrue);
        expect(
          bothResult!.items.map((e) => e.tempId).toSet(),
          {'ext-1', 'ext-2'},
        );
      },
    );
  });
}
