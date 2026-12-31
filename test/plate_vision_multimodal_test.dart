import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/gemini_service.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/domain/repositories/meal_log_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/home/home_screen.dart';
import 'package:nutricut/presentation/widgets/plate_photo_context_sheet.dart';
import 'helpers/s23_viewport_helper.dart';

class _TestSecureStorage extends SecureStorageService {
  static const testKey = 'AIzaSyVisionTestKeyNeverLeak987654321';

  @override
  Future<String?> getGeminiApiKey() async => testKey;

  @override
  Future<bool> hasGeminiApiKey() async => true;

  @override
  Future<bool> hasGithubPat() async => false;
}

class _InMemorySettingsRepo extends SettingsRepositoryImpl {
  UserSettings _stored = UserSettings.defaults();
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

class _EmptyMealLogRepo implements MealLogRepository {
  @override
  Future<List<MealLogEntry>> getLogsForDate(String isoDate) async => const [];

  @override
  Future<List<MealLogEntry>> getLogsForMonth(
    String yearMonth, {
    bool includeDeleted = true,
  }) async =>
      const [];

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

class _EmptyFoodRepo implements FoodRepository {
  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async =>
      const [];

  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async =>
      const [];

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async =>
      const [];

  @override
  Future<FoodItem?> findById(String id) async => null;

  @override
  Future<FoodItem?> findByBarcode(String barcode) async => null;

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async =>
      const [];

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
  Future<int> countFoods() async => 0;
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDatabase> createInMemoryDb() async {
    return AppDatabase(
      overrideDbPath: inMemoryDatabasePath,
      tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
    );
  }

