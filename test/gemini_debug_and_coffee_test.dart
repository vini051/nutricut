import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/gemini_service.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/repositories/food_repository_impl.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';

class _TestSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGeminiApiKey() async =>
      'AIza-secret-test-key-should-never-log';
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

  test(
    'taco_base.json v2 keeps bioavailable 0g carb coffee in SQLite and migrates v1 DB cleanly',
    () async {
      final tempDir =
          await Directory.systemTemp.createTemp('nutricut_coffee_mig_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final dbPath = p.join(tempDir.path, 'legacy_v1.db');

      final legacyDb = await openDatabase(
        dbPath,
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE foods (
              id TEXT PRIMARY KEY, name TEXT NOT NULL, brand TEXT, category TEXT NOT NULL,
              barcode TEXT, source TEXT NOT NULL, kcal_100g REAL NOT NULL, protein_100g REAL NOT NULL,
              carbs_100g REAL NOT NULL, fat_100g REAL NOT NULL, fiber_100g REAL NOT NULL DEFAULT 0,
              default_serving_g REAL NOT NULL DEFAULT 100, default_serving_label TEXT,
              aliases TEXT, normalized_search TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
            );
          ''');
          await db.execute(
            'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);',
          );
          await db.insert('foods', {
            'id': 'taco_164',
            'name': 'Café infusão 10%',
            'category': 'Bebidas',
            'source': 'taco',
            'kcal_100g': 9.0,
            'protein_100g': 0.7,
            'carbs_100g': 1.9,
            'fat_100g': 0.1,
            'fiber_100g': 0.0,
            'default_serving_g': 100,
            'normalized_search': 'cafe infusao 10',
            'updated_at': '2026-01-01T00:00:00Z',
          });
          await db.insert('app_meta', {'key': 'taco_seed_version', 'value': '1'});
        },
      );
      await legacyDb.close();

      final appDb = AppDatabase(
        overrideDbPath: dbPath,
        tacoAssetLoader: () => File('assets/data/taco_base.json').readAsString(),
      );
      addTearDown(appDb.close);

      final foodRepo = FoodRepositoryImpl(appDb);
      final coffee = await foodRepo.findById('taco_164');
      expect(coffee, isNotNull);
      expect(coffee!.kcalPer100g, 2.0);
      expect(coffee.proteinPer100g, 0.1);
      expect(coffee.carbsPer100g, 0.0);
      expect(coffee.fatPer100g, 0.0);

      final tea = await foodRepo.findById('taco_166');
      expect(tea, isNotNull);
      expect(tea!.carbsPer100g, 0.0);
    },
  );

  test(
    'NutritionLookupService prioritizes CUSTOM > TACO > OPEN_FOOD_FACTS and degrades gracefully on timeout/offline',
    () async {
      final appDb = await createInMemoryDb();
      addTearDown(appDb.close);

      final foodRepo = FoodRepositoryImpl(appDb);
      await foodRepo.saveFood(
        FoodItem(
          id: 'custom_whey_1',
          name: 'Whey Concentrado Minha Marca',
          brand: 'MinhaMarca',
          category: 'Suplementos',
          source: FoodSource.custom,
          kcalPer100g: 410,
          proteinPer100g: 80,
          carbsPer100g: 8,
          fatPer100g: 6,
          defaultServingG: 30,
          updatedAt: DateTime.utc(2026, 12, 28),
        ),
      );

      // 1. Mock Open Food Facts returning a Brazilian branded product
      final offSuccessClient = MockClient((request) async {
        expect(request.url.host, 'br.openfoodfacts.org');
        expect(request.url.path, '/cgi/search.pl');
        return http.Response(
          jsonEncode({
            'products': [
              {
                'code': '7891025112345',
                'product_name_pt': 'Bebida Láctea YoPRO Morango 15g',
                'brands': 'Danone',
                'serving_quantity': 250,
                'serving_size': '1 unidade (250ml)',
                'nutriments': {
                  'energy-kcal_100g': 56.0,
                  'proteins_100g': 6.0,
                  'carbohydrates_100g': 5.2,
                  'fat_100g': 0.0,
                  'fiber_100g': 0.0,
                },
              },
            ],
          }),
          200,
        );
      });

      final lookup = NutritionLookupService(
        foodRepo: foodRepo,
        openFoodFacts: OpenFoodFactsService(client: offSuccessClient),
      );

      final batch = await lookup.lookupBatch([
        'whey concentrado',
        'cafe preto puro',
        'yopro morango danone',
      ]);

      final results = batch['results'] as List<dynamic>;
      expect(results.length, 3);

      // Query 1: CUSTOM appears before TACO
      final wheyCandidates =
          (results[0] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(wheyCandidates, isNotEmpty);
      expect((wheyCandidates.first as Map<String, dynamic>)['source'], 'CUSTOM');
      expect(
        wheyCandidates.any((c) => (c as Map<String, dynamic>)['source'] == 'TACO'),
        isTrue,
      );

      // Query 2: Coffee resolved cleanly from TACO with 0g carbs
      final coffeeCandidates =
          (results[1] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(coffeeCandidates, isNotEmpty);
      final topCoffee = coffeeCandidates.first as Map<String, dynamic>;
      expect(topCoffee['source'], 'TACO');
      expect(topCoffee['carbs_per_100g'], 0.0);
      expect(topCoffee['kcal_per_100g'], 2.0);

      // Query 3: Branded product resolved from Open Food Facts Brasil
      final yoproCandidates =
          (results[2] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(
        yoproCandidates.any(
          (c) => (c as Map<String, dynamic>)['source'] == 'OPEN_FOOD_FACTS',
        ),
        isTrue,
      );

      // 2. Timeout / offline resilience: slow Open Food Facts never crashes or blocks
      final slowClient = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return http.Response('{}', 200);
      });
      final offlineLookup = NutritionLookupService(
        foodRepo: foodRepo,
        openFoodFacts: OpenFoodFactsService(client: slowClient),
        openFoodFactsTimeout: const Duration(milliseconds: 40),
      );

      final resilient = await offlineLookup.lookupBatch([
        'yopro morango danone',
        'arroz branco cozido',
      ]);
      final resList = resilient['results'] as List<dynamic>;
      expect(resList.length, 2);
      // Local TACO still succeeds cleanly while timed-out OFF gracefully yields empty list
      final riceCandidates =
          (resList[1] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(riceCandidates, isNotEmpty);
      expect((riceCandidates.first as Map<String, dynamic>)['source'], 'TACO');
    },
  );

  test(
    'GeminiService Agentic RAG preserves exact thoughtSignature verbatim, cleans System Prompt, and extracts verbatim_transcript + source',
    () async {
      final appDb = await createInMemoryDb();
      addTearDown(appDb.close);

      final store = GeminiDebugLogStore();
      final foodRepo = FoodRepositoryImpl(appDb);
      final offMock = OpenFoodFactsService(
        client: MockClient((_) async => http.Response('{"products":[]}', 200)),
      );
      final lookupService = NutritionLookupService(
        foodRepo: foodRepo,
        openFoodFacts: offMock,
      );

      // 640-character realistic Gemini 3.5 opaque thoughtSignature
      final rawThoughtSig = List.filled(64, 'SIG35AUTHX').join();
      expect(rawThoughtSig.length, 640);

      final capturedBodies = <Map<String, dynamic>>[];
      var callCount = 0;

      final geminiMock = MockClient((request) async {
        callCount++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        capturedBodies.add(body);

        if (callCount == 1) {
          // Turn 1: Gemini 3.5 emits thinking part + functionCall with thoughtSignature
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {
                        'thought': true,
                        'text': 'Vou consultar café preto e peito de frango na base.',
                      },
                      {
                        'functionCall': {
                          'id': 'call_nutri_001',
                          'name': 'lookup_nutrition_data',
                          'args': {
                            'queries': [
                              'cafe preto puro',
                              'peito de frango grelhado',
                            ],
                          },
                        },
                        'thoughtSignature': rawThoughtSig,
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }

        // Turn 2: Gemini returns final structured JSON with verbatim_transcript & per-item source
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
                            'Tomei 180ml de café preto puro e comi 150g de peito de frango grelhado',
                        'suggested_meal_type': 'lunch',
                        'items': [
                          {
                            'name': 'Café preto puro / coado / infusão sem açúcar',
                            'estimated_grams': 180,
                            'household_measure': '1 xícara grande (180ml)',
                            'source': 'TACO',
                            'kcal_per_100g': 2.0,
                            'protein_per_100g': 0.1,
                            'carbs_per_100g': 0.0,
                            'fat_per_100g': 0.0,
                            'fiber_per_100g': 0.0,
                          },
                          {
                            'name': 'Peito de frango grelhado',
                            'estimated_grams': 150,
                            'household_measure': '1 filé médio (150g)',
                            'source': 'TACO',
                            'kcal_per_100g': 159.0,
                            'protein_per_100g': 32.0,
                            'carbs_per_100g': 0.0,
                            'fat_per_100g': 2.5,
                            'fiber_per_100g': 0.0,
                          },
                        ],
                      }),
                      'thoughtSignature': rawThoughtSig,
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
        nutritionLookup: lookupService,
        client: geminiMock,
        debugLogStore: store,
      );

      final result = await service.parseAudioMeal(
        audioBytes: Uint8List.fromList(List.filled(128, 7)),
        model: 'gemini-3.5-flash-lite',
      );

      expect(callCount, 2);

      // 1. Verify System Prompt has ZERO hardcoded food rules and declares tool + schema order
      final turn1 = capturedBodies[0];
      final sysText =
          ((((turn1['system_instruction'] as Map)['parts'] as List).first
                  as Map)['text']
              as String);
      expect(sysText, contains('lookup_nutrition_data'));
      expect(sysText, contains('CUSTOM'));
      expect(sysText, contains('1/4'));
      expect(sysText.toLowerCase(), isNot(contains('polissacarídeos')));
      expect(sysText.toLowerCase(), isNot(contains('café preto')));

      final schema =
          (turn1['generationConfig'] as Map)['responseSchema'] as Map;
      final propKeys = (schema['properties'] as Map).keys.toList();
      expect(propKeys.first, 'verbatim_transcript');
      expect((schema['propertyOrdering'] as List).first, 'verbatim_transcript');

      // 2. Verify Turn 2 preserved exact 640-char thoughtSignature verbatim in contents!
      final turn2 = capturedBodies[1];
      final turn2Contents = turn2['contents'] as List<dynamic>;
      expect(turn2Contents.length, 3);

      final modelContent = turn2Contents[1] as Map<String, dynamic>;
      expect(modelContent['role'], 'model');
      final modelParts = modelContent['parts'] as List<dynamic>;
      final fcPart = modelParts[1] as Map<String, dynamic>;
      expect(fcPart['thoughtSignature'], rawThoughtSig);

      // Verify Turn 2 functionResponse carries id + real TACO candidates
      final toolRespContent = turn2Contents[2] as Map<String, dynamic>;
      final fnResp =
          ((toolRespContent['parts'] as List).first as Map)['functionResponse']
              as Map<String, dynamic>;
      expect(fnResp['name'], 'lookup_nutrition_data');
      expect(fnResp['id'], 'call_nutri_001');
      final fnResults = (fnResp['response'] as Map)['results'] as List;
      expect(fnResults.length, 2);

      // 3. Verify parsed output domain model
      expect(
        result.verbatimTranscript,
        'Tomei 180ml de café preto puro e comi 150g de peito de frango grelhado',
      );
      expect(result.items.length, 2);
      expect(result.items[0].nutritionSource, NutritionDataSource.taco);
      expect(result.items[0].carbs, 0.0);

      // 4. Verify Debug Log Inspector captured verbatimTranscript, tool trace,
      // and redacted thoughtSignature ONLY in UI display copy (never API key!)
      expect(store.length, 1);
      final log = store.entries.first;
      expect(log.verbatimTranscript, result.verbatimTranscript);
      expect(log.toolTraces.length, 1);
      expect(log.toolTraces.first.toolName, 'lookup_nutrition_data');
      expect(
        log.rawResponseBody,
        contains('[thoughtSignature omitida na UI - 640 chars]'),
      );
      expect(log.rawResponseBody, isNot(contains(rawThoughtSig)));
      expect(
        log.requestPayloadJson,
        contains('[thoughtSignature omitida na UI - 640 chars]'),
      );
      expect(log.requestPayloadJson, isNot(contains('AIza-secret-test-key')));
    },
  );

  test(
    'GeminiDebugLogStore strictly operates as 10-slot FIFO ring buffer displayed newest-first',
    () {
      final store = GeminiDebugLogStore();

      for (var i = 1; i <= 12; i++) {
        store.add(
          GeminiDebugLogEntry(
            id: 'log-$i',
            timestamp: DateTime.utc(2026, 12, 28, 12, 0, i),
            operation: 'audio_meal',
            model: 'gemini-3.5-flash-lite',
            endpoint: 'https://example.test',
            verbatimTranscript: 'Fala #$i',
            requestPayloadJson: '{}',
            statusCode: 200,
            durationMs: 100 + i,
          ),
        );
      }

      // 11th evicted log-1, 12th evicted log-2 -> 10 remaining: log-12 .. log-3
      expect(store.length, 10);
      expect(store.entries.first.id, 'log-12');
      expect(store.entries.last.id, 'log-3');
      expect(store.entries.any((e) => e.id == 'log-1'), isFalse);
      expect(store.entries.any((e) => e.id == 'log-2'), isFalse);
    },
  );
}
