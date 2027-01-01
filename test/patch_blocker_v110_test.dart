import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/remote/web_nutrition_search_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/meal_log_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';
import 'package:nutricut/presentation/widgets/meal_section_card.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

class _CountingWebSearchService extends WebNutritionSearchService {
  int callCount = 0;
  final List<NutritionLookupCandidate> resultsToReturn;

  _CountingWebSearchService({this.resultsToReturn = const []});

  @override
  Future<List<NutritionLookupCandidate>> searchNutrition(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    callCount++;
    return resultsToReturn;
  }

  @override
  Future<WebNutritionSearchResult> searchNutritionDetailed(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    callCount++;
    if (resultsToReturn.isNotEmpty) {
      return WebNutritionSearchResult(
        candidates: resultsToReturn,
        status: 'ok',
        primarySource: resultsToReturn.first.brand ?? 'web',
      );
    }
    return const WebNutritionSearchResult(
      candidates: [],
      status: 'not_found',
      reason: 'not_found',
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDatabase> createInMemoryDb() async {
    return AppDatabase(
      overrideDbPath: inMemoryDatabasePath,
      tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
    );
  }

  group('Patch Blocker v1.1.0 — Asymmetric saveToBase & Deduplication', () {
    testWidgets(
      'OFF and WEB_SEARCH default saveToBase=true, AI_ESTIMATE defaults false, TACO/CUSTOM hide switch, and Trocar clears or preserves switch coherently',
      (tester) async {
        const offItem = DraftMealItem(
          tempId: 'd-off',
          name: 'Iogurte Proteico MarcaX',
          brand: 'MarcaX',
          barcode: '7890001112223',
          grams: 160,
          kcalPer100g: 62,
          proteinPer100g: 10,
          carbsPer100g: 4.5,
          fatPer100g: 0.4,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.openFoodFacts,
          canSaveAsCustomFood: true,
        );
        const webItem = DraftMealItem(
          tempId: 'd-web',
          name: 'Doce Cremoso MarcaY',
          grams: 40,
          kcalPer100g: 310,
          proteinPer100g: 6.5,
          carbsPer100g: 56,
          fatPer100g: 6.8,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.webSearch,
          canSaveAsCustomFood: true,
        );
        const aiItem = DraftMealItem(
          tempId: 'd-ai',
          name: 'Torta Caseira Especial',
          grams: 120,
          kcalPer100g: 240,
          proteinPer100g: 9,
          carbsPer100g: 28,
          fatPer100g: 10,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.aiEstimate,
          canSaveAsCustomFood: true,
        );
        const tacoItem = DraftMealItem(
          tempId: 'd-taco',
          foodId: 'taco_003',
          name: 'Arroz, tipo 1, cozido',
          grams: 150,
          kcalPer100g: 128,
          proteinPer100g: 2.5,
          carbsPer100g: 28.1,
          fatPer100g: 0.2,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.taco,
        );

        expect(offItem.saveAsCustomFood, isTrue);
        expect(webItem.saveAsCustomFood, isTrue);
        expect(aiItem.saveAsCustomFood, isFalse);
        expect(tacoItem.saveAsCustomFood, isFalse);

        // Swap OFF item -> TACO clears saveAsCustomFood to false
        final swappedToTaco = offItem.swappedWithAlternative(
          const NutritionAlternative(
            id: 'taco_099',
            name: 'Iogurte, natural',
            source: NutritionDataSource.taco,
            kcalPer100g: 51,
            proteinPer100g: 4.1,
            carbsPer100g: 1.9,
            fatPer100g: 3.0,
          ),
        );
        expect(swappedToTaco.saveAsCustomFood, isFalse);

        // Swap OFF item -> another OFF alternative preserves switch state (both true & false)
        final offAlt = const NutritionAlternative(
          id: 'off_alt',
          name: 'Iogurte Proteico Zero MarcaX',
          source: NutritionDataSource.openFoodFacts,
          kcalPer100g: 55,
          proteinPer100g: 10.5,
          carbsPer100g: 3.2,
          fatPer100g: 0.0,
        );
        expect(offItem.swappedWithAlternative(offAlt).saveAsCustomFood, isTrue);
        expect(
          offItem.copyWith(saveAsCustomFood: false).swappedWithAlternative(offAlt).saveAsCustomFood,
          isFalse,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const Scaffold(
              body: ReviewItemsSheet(
                initialItems: [offItem, webItem, aiItem, tacoItem],
                initialMealType: MealType.snack,
              ),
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

        expect(
          tester.widget<Switch>(find.byKey(const Key('review_save_item_d-off'))).value,
          isTrue,
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('review_save_item_d-web')),
          150,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<Switch>(find.byKey(const Key('review_save_item_d-web'))).value,
          isTrue,
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('review_save_item_d-ai')),
          150,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<Switch>(find.byKey(const Key('review_save_item_d-ai'))).value,
          isFalse,
        );
        expect(find.byKey(const Key('review_save_item_d-taco')), findsNothing);
        expect(find.text('Só salvar na base (2)'), findsOneWidget);
      },
    );

    testWidgets(
      'Confirmar e Registrar persists OFF/WEB_SEARCH with saveToBase=true into custom_foods (visible in ManualSearchScreen), links foodId in meal_logs, preserves Home icon, and respects opt-out',
      (tester) async {
        late AppDatabase appDb;
        late ProviderContainer container;
        late List<FoodItem> customFoods;
        late List<MealLogEntry> logs;
        late Map<String, FoodItem> customMap;

        await tester.runAsync(() async {
          appDb = await createInMemoryDb();
          container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(appDb),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
          );

          final foodRepo = FoodRepositoryImpl(appDb);
          final logRepo = MealLogRepositoryImpl(appDb);
          final notifier = container.read(dailyLogsProvider.notifier);

          const webItemDefaultOn = DraftMealItem(
            tempId: 'confirm-web-on',
            name: 'Creme Proteico MarcaAlfa',
            brand: 'MarcaAlfa',
            grams: 50,
            kcalPer100g: 320,
            proteinPer100g: 22,
            carbsPer100g: 30,
            fatPer100g: 12,
            source: 'audio_ai',
            nutritionSource: NutritionDataSource.webSearch,
            canSaveAsCustomFood: true,
          );
          final offItemOptedOut = const DraftMealItem(
            tempId: 'confirm-off-optout',
            name: 'Snack Pontual MarcaBeta',
            brand: 'MarcaBeta',
            barcode: '7899990001112',
            grams: 35,
            kcalPer100g: 460,
            proteinPer100g: 7,
            carbsPer100g: 62,
            fatPer100g: 20,
            source: 'audio_ai',
            nutritionSource: NutritionDataSource.openFoodFacts,
            canSaveAsCustomFood: true,
            saveAsCustomFood: false,
          );

          await notifier.confirmDraftItems(
            items: [webItemDefaultOn, offItemOptedOut],
            mealType: MealType.snack,
            targetDate: DateTime(2026, 6, 15),
          );

          customFoods = await foodRepo.getCustomFoods(includeDeleted: false);
          logs = await logRepo.getLogsForDate('2026-06-15');
          customMap = await container.read(customFoodLookupMapProvider.future);
        });

        addTearDown(() async {
          container.dispose();
          await appDb.close();
        });

        // 1. Only the saveToBase=true item was saved into custom_foods
        expect(customFoods.length, 1);
        final savedCustom = customFoods.single;
        expect(savedCustom.name, 'Creme Proteico MarcaAlfa');

        // 2. Both entries logged in meal_logs; saved item links exact custom foodId, opted-out stays external
        expect(logs.length, 2);
        final savedLog = logs.firstWhere(
          (l) => l.foodName == 'Creme Proteico MarcaAlfa',
        );
        final optedOutLog = logs.firstWhere(
          (l) => l.foodName == 'Snack Pontual MarcaBeta',
        );
        expect(savedLog.foodId, savedCustom.id);
        expect(savedLog.source, 'custom');
        expect(optedOutLog.foodId, isNull);
        expect(optedOutLog.source, 'open_food_facts');

        // 3. Immediately appears in ManualSearchScreen (Meus filter)
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: const ManualSearchScreen(
                initialFilter: FoodSourceFilter.customSimple,
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump();
        expect(find.text('Creme Proteico MarcaAlfa (MarcaAlfa)'), findsOneWidget);
        expect(find.textContaining('Snack Pontual MarcaBeta'), findsNothing);

        // 4. Home MealSectionCard renders blue person icon for saved custom & cyan globe for opted-out OFF
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: MealSectionCard(
                mealType: MealType.snack,
                entries: logs,
                customFoodsById: customMap,
                onAddToMeal: () {},
                onEditEntry: (_) {},
                onDeleteEntry: (_) {},
                onCopyMealTo: () {},
                onSaveAsRecipe: () {},
                onCopyFromOtherDay: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(NutritionSourceHomeIcon), findsNWidgets(2));
        expect(find.byIcon(Icons.person_rounded), findsOneWidget);
        expect(find.byIcon(Icons.public_rounded), findsOneWidget);
      },
    );

    test(
      'Idempotent deduplication: confirming same external item twice by barcode OR normalized name never creates duplicates in custom_foods',
      () async {
        final appDb = await createInMemoryDb();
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
        final notifier = container.read(dailyLogsProvider.notifier);

        // A. Deduplication by barcode
        const eanDraft1 = DraftMealItem(
          tempId: 'ean-1',
          name: 'Bebida Proteica Chocolate',
          brand: 'MarcaDelta',
          barcode: '7891234567890',
          grams: 250,
          kcalPer100g: 68,
          proteinPer100g: 6.0,
          carbsPer100g: 7.5,
          fatPer100g: 1.4,
          source: 'barcode',
          nutritionSource: NutritionDataSource.openFoodFacts,
          canSaveAsCustomFood: true,
        );
        const eanDraft2 = DraftMealItem(
          tempId: 'ean-2',
          name: 'Bebida Proteica Chocolate 250ml',
          brand: 'MarcaDelta',
          barcode: '7891234567890',
          grams: 250,
          kcalPer100g: 68,
          proteinPer100g: 6.0,
          carbsPer100g: 7.5,
          fatPer100g: 1.4,
          source: 'barcode',
          nutritionSource: NutritionDataSource.openFoodFacts,
          canSaveAsCustomFood: true,
        );

        await notifier.confirmDraftItems(
          items: [eanDraft1],
          mealType: MealType.breakfast,
          targetDate: DateTime(2026, 6, 16),
        );
        await notifier.confirmDraftItems(
          items: [eanDraft2],
          mealType: MealType.snack,
          targetDate: DateTime(2026, 6, 16),
        );

        // B. Deduplication by normalized name (without barcode, with accent/casing variance)
        const nameDraft1 = DraftMealItem(
          tempId: 'name-1',
          name: 'Doce de Leite Cremoso MarcaGama',
          grams: 30,
          kcalPer100g: 315,
          proteinPer100g: 6.8,
          carbsPer100g: 55.0,
          fatPer100g: 7.2,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.webSearch,
          canSaveAsCustomFood: true,
        );
        const nameDraft2 = DraftMealItem(
          tempId: 'name-2',
          name: 'doce  de leite cremoso marcagama',
          grams: 45,
          kcalPer100g: 315,
          proteinPer100g: 6.8,
          carbsPer100g: 55.0,
          fatPer100g: 7.2,
          source: 'audio_ai',
          nutritionSource: NutritionDataSource.webSearch,
          canSaveAsCustomFood: true,
        );

        await notifier.confirmDraftItems(
          items: [nameDraft1],
          mealType: MealType.lunch,
          targetDate: DateTime(2026, 6, 16),
        );
        await notifier.confirmDraftItems(
          items: [nameDraft2],
          mealType: MealType.dinner,
          targetDate: DateTime(2026, 6, 16),
        );

        final customs = await foodRepo.getCustomFoods(includeDeleted: false);
        expect(customs.length, 2);

        final logs = await logRepo.getLogsForDate('2026-06-16');
        expect(logs.length, 4);
        final eanLogs = logs.where((l) => l.mealType == MealType.breakfast || l.mealType == MealType.snack).toList();
        expect(eanLogs[0].foodId, isNotNull);
        expect(eanLogs[0].foodId, eanLogs[1].foodId);

        final nameLogs = logs.where((l) => l.mealType == MealType.lunch || l.mealType == MealType.dinner).toList();
        expect(nameLogs[0].foodId, isNotNull);
        expect(nameLogs[0].foodId, nameLogs[1].foodId);
      },
    );
  });

  group('Patch Blocker v1.1.0 — Brand Cascade Hardening & Local CUSTOM Recall', () {
    test(
      'Multi-token (3+ tokens) query failing full OFF search resolves via single reduced 2-token subquery within <= 3s timeout',
      () async {
        final queriedTerms = <String>[];
        final offMockClient = MockClient((request) async {
          final terms = request.url.queryParameters['q'] ??
              request.url.queryParameters['search_terms'] ??
              '';
          queriedTerms.add(terms);
          // Full 4-token query returns 0 hits; reduced 2-token subquery succeeds
          if (terms.split(' ').length >= 3) {
            return http.Response(jsonEncode({'hits': []}), 200);
          }
          return http.Response(
            jsonEncode({
              'hits': [
                {
                  'code': '7891112223334',
                  'product_name_pt': 'Biscoito Recheado MarcaZeta',
                  'brands': 'MarcaZeta',
                  'categories_tags': ['en:biscuits'],
                  'serving_quantity': 30,
                  'nutriments': {
                    'energy-kcal_100g': 470,
                    'proteins_100g': 5.5,
                    'carbohydrates_100g': 69.0,
                    'fat_100g': 19.0,
                  },
                },
              ],
            }),
            200,
          );
        });

        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);
        final offService = OpenFoodFactsService(client: offMockClient);
        final webSearch = _CountingWebSearchService();

        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: offService,
          webSearch: webSearch,
        );

        // Note: isBrandedProduct intentionally FALSE (LLM omitted the flag!)
        final result = await lookup.lookupSingle(
          'biscoito recheado chocolate marcazeta',
          isBrandedProduct: false,
        );

        expect(queriedTerms.length, 2);
        expect(queriedTerms.first, 'biscoito recheado chocolate marcazeta');
        expect(queriedTerms.last, 'biscoito marcazeta');
        expect(webSearch.callCount, 0);
        expect(result.candidates, isNotEmpty);
        expect(result.candidates.first.source, NutritionDataSource.openFoodFacts);
        expect(result.candidates.first.name, contains('Biscoito Recheado MarcaZeta'));
      },
    );

    test(
      'When OFF fails on multi-token branded query even with is_branded_product=false, escalates deterministically to WEB_SEARCH, and after saving to CUSTOM subsequent plural/reversed queries hit Stage 1 with 0 external calls',
      () async {
        var offCalls = 0;
        final offEmptyClient = MockClient((request) async {
          offCalls++;
          return http.Response(jsonEncode({'products': []}), 200);
        });

        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);
        final offService = OpenFoodFactsService(client: offEmptyClient);
        final webSearch = _CountingWebSearchService(
          resultsToReturn: const [
            NutritionLookupCandidate(
              id: 'web_paes_marcakappa',
              name: 'Pães Integrais MarcaKappa',
              brand: 'fabricante.com.br',
              source: NutritionDataSource.webSearch,
              matchScore: 0.84,
              kcalPer100g: 252,
              proteinPer100g: 9.8,
              carbsPer100g: 45.0,
              fatPer100g: 3.6,
              fiberPer100g: 6.2,
              defaultServingG: 50,
            ),
          ],
        );

        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: offService,
          webSearch: webSearch,
        );

        // 1st lookup (not yet in CUSTOM, isBrandedProduct=false): OFF (primary + 1 reduced subquery) -> WEB_SEARCH
        final firstResult = await lookup.lookupSingle(
          'paes integrais artesanais marcakappa',
          isBrandedProduct: false,
        );
        expect(offCalls, 2);
        expect(webSearch.callCount, 1);
        expect(firstResult.candidates.first.source, NutritionDataSource.webSearch);

        // Save the verified WEB_SEARCH item into custom_foods (simulating Confirmar e Registrar default)
        await foodRepo.saveFood(
          FoodItem(
            id: 'custom_marcakappa_1',
            name: 'Pães Integrais MarcaKappa',
            brand: 'MarcaKappa',
            category: 'Meus Alimentos',
            source: FoodSource.custom,
            kcalPer100g: 252,
            proteinPer100g: 9.8,
            carbsPer100g: 45.0,
            fatPer100g: 3.6,
            fiberPer100g: 6.2,
            defaultServingG: 50,
            updatedAt: DateTime.now().toUtc(),
          ),
        );

        // Reset external counters
        offCalls = 0;
        webSearch.callCount = 0;

        // 2nd lookup with irregular singular + reversed token order -> MUST hit CUSTOM locally with 0 network calls!
        final secondResult = await lookup.lookupSingle(
          'marcakappa pao integral',
          isBrandedProduct: true,
          brand: 'MarcaKappa',
        );

        expect(offCalls, 0);
        expect(webSearch.callCount, 0);
        expect(secondResult.candidates, isNotEmpty);
        expect(secondResult.candidates.first.source, NutritionDataSource.custom);
        expect(secondResult.candidates.first.id, 'custom_marcakappa_1');
        expect(secondResult.cascadeTrace, contains('local_custom_hit'));
      },
    );
  });
}