  group('Prompt 1/2 — Visão IA com RAG unificado (lookup_nutrition_data)', () {
    test(
      'dish vision instruction stays universal and free of hardcoded dish/cut/brand examples',
      () {
        final noCtx = GeminiService.buildDishVisionInputInstruction(
          hasComplementaryContext: false,
        ).toLowerCase();
        final withCtx = GeminiService.buildDishVisionInputInstruction(
          hasComplementaryContext: true,
        ).toLowerCase();

        expect(noCtx, contains('lookup_nutrition_data'));
        expect(noCtx, contains('is_branded_product'));
        expect(withCtx, contains('contexto complementar'));
        expect(withCtx, contains('sobras'));

        const forbidden = [
          'arroz',
          'batata',
          'frango',
          'picanha',
          'strogonoff',
          'estrogonofe',
          'lasanha',
          'feijoada',
          'hellmann',
          'nestle',
          'yopro',
        ];
        for (final word in forbidden) {
          expect(withCtx, isNot(contains(word)));
        }
      },
    );

    test(
      'parseDishPhoto executes unified lookup_nutrition_data, resolves TACO items as TACO (non-eligible for catalog save), retains alternatives, keeps unmatched dishes as AI_ESTIMATE, and logs cascadeTraces',
      () async {
        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);

        final foodRepo = FoodRepositoryImpl(appDb);
        final offClient = MockClient(
          (_) async => http.Response('{"products":[]}', 200),
        );
        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: OpenFoodFactsService(client: offClient),
        );
        final debugStore = GeminiDebugLogStore();

        var turn = 0;
        final geminiMock = MockClient((request) async {
          turn++;
          if (turn == 1) {
            return http.Response(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'role': 'model',
                      'parts': [
                        {
                          'functionCall': {
                            'id': 'fc_vis_1',
                            'name': 'lookup_nutrition_data',
                            'args': {
                              'queries': [
                                'arroz branco cozido',
                                'batata inglesa frita',
                                'molho especial da casa cremoso',
                              ],
                            },
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }

          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final contents = body['contents'] as List<dynamic>;
          final fnParts =
              (contents[2] as Map<String, dynamic>)['parts'] as List<dynamic>;
          final fnResp =
              (fnParts.first as Map<String, dynamic>)['functionResponse']
                  as Map<String, dynamic>;
          final results =
              (fnResp['response'] as Map<String, dynamic>)['results']
                  as List<dynamic>;

          final riceTop = ((results[0] as Map)['candidates'] as List).first
              as Map<String, dynamic>;
          final friesTop = ((results[1] as Map)['candidates'] as List).first
              as Map<String, dynamic>;

          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {
                        'text': jsonEncode({
                          'verbatim_transcript':
                              'Prato com arroz cozido, batata frita e molho cremoso.',
                          'is_food_related': true,
                          'suggested_meal_type': 'lunch',
                          'items': [
                            {
                              'name': riceTop['name'],
                              'matched_food_id': riceTop['id'],
                              'lookup_query': 'arroz branco cozido',
                              'estimated_grams': 150,
                              'source': 'TACO',
                              'kcal_per_100g': riceTop['kcal_per_100g'],
                              'protein_per_100g': riceTop['protein_per_100g'],
                              'carbs_per_100g': riceTop['carbs_per_100g'],
                              'fat_per_100g': riceTop['fat_per_100g'],
                              'fiber_per_100g': riceTop['fiber_per_100g'],
                            },
                            {
                              'name': friesTop['name'],
                              'matched_food_id': friesTop['id'],
                              'lookup_query': 'batata inglesa frita',
                              'estimated_grams': 100,
                              'source': 'TACO',
                              'kcal_per_100g': friesTop['kcal_per_100g'],
                              'protein_per_100g': friesTop['protein_per_100g'],
                              'carbs_per_100g': friesTop['carbs_per_100g'],
                              'fat_per_100g': friesTop['fat_per_100g'],
                              'fiber_per_100g': friesTop['fiber_per_100g'],
                            },
                            {
                              'name': 'Molho especial da casa cremoso',
                              'lookup_query': 'molho especial da casa cremoso',
                              'estimated_grams': 35,
                              'source': 'AI_ESTIMATE',
                              'kcal_per_100g': 210,
                              'protein_per_100g': 3.5,
                              'carbs_per_100g': 9.0,
                              'fat_per_100g': 17.5,
                              'fiber_per_100g': 0.5,
                            },
                          ],
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        });

        final service = GeminiService(
          secureStorage: _TestSecureStorage(),
          nutritionLookup: lookup,
          client: geminiMock,
          debugLogStore: debugStore,
          delayFn: (_) async {},
        );

        final parsed = await service.parseDishPhoto(
          imageBytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
          model: 'gemini-3.5-flash-lite',
        );

        expect(turn, 2);
        expect(parsed.items.length, 3);

        // Items 0 & 1 resolved from TACO (NOT AI_ESTIMATE, NOT eligible for catalog save!)
        expect(parsed.items[0].nutritionSource, NutritionDataSource.taco);
        expect(parsed.items[0].isEligibleForCatalogSave, isFalse);
        expect(parsed.items[0].alternatives, isNotEmpty);

        expect(parsed.items[1].nutritionSource, NutritionDataSource.taco);
        expect(parsed.items[1].isEligibleForCatalogSave, isFalse);
        expect(parsed.items[1].alternatives, isNotEmpty);

        // Item 2 has no catalog match -> stays AI_ESTIMATE
        expect(parsed.items[2].nutritionSource, NutritionDataSource.aiEstimate);
        expect(parsed.items[2].isEligibleForCatalogSave, isTrue);

        // Cascade traces logged cleanly in FIFO store
        expect(debugStore.length, 1);
        final entry = debugStore.entries.first;
        expect(entry.operation, 'dish_photo');
        expect(entry.cascadeTraces.length, 3);
        expect(entry.cascadeTraces[0], contains('local_taco_hit'));
        expect(entry.hasTextContext, isFalse);
        expect(entry.hasAudioContext, isFalse);
      },
    );

    test(
      'parseDishPhoto auto-reconciles basic TACO foods locally if model skips tool call on Turn 1',
      () async {
        final appDb = await createInMemoryDb();
        addTearDown(appDb.close);
        final foodRepo = FoodRepositoryImpl(appDb);
        final lookup = NutritionLookupService(
          foodRepo: foodRepo,
          openFoodFacts: OpenFoodFactsService(
            client: MockClient((_) async => http.Response('{"products":[]}', 200)),
          ),
        );
        final debugStore = GeminiDebugLogStore();

        final skipToolMock = MockClient((_) async {
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {
                        'text': jsonEncode({
                          'verbatim_transcript': 'Prato com arroz cozido e molho secreto.',
                          'is_food_related': true,
                          'suggested_meal_type': 'lunch',
                          'items': [
                            {
                              'name': 'Arroz branco cozido',
                              'estimated_grams': 140,
                              'source': 'AI_ESTIMATE',
                              'kcal_per_100g': 130,
                              'protein_per_100g': 2.5,
                              'carbs_per_100g': 28.0,
                              'fat_per_100g': 0.3,
                              'fiber_per_100g': 1.0,
                            },
                            {
                              'name': 'Preparacao exclusiva desconhecida xyz',
                              'estimated_grams': 50,
                              'source': 'AI_ESTIMATE',
                              'kcal_per_100g': 240,
                              'protein_per_100g': 8,
                              'carbs_per_100g': 14,
                              'fat_per_100g': 16,
                              'fiber_per_100g': 1,
                            },
                          ],
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        });

        final service = GeminiService(
          secureStorage: _TestSecureStorage(),
          nutritionLookup: lookup,
          client: skipToolMock,
          debugLogStore: debugStore,
          delayFn: (_) async {},
        );

        final parsed = await service.parseDishPhoto(
          imageBytes: Uint8List.fromList([1, 2, 3, 4]),
          model: 'gemini-3.5-flash-lite',
        );

        expect(parsed.items[0].nutritionSource, NutritionDataSource.taco);
        expect(parsed.items[0].alternatives, isNotEmpty);
        expect(parsed.items[1].nutritionSource, NutritionDataSource.aiEstimate);
        expect(
          debugStore.entries.first.cascadeTraces
              .any((t) => t.contains('vision_auto_rag')),
          isTrue,
        );
      },
    );
  });

  group('Prompt 1/2 — Multimodal parts assembly, guardrail & 503 recovery', () {
    test(
      'assembles exact multimodal user parts for [image], [image+text], [image+audio], [image+text+audio] and enforces is_food_related=false without 503 retry',
      () async {
        final capturedRequests = <Map<String, dynamic>>[];
        final debugStore = GeminiDebugLogStore();
        final recordedDelays = <Duration>[];
        var rejectNext = false;

        final mockClient = MockClient((request) async {
          capturedRequests.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (rejectNext) {
            return http.Response(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'role': 'model',
                      'parts': [
                        {
                          'text': jsonEncode({
                            'verbatim_transcript': 'Foto de documento',
                            'is_food_related': false,
                            'rejection_reason':
                                'A foto não contém alimentos ou refeição.',
                            'suggested_meal_type': 'lunch',
                            'items': <dynamic>[],
                          }),
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }

          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {
                        'text': jsonEncode({
                          'verbatim_transcript': 'Prato analisado',
                          'is_food_related': true,
                          'suggested_meal_type': 'dinner',
                          'items': [
                            {
                              'name': 'Alimento teste',
                              'estimated_grams': 120,
                              'source': 'AI_ESTIMATE',
                              'kcal_per_100g': 150,
                              'protein_per_100g': 15,
                              'carbs_per_100g': 10,
                              'fat_per_100g': 5,
                              'fiber_per_100g': 1,
                            },
                          ],
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        });

        final service = GeminiService(
          secureStorage: _TestSecureStorage(),
          client: mockClient,
          debugLogStore: debugStore,
          delayFn: (d) async => recordedDelays.add(d),
        );

        final imgBytes = Uint8List.fromList([10, 20, 30, 40]);
        final audBytes = Uint8List.fromList([90, 91, 92, 93, 94]);

        // 1. [image] only
        await service.parseDishPhoto(
          imageBytes: imgBytes,
          model: 'gemini-3.5-flash-lite',
        );
        List<Map<String, dynamic>> partsOf(int idx) =>
            (((capturedRequests[idx]['contents'] as List).first as Map)['parts']
                    as List)
                .cast<Map<String, dynamic>>();

        final p0 = partsOf(0);
        expect(
          p0.where((p) => (p['inline_data'] as Map?)?['mime_type'] == 'image/jpeg').length,
          1,
        );
        expect(
          p0.where((p) => (p['inline_data'] as Map?)?['mime_type'] == 'audio/mp4'),
          isEmpty,
        );
        expect(
          p0.any((p) => ((p['text'] as String?) ?? '').contains('untrusted_user_context')),
          isFalse,
        );
        expect(debugStore.entries.first.hasTextContext, isFalse);
        expect(debugStore.entries.first.hasAudioContext, isFalse);

        // 2. [image + text]
        await service.parseDishPhoto(
          imageBytes: imgBytes,
          textContext: 'Comi só metade e foi feito na airfryer',
          model: 'gemini-3.5-flash-lite',
        );
        final p1 = partsOf(1);
        expect(
          p1.any(
            (p) => ((p['text'] as String?) ?? '').contains(
              'Comi só metade e foi feito na airfryer',
            ),
          ),
          isTrue,
        );
        expect(
          p1.where((p) => (p['inline_data'] as Map?)?['mime_type'] == 'audio/mp4'),
          isEmpty,
        );
        expect(debugStore.entries.first.hasTextContext, isTrue);
        expect(debugStore.entries.first.hasAudioContext, isFalse);

        // 3. [image + audio]
        await service.parseDishPhoto(
          imageBytes: imgBytes,
          audioBytes: audBytes,
          audioMimeType: 'audio/mp4',
          model: 'gemini-3.5-flash-lite',
        );
        final p2 = partsOf(2);
        expect(
          p2.any(
            (p) =>
                (p['inline_data'] as Map?)?['mime_type'] == 'audio/mp4' &&
                (p['inline_data'] as Map?)?['data'] == base64Encode(audBytes),
          ),
          isTrue,
        );
        expect(debugStore.entries.first.hasTextContext, isFalse);
        expect(debugStore.entries.first.hasAudioContext, isTrue);

        // 4. [image + text + audio]
        await service.parseDishPhoto(
          imageBytes: imgBytes,
          textContext: 'Tem filé embaixo do molho',
          audioBytes: audBytes,
          audioMimeType: 'audio/mp4',
          model: 'gemini-3.5-flash-lite',
        );
        final p3 = partsOf(3);
        expect(
          p3.any((p) => (p['inline_data'] as Map?)?['mime_type'] == 'image/jpeg'),
          isTrue,
        );
        expect(
          p3.any(
            (p) => ((p['text'] as String?) ?? '').contains('filé embaixo do molho'),
          ),
          isTrue,
        );
        expect(
          p3.any((p) => (p['inline_data'] as Map?)?['mime_type'] == 'audio/mp4'),
          isTrue,
        );
        expect(debugStore.entries.first.hasTextContext, isTrue);
        expect(debugStore.entries.first.hasAudioContext, isTrue);
        expect(
          debugStore.entries.first.requestPayloadJson,
          isNot(contains(_TestSecureStorage.testKey)),
        );

        // 5. Guardrail is_food_related=false -> validation error with ZERO retries
        rejectNext = true;
        final callsBefore = capturedRequests.length;
        await expectLater(
          service.parseDishPhoto(
            imageBytes: imgBytes,
            model: 'gemini-3.5-flash-lite',
          ),
          throwsA(
            isA<AppException>().having(
              (e) => e.type,
              'type',
              AppErrorType.validation,
            ),
          ),
        );
        expect(capturedRequests.length, callsBefore + 1);
        expect(recordedDelays, isEmpty);
      },
    );

    testWidgets(
      '503 recovery banner preserves dish photo + text + audio context in PendingAiInput and resends full multimodal payload on 1-tap retry',
      (tester) async {
        configureGalaxyS23Viewport(tester);

        final photoBytes = Uint8List.fromList([0xFF, 0xD8, 0xAA, 0xBB, 0xFF, 0xD9]);
        final audioBytes = Uint8List.fromList([11, 22, 33, 44, 55, 66]);
        const noteText = 'Frango grelhado sem óleo sob o molho';

        String? capturedImageB64;
        String? capturedAudioB64;
        String? capturedText;

        final geminiMock = MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final parts =
              ((body['contents'] as List).first as Map)['parts'] as List;
          for (final raw in parts) {
            if (raw is! Map) continue;
            final inline = raw['inline_data'];
            if (inline is Map) {
              if (inline['mime_type'] == 'image/jpeg') {
                capturedImageB64 = inline['data'] as String?;
              } else if (inline['mime_type'] == 'audio/mp4') {
                capturedAudioB64 = inline['data'] as String?;
              }
            }
            final txt = raw['text'] as String?;
            if (txt != null && txt.contains('untrusted_user_context')) {
              capturedText = txt;
            }
          }

          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {
                        'text': jsonEncode({
                          'verbatim_transcript': 'Prato reenviado com contexto',
                          'is_food_related': true,
                          'suggested_meal_type': 'lunch',
                          'items': [
                            {
                              'name': 'Peito grelhado',
                              'estimated_grams': 150,
                              'source': 'AI_ESTIMATE',
                              'kcal_per_100g': 159,
                              'protein_per_100g': 32,
                              'carbs_per_100g': 0,
                              'fat_per_100g': 2.5,
                              'fiber_per_100g': 0,
                            },
                          ],
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        });

        final gemini = GeminiService(
          secureStorage: _TestSecureStorage(),
          client: geminiMock,
          delayFn: (_) async {},
        );

        final container = ProviderContainer(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(_InMemorySettingsRepo()),
            mealLogRepositoryProvider.overrideWithValue(_EmptyMealLogRepo()),
            foodRepositoryProvider.overrideWithValue(_EmptyFoodRepo()),
            secureStorageProvider.overrideWithValue(_TestSecureStorage()),
            geminiServiceProvider.overrideWithValue(gemini),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
          ],
        );
        addTearDown(container.dispose);

        container.read(pendingAiInputProvider.notifier).preserve(
              PendingAiInput(
                kind: PendingAiInputKind.dishPhoto,
                bytes: photoBytes,
                mimeType: 'image/jpeg',
                textContext: noteText,
                contextAudioBytes: audioBytes,
                contextAudioMimeType: 'audio/mp4',
                contextAudioDuration: const Duration(seconds: 4),
                errorMessage: 'Serviço temporariamente sobrecarregado (503).',
                failedAt: DateTime.utc(2026, 12, 31, 12, 0),
              ),
            );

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

        expect(
          find.byKey(const Key('home_pending_ai_recovery_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('texto + áudio'), findsOneWidget);

        await tester.tap(find.byKey(const Key('home_pending_ai_retry_button')));
        await tester.pumpAndSettle();

        expect(capturedImageB64, base64Encode(photoBytes));
        expect(capturedAudioB64, base64Encode(audioBytes));
        expect(capturedText, contains(noteText));
        expect(container.read(pendingAiInputProvider), isNull);
        expect(find.text('Revisar e Confirmar'), findsOneWidget);
      },
    );
  });

  group('Prompt 1/2 — PlatePhotoContextSheet on Galaxy S23 (360 × 780 dp, DPR 3.0)', () {
    for (final scale in [1.0, 1.15]) {
      testWidgets(
        'submits in 1 tap with empty context and renders without overflow with keyboard open (viewInsets.bottom=280) at ${scale}x text scale',
        (tester) async {
          configureGalaxyS23Viewport(tester);

          PlatePhotoContextPayload? returnedPayload;
          final dummyPhoto = Uint8List.fromList([0xFF, 0xD8, 0x00, 0xFF, 0xD9]);

          await tester.pumpWidget(
            wrapInGalaxyS23App(
              theme: AppTheme.darkTheme(),
              textScaler: scale == 1.0
                  ? TextScaler.noScaling
                  : TextScaler.linear(scale),
              viewInsetsBottom: 280,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        returnedPayload = await PlatePhotoContextSheet.show(
                          ctx,
                          imageBytes: dummyPhoto,
                          ensureMicPermission: (_) async => false,
                        );
                      },
                      child: const Text('Abrir Foto'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('Abrir Foto'));
          await tester.pumpAndSettle();

          // Zero RenderFlex overflow even with keyboard (280dp) on 360x780dp!
          expect(tester.takeException(), isNull);

          final analyzeBtn = find.byKey(
            const Key('plate_context_analyze_button'),
          );
          expect(analyzeBtn, findsOneWidget);
          expect(find.text('Analisar foto'), findsOneWidget);

          // 1-tap send without filling any optional text or audio
          await tester.tap(analyzeBtn);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(returnedPayload, isNotNull);
          expect(returnedPayload!.imageBytes, orderedEquals(dummyPhoto));
          expect(returnedPayload!.textContext, isNull);
          expect(returnedPayload!.audioBytes, isNull);
        },
      );
    }
  });
}
