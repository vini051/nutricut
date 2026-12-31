import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/home/home_screen.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';
import 'helpers/s23_viewport_helper.dart';

class _FakeSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGeminiApiKey() async => 'AIzaSyFakeS23TestKey1234567890';

  @override
  Future<bool> hasGeminiApiKey() async => true;

  @override
  Future<bool> hasGithubPat() async => false;
}

class _InMemorySettingsRepo extends SettingsRepositoryImpl {
  UserSettings _stored = UserSettings.defaults().copyWith(
    onboardingDismissed: true,
  );
  _InMemorySettingsRepo() : super(AppDatabase());

  @override
  Future<UserSettings> loadSettings() async => _stored;

  @override
  Future<void> saveSettings(UserSettings settings) async {
    _stored = settings;
  }

  @override
  Future<void> saveFromSync(UserSettings settings) async {
    _stored = settings;
  }
}

class _StaticMealLogRepo implements MealLogRepository {
  final List<MealLogEntry> entries;
  _StaticMealLogRepo(this.entries);

  @override
  Future<List<MealLogEntry>> getLogsForDate(String isoDate) async => entries;

  @override
  Future<List<MealLogEntry>> getLogsForMonth(
    String yearMonth, {
    bool includeDeleted = true,
  }) async =>
      entries;

  @override
  Future<List<String>> getDistinctLoggedMonths() async => const [];

  @override
  Future<void> saveEntries(List<MealLogEntry> entries) async {}

  @override
  Future<void> updateEntry(MealLogEntry entry) async {}

  @override
  Future<void> softDeleteEntry(String id) async {}

  @override
  Future<void> upsertManyFromSync(List<MealLogEntry> entries) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}
}

class _StaticFoodRepo implements FoodRepository {
  final List<FoodItem> foods;
  _StaticFoodRepo(this.foods);

  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    return foods.where((f) {
      switch (filter) {
        case FoodSourceFilter.all:
          return true;
        case FoodSourceFilter.taco:
          return f.source == FoodSource.taco;
        case FoodSourceFilter.custom:
          return f.source != FoodSource.taco;
        case FoodSourceFilter.customSimple:
          return f.source != FoodSource.taco && !f.isRecipe;
        case FoodSourceFilter.recipes:
          return f.source != FoodSource.taco && f.isRecipe;
      }
    }).take(limit).toList();
  }

  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final matched = await searchFoods(query, limit: limit, filter: filter);
    return matched
        .map((f) => ScoredFoodItem(item: f, matchScore: 0.9, rawScore: 90))
        .toList();
  }

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async =>
      foods.take(2).toList();

  @override
  Future<FoodItem?> findById(String id) async {
    for (final f in foods) {
      if (f.id == id) return f;
    }
    return null;
  }

  @override
  Future<FoodItem?> findByBarcode(String barcode) async => null;

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async =>
      foods.where((f) => f.source != FoodSource.taco).toList();

  @override
  Future<void> saveFood(FoodItem item) async {}

  @override
  Future<void> softDeleteFood(String id) async {}

  @override
  Future<void> upsertMany(List<FoodItem> items) async {}

  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}

  @override
  Future<int> countFoods() async => foods.length;
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.synced);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
  });

  final now = DateTime.utc(2026, 12, 31, 12, 0);

  final sampleRecipeFood = FoodItem(
    id: 'custom_recipe_strogonoff',
    name: 'Estrogonofe Fit da Casa com Creme Leve',
    category: 'Receitas',
    source: FoodSource.custom,
    kcalPer100g: 165,
    proteinPer100g: 18.5,
    carbsPer100g: 6.2,
    fatPer100g: 7.4,
    defaultServingG: 200,
    recipeYieldG: 1200,
    recipeIngredients: [
      RecipeIngredient(
        id: 'ing-1',
        foodId: 'taco_1',
        name: 'Peito de frango cru',
        source: 'TACO',
        grams: 1000,
        kcalPer100g: 119,
        proteinPer100g: 21.5,
        carbsPer100g: 0,
        fatPer100g: 3.0,
      ),
    ],
    updatedAt: now,
  );

  final sampleCustomSimpleFood = FoodItem(
    id: 'custom_whey_iso',
    name: 'Whey Protein Isolado Baunilha Sem Lactose',
    brand: 'MarcaLocal',
    category: 'Meus Alimentos',
    source: FoodSource.custom,
    kcalPer100g: 370,
    proteinPer100g: 85,
    carbsPer100g: 4,
    fatPer100g: 1.5,
    defaultServingG: 30,
    updatedAt: now,
  );

  final sampleTacoFood = FoodItem(
    id: 'taco_001',
    name: 'Arroz, tipo 1, cozido sem sal e sem óleo',
    category: 'Cereais',
    source: FoodSource.taco,
    kcalPer100g: 128,
    proteinPer100g: 2.5,
    carbsPer100g: 28.1,
    fatPer100g: 0.2,
    defaultServingG: 100,
    updatedAt: now,
  );

  List<MealLogEntry> buildAllFiveSemanticEntries() => [
        // 1. TACO logged via voice -> MUST show verified emerald green icon, NOT sparkles!
        MealLogEntry(
          id: 'log_taco_voice',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: 'taco_001',
          foodName:
              'Arroz branco tipo 1 cozido com descrição propositalmente longa para testar truncamento',
          grams: 180,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          source: 'audio_ai',
          createdAt: now,
          updatedAt: now,
        ),
        // 2. Receita (resolved O(1) via foodId -> customFoodLookupMapProvider)
        MealLogEntry(
          id: 'log_recipe',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: sampleRecipeFood.id,
          foodName: sampleRecipeFood.name,
          grams: 220,
          kcalPer100g: 165,
          proteinPer100g: 18.5,
          carbsPer100g: 6.2,
          fatPer100g: 7.4,
          source: 'custom',
          createdAt: now,
          updatedAt: now,
        ),
        // 3. Personalizado simples (isRecipe == false)
        MealLogEntry(
          id: 'log_custom_simple',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: sampleCustomSimpleFood.id,
          foodName: sampleCustomSimpleFood.name,
          grams: 30,
          kcalPer100g: 370,
          proteinPer100g: 85,
          carbsPer100g: 4,
          fatPer100g: 1.5,
          source: 'custom',
          createdAt: now,
          updatedAt: now,
        ),
        // 4. Hard-deleted CUSTOM item -> defensive fallback to Personalizado (blue, zero crash!)
        MealLogEntry(
          id: 'log_custom_deleted',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: 'custom_already_hard_deleted_999',
          foodName: 'Alimento Personalizado Excluído Anteriormente',
          grams: 100,
          kcalPer100g: 200,
          proteinPer100g: 10,
          carbsPer100g: 20,
          fatPer100g: 8,
          source: 'custom',
          createdAt: now,
          updatedAt: now,
        ),
        // 5a. OPEN_FOOD_FACTS external source -> cyan globe
        MealLogEntry(
          id: 'log_off',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: 'off_7891000100103',
          foodName: 'Bebida Proteica Industrializada Embalada',
          grams: 250,
          kcalPer100g: 58,
          proteinPer100g: 6.0,
          carbsPer100g: 5.5,
          fatPer100g: 1.0,
          source: 'open_food_facts',
          createdAt: now,
          updatedAt: now,
        ),
        // 5b. WEB_SEARCH external source -> cyan globe
        MealLogEntry(
          id: 'log_web',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: null,
          foodName: 'Produto Verificado via Pesquisa Web',
          grams: 50,
          kcalPer100g: 310,
          proteinPer100g: 6.0,
          carbsPer100g: 54.0,
          fatPer100g: 8.0,
          source: 'web_search',
          createdAt: now,
          updatedAt: now,
        ),
        // 6. AI_ESTIMATE -> amber sparkles
        MealLogEntry(
          id: 'log_ai_est',
          date: '2026-12-31',
          mealType: MealType.lunch,
          foodId: null,
          foodName: 'Molho Especial Estimado pela IA',
          grams: 40,
          kcalPer100g: 220,
          proteinPer100g: 3.0,
          carbsPer100g: 10.0,
          fatPer100g: 18.0,
          source: 'audio_ai',
          createdAt: now,
          updatedAt: now,
        ),
      ];

  group('Prompt 2/2 — 5-State Semantic Icons on HomeScreen', () {
    testWidgets(
      'renders exact semantic icons & colors for TACO (voice), Receita, Personalizado, deleted-CUSTOM fallback, OFF/WEB_SEARCH, and AI_ESTIMATE',
      (tester) async {
        configureGalaxyS23Viewport(tester);

        final container = ProviderContainer(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(_InMemorySettingsRepo()),
            mealLogRepositoryProvider.overrideWithValue(
              _StaticMealLogRepo(buildAllFiveSemanticEntries()),
            ),
            foodRepositoryProvider.overrideWithValue(
              _StaticFoodRepo([
                sampleTacoFood,
                sampleRecipeFood,
                sampleCustomSimpleFood,
              ]),
            ),
            secureStorageProvider.overrideWithValue(_FakeSecureStorage()),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: wrapInGalaxyS23App(
              theme: AppTheme.darkTheme(),
              child: const HomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;

        Future<Icon> findSourceIconFor(String entryId) async {
          final slotFinder = find.byKey(Key('home_entry_source_icon_$entryId'));
          await tester.scrollUntilVisible(
            slotFinder,
            180,
            scrollable: listScrollable,
          );
          await tester.pumpAndSettle();
          expect(slotFinder, findsOneWidget);
          final iconFinder = find.descendant(
            of: slotFinder,
            matching: find.byType(Icon),
          );
          expect(iconFinder, findsOneWidget);
          return tester.widget<Icon>(iconFinder);
        }

        // 1. TACO logged via voice -> verified emerald green (NEVER sparkles!)
        final tacoIcon = await findSourceIconFor('log_taco_voice');
        expect(tacoIcon.icon, Icons.verified_rounded);
        expect(tacoIcon.color?.toARGB32(), FoodBadgeStyle.tacoColor.withValues(alpha: 0.90).toARGB32());
        expect(tacoIcon.icon, isNot(Icons.auto_awesome));
        expect(tacoIcon.icon, isNot(Icons.auto_awesome_rounded));

        // 2. Receita -> indigo/violet menu_book
        final recipeIcon = await findSourceIconFor('log_recipe');
        expect(recipeIcon.icon, Icons.menu_book_rounded);
        expect(recipeIcon.color?.toARGB32(), FoodBadgeStyle.recipeColor.withValues(alpha: 0.90).toARGB32());

        // 3. Personalizado (isRecipe == false) -> sky blue person (NEVER bookmark!)
        final customIcon = await findSourceIconFor('log_custom_simple');
        expect(customIcon.icon, Icons.person_rounded);
        expect(customIcon.icon, isNot(Icons.bookmark_rounded));
        expect(customIcon.color?.toARGB32(), FoodBadgeStyle.customColor.withValues(alpha: 0.90).toARGB32());

        // 4. Hard-deleted CUSTOM foodId -> defensive fallback to Personalizado blue
        final deletedFallbackIcon = await findSourceIconFor('log_custom_deleted');
        expect(deletedFallbackIcon.icon, Icons.person_rounded);
        expect(deletedFallbackIcon.color?.toARGB32(), FoodBadgeStyle.customColor.withValues(alpha: 0.90).toARGB32());

        // 5. OPEN_FOOD_FACTS & WEB_SEARCH -> cyan globe
        final offIcon = await findSourceIconFor('log_off');
        expect(offIcon.icon, Icons.public_rounded);
        expect(offIcon.color?.toARGB32(), FoodBadgeStyle.externalCyan.withValues(alpha: 0.90).toARGB32());

        final webIcon = await findSourceIconFor('log_web');
        expect(webIcon.icon, Icons.public_rounded);
        expect(webIcon.color?.toARGB32(), FoodBadgeStyle.externalCyan.withValues(alpha: 0.90).toARGB32());

        // 6. AI_ESTIMATE -> amber auto_awesome
        final aiIcon = await findSourceIconFor('log_ai_est');
        expect(aiIcon.icon, Icons.auto_awesome);
        expect(aiIcon.color?.toARGB32(), FoodBadgeStyle.aiAmber.withValues(alpha: 0.90).toARGB32());
      },
    );
  });

  group('Prompt 2/2 — Galaxy S23 Regression Matrix (360 × 780 dp @ 1.0x & 1.15x)', () {
    for (final scale in [1.0, 1.15]) {
      final scaler =
          scale == 1.0 ? TextScaler.noScaling : TextScaler.linear(scale);

      testWidgets(
        'HomeScreen with long titles, semantic icons, kcal column & bottom bar has zero overflow at ${scale}x',
        (tester) async {
          configureGalaxyS23Viewport(tester);

          final container = ProviderContainer(
            overrides: [
              settingsRepositoryProvider
                  .overrideWithValue(_InMemorySettingsRepo()),
              mealLogRepositoryProvider.overrideWithValue(
                _StaticMealLogRepo(buildAllFiveSemanticEntries()),
              ),
              foodRepositoryProvider.overrideWithValue(
                _StaticFoodRepo([
                  sampleTacoFood,
                  sampleRecipeFood,
                  sampleCustomSimpleFood,
                ]),
              ),
              secureStorageProvider.overrideWithValue(_FakeSecureStorage()),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: wrapInGalaxyS23App(
                theme: AppTheme.darkTheme(),
                textScaler: scaler,
                child: const HomeScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('Câmera'), findsOneWidget);
          expect(find.text('Código'), findsOneWidget);
          expect(find.text('Falar'), findsOneWidget);
          expect(find.text('Buscar'), findsOneWidget);
          expect(find.text('Receitas'), findsOneWidget);
        },
      );

      testWidgets(
        'ReviewItemsSheet renders symmetric uniform-font Adicionar and Criar Receita without ellipsis or overflow at ${scale}x',
        (tester) async {
          configureGalaxyS23Viewport(tester);

          const item1 = DraftMealItem(
            tempId: 's23_1',
            name: 'Arroz branco cozido',
            grams: 150,
            kcalPer100g: 128,
            proteinPer100g: 2.5,
            carbsPer100g: 28.1,
            fatPer100g: 0.2,
            nutritionSource: NutritionDataSource.taco,
          );
          const item2 = DraftMealItem(
            tempId: 's23_2',
            name: 'Peito de frango grelhado',
            grams: 160,
            kcalPer100g: 159,
            proteinPer100g: 32.0,
            carbsPer100g: 0.0,
            fatPer100g: 2.5,
            nutritionSource: NutritionDataSource.taco,
          );

          await tester.pumpWidget(
            wrapInGalaxyS23App(
              theme: AppTheme.darkTheme(),
              textScaler: scaler,
              child: const Scaffold(
                body: ReviewItemsSheet(
                  key: ValueKey('s23_review_two_items'),
                  initialItems: [item1, item2],
                  initialMealType: MealType.lunch,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final scrollRow = find.byKey(
            const Key('review_scrollable_actions_row'),
          );
          final listScrollable = find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            scrollRow,
            200,
            scrollable: listScrollable,
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);

          final addBtn = find.byKey(const Key('review_add_from_base_button'));
          final recipeBtn = find.byKey(
            const Key('review_group_as_recipe_button'),
          );
          final addText = tester.widget<Text>(
            find.descendant(of: addBtn, matching: find.text('Adicionar')),
          );
          final recipeText = tester.widget<Text>(
            find.descendant(
              of: recipeBtn,
              matching: find.text('Criar Receita'),
            ),
          );

          // Uniform typography across both buttons, single line, zero ellipsis
          expect(addText.style?.fontSize, isNotNull);
          expect(addText.style?.fontSize, recipeText.style?.fontSize);
          expect(addText.maxLines, 1);
          expect(recipeText.maxLines, 1);
          expect(addText.overflow, isNot(TextOverflow.ellipsis));
          expect(recipeText.overflow, isNot(TextOverflow.ellipsis));

          // Zero per-button asymmetric FittedBox inside the action buttons
          expect(
            find.descendant(of: scrollRow, matching: find.byType(FittedBox)),
            findsNothing,
          );

          final addRect = tester.getRect(addBtn);
          final recipeRect = tester.getRect(recipeBtn);
          expect(addRect.left, greaterThanOrEqualTo(0));
          expect(recipeRect.right, lessThanOrEqualTo(360));
          expect(addRect.right, lessThan(recipeRect.left));
        },
      );

      testWidgets(
        'ManualSearchScreen renders 4 chips (Todos/TACO/Meus/Receitas) and 3-line cards with zero overflow at ${scale}x',
        (tester) async {
          configureGalaxyS23Viewport(tester);

          final container = ProviderContainer(
            overrides: [
              settingsRepositoryProvider
                  .overrideWithValue(_InMemorySettingsRepo()),
              mealLogRepositoryProvider
                  .overrideWithValue(_StaticMealLogRepo(const [])),
              foodRepositoryProvider.overrideWithValue(
                _StaticFoodRepo([
                  sampleTacoFood,
                  sampleRecipeFood,
                  sampleCustomSimpleFood,
                ]),
              ),
              secureStorageProvider.overrideWithValue(_FakeSecureStorage()),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: wrapInGalaxyS23App(
                theme: AppTheme.darkTheme(),
                textScaler: scaler,
                child: const ManualSearchScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('search_filter_all')), findsOneWidget);
          expect(find.byKey(const Key('search_filter_taco')), findsOneWidget);
          expect(find.byKey(const Key('search_filter_custom')), findsOneWidget);
          expect(
            find.byKey(const Key('search_filter_recipes')),
            findsOneWidget,
          );
          expect(find.byType(CompactFoodTile), findsWidgets);
        },
      );

      testWidgets(
        'RecipeEditorSheet renders cleanly with zero RenderFlex overflow at ${scale}x',
        (tester) async {
          configureGalaxyS23Viewport(tester);

          await tester.pumpWidget(
            wrapInGalaxyS23App(
              theme: AppTheme.darkTheme(),
              textScaler: scaler,
              child: Scaffold(
                body: RecipeEditorSheet(
                  existingRecipe: sampleRecipeFood,
                  onSearchLocalFoods: (_) async => [sampleTacoFood],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text('Editar Receita'), findsOneWidget);
        },
      );
    }
  });
}
