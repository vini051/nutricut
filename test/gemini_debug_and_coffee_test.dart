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
import 'package:nutricut/data/remote/web_nutrition_search_service.dart';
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
    'taco_base.json v3 keeps bioavailable 0g carb coffee & tea in SQLite and migrates v1 DB cleanly',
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
      // Official UNICAMP TACO #471 ("Café, infusão 10%") carries bioavailable 0g carb macros
      final coffee = await foodRepo.findById('taco_471');
      expect(coffee, isNotNull);
      expect(coffee!.kcalPer100g, 2.0);
      expect(coffee.proteinPer100g, 0.1);
      expect(coffee.carbsPer100g, 0.0);
      expect(coffee.fatPer100g, 0.0);

      // Unsweetened teas (TACO #475/#476/#477 + complementary green/chamomile tea)
      final mateTea = await foodRepo.findById('taco_476');
      expect(mateTea, isNotNull);
      expect(mateTea!.carbsPer100g, 0.0);

      final genericTea = await foodRepo.findById('taco_ext_036');
      expect(genericTea, isNotNull);
      expect(genericTea!.carbsPer100g, 0.0);
    },
  );

  test(
    'NutritionLookupService resolves "jabuticaba com casca" from TACO without wasting OFF/Web calls and obeys 5-tier cascade',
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

      final offQueriedTerms = <String>[];
      final offClient = MockClient((request) async {
        expect(request.url.host, 'br.openfoodfacts.org');
        expect(request.url.path, '/cgi/search.pl');
        final term = request.url.queryParameters['search_terms'] ?? '';
        offQueriedTerms.add(term);
        if (term.toLowerCase().contains('yopro')) {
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
        }
        return http.Response('{"products":[]}', 200);
      });

      final webSearchRequests = <Map<String, dynamic>>[];
      final webSearchClient = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        webSearchRequests.add(body);
        // Must NEVER include responseMimeType or functionDeclarations (avoids Gemini 3.5 de-grounding!)
        final genCfg = body['generationConfig'] as Map<String, dynamic>? ?? {};
        expect(genCfg.containsKey('responseMimeType'), isFalse);
        expect(genCfg.containsKey('responseSchema'), isFalse);
        expect(body['tools'], [
          {'google_search': <String, dynamic>{}},
        ]);

        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {
                      'text': '''
Com base na TBCA (USP):
```json
{"found": true, "name": "Kombucha", "source_reference": "TBCA/USP", "kcal_per_100g": 13.0, "protein_per_100g": 0.0, "carbs_per_100g": 3.2, "fat_per_100g": 0.0, "fiber_per_100g": 0.0, "default_serving_g": 300}
```
''',
                    },
                  ],
                },
                'groundingMetadata': {
                  'webSearchQueries': ['kombucha tabela nutricional tbca'],
                  'groundingChunks': [
                    {
                      'web': {
                        'uri': 'https://www.tbca.net.br/base-dados/int_composicao_alimentos.php',
                        'title': 'tbca.net.br',
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
        );
      });

      final lookup = NutritionLookupService(
        foodRepo: foodRepo,
        openFoodFacts: OpenFoodFactsService(client: offClient),
        webSearch: GeminiWebNutritionSearchService(
          secureStorage: _TestSecureStorage(),
          client: webSearchClient,
        ),
      );

      final batch = await lookup.lookupBatch([
        'jabuticaba com casca',
        'whey concentrado',
        'cafe preto puro',
        'yopro morango danone',
        'tacaca artesanal',
        'kombucha artesanal',
      ], model: 'gemini-3.5-flash-lite');

      final results = batch['results'] as List<dynamic>;
      expect(results.length, 6);

      // Query 0: "jabuticaba com casca" -> "Jabuticaba, crua" with source: TACO (ZERO external calls!)
      final jabuCandidates =
          (results[0] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(jabuCandidates, isNotEmpty);
      final topJabu = jabuCandidates.first as Map<String, dynamic>;
      expect(topJabu['name'], 'Jabuticaba, crua');
      expect(topJabu['source'], 'TACO');
      expect(
        offQueriedTerms.any((t) => t.toLowerCase().contains('jabuticaba')),
        isFalse,
      );

      // Query 1: Unified local retrieval returns BOTH CUSTOM and TACO with match_score
      final wheyCandidates =
          (results[1] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(wheyCandidates, isNotEmpty);
      expect(
        wheyCandidates.any((c) => (c as Map<String, dynamic>)['source'] == 'CUSTOM'),
        isTrue,
      );
      expect(
        wheyCandidates.any((c) => (c as Map<String, dynamic>)['source'] == 'TACO'),
        isTrue,
      );
      for (final c in wheyCandidates.cast<Map<String, dynamic>>()) {
        expect(c['match_score'], isA<num>());
      }

      // Query 2: Coffee resolved cleanly from TACO with 0g carbs
      final coffeeCandidates =
          (results[2] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(coffeeCandidates, isNotEmpty);
      final topCoffee = coffeeCandidates.first as Map<String, dynamic>;
      expect(topCoffee['source'], 'TACO');
      expect(topCoffee['carbs_per_100g'], 0.0);
      expect(topCoffee['kcal_per_100g'], 2.0);

      // Query 3: Branded product resolved from Open Food Facts Brasil (no web search triggered!)
      final yoproCandidates =
          (results[3] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(
        yoproCandidates.any(
          (c) => (c as Map<String, dynamic>)['source'] == 'OPEN_FOOD_FACTS',
        ),
        isTrue,
      );

      // Query 4: Regional dish present in official TACO (#550 "Tacacá").
      // Descriptive noise ("artesanal") must not weaken the local match nor
      // burn a paid grounding call.
      final tacacaCandidates =
          (results[4] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(tacacaCandidates, isNotEmpty);
      final topTacaca = tacacaCandidates.first as Map<String, dynamic>;
      expect(topTacaca['name'], 'Tacacá');
      expect(topTacaca['source'], 'TACO');
      expect(
        tacacaCandidates.any(
          (c) => (c as Map<String, dynamic>)['source'] == 'WEB_SEARCH',
        ),
        isFalse,
      );

      // Query 5: Missed local + OFF -> triggered 4th-tier verified WEB_SEARCH!
      final kombuchaCandidates =
          (results[5] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      final webKombucha = kombuchaCandidates
          .cast<Map<String, dynamic>>()
          .where((c) => c['source'] == 'WEB_SEARCH')
          .toList();
      expect(webKombucha.length, 1);
      expect(webKombucha.first['brand'], 'tbca.net.br');
      expect(webKombucha.first['kcal_per_100g'], 13.0);
      // Only the 1 missed query hit Google Search Grounding (zero quota wasted on TACO/OFF!)
      expect(
        webSearchRequests.length,
        1,
        reason: 'Unexpected webSearch requests: $webSearchRequests',
      );

      // Timeout / offline resilience: slow OFF + failing Web Search degrade gracefully
      final slowClient = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return http.Response('{}', 200);
      });
      final quotaErrWebClient = MockClient((_) async => http.Response('{"error":{"message":"quota"}}', 429));
      final offlineLookup = NutritionLookupService(
        foodRepo: foodRepo,
        openFoodFacts: OpenFoodFactsService(client: slowClient),
        webSearch: GeminiWebNutritionSearchService(
          secureStorage: _TestSecureStorage(),
          client: quotaErrWebClient,
        ),
        openFoodFactsTimeout: const Duration(milliseconds: 40),
        webSearchTimeout: const Duration(milliseconds: 80),
      );

      final resilient = await offlineLookup.lookupBatch([
        'kombucha artesanal',
        'arroz branco cozido',
      ]);
      final resList = resilient['results'] as List<dynamic>;
      expect(resList.length, 2);
      expect((resList[0] as Map<String, dynamic>)['candidates'], isEmpty);
      final riceCandidates =
          (resList[1] as Map<String, dynamic>)['candidates'] as List<dynamic>;
      expect(riceCandidates, isNotEmpty);
      expect((riceCandidates.first as Map<String, dynamic>)['source'], 'TACO');
    },
  );

  test(
    'GeminiWebNutritionSearchService rejects silently de-grounded replies (empty groundingMetadata)',
    () async {
      final ungroundedClient = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {
                      'text':
                          '```json\n{"found": true, "name": "Prato Inventado", "kcal_per_100g": 120, "protein_per_100g": 10, "carbs_per_100g": 12, "fat_per_100g": 3, "fiber_per_100g": 1}\n```',
                    },
                  ],
                },
                // Empty groundingMetadata simulates Gemini 3.5 silent de-grounding
                'groundingMetadata': <String, dynamic>{},
              },
            ],
          }),
          200,
        );
      });

      final webService = GeminiWebNutritionSearchService(
        secureStorage: _TestSecureStorage(),
        client: ungroundedClient,
      );

      final hits = await webService.searchNutrition('prato inventado');
      expect(hits, isEmpty);
    },
  );

  test(
    'GeminiService Agentic RAG preserves exact thoughtSignature verbatim, cleans System Prompt, enforces WEB_SEARCH anti-hallucination guard, and extracts verbatim_transcript + source',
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
        // Includes a hallucinated WEB_SEARCH claim on a 3rd item to verify anti-hallucination downgrade!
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
                            'name': 'Café, infusão 10%',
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
                            'name': 'Frango, peito, sem pele, grelhado',
                            'estimated_grams': 150,
                            'household_measure': '1 filé médio (150g)',
                            'source': 'TACO',
                            'kcal_per_100g': 159.0,
                            'protein_per_100g': 32.0,
                            'carbs_per_100g': 0.0,
                            'fat_per_100g': 2.5,
                            'fiber_per_100g': 0.0,
                          },
                          {
                            'name': 'Molho especial caseiro',
                            'estimated_grams': 20,
                            'source': 'WEB_SEARCH',
                            'kcal_per_100g': 140.0,
                            'protein_per_100g': 2.0,
                            'carbs_per_100g': 8.0,
                            'fat_per_100g': 11.0,
                            'fiber_per_100g': 0.5,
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

      // 1. Verify System Prompt has ZERO hardcoded food rules, declares 5-tier precedence & schema order
      final turn1 = capturedBodies[0];
      final sysText =
          ((((turn1['system_instruction'] as Map)['parts'] as List).first
                  as Map)['text']
              as String);
      expect(sysText, contains('lookup_nutrition_data'));
      expect(sysText, contains('CUSTOM'));
      expect(sysText, contains('WEB_SEARCH'));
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

      // 3. Verify parsed output domain model + anti-hallucination guard on item 3
      expect(
        result.verbatimTranscript,
        'Tomei 180ml de café preto puro e comi 150g de peito de frango grelhado',
      );
      expect(result.items.length, 3);
      expect(result.items[0].nutritionSource, NutritionDataSource.taco);
      expect(result.items[0].carbs, 0.0);
      // Item 3 claimed WEB_SEARCH without any grounded WEB_SEARCH tool response -> downgraded to AI_ESTIMATE!
      expect(result.items[2].nutritionSource, NutritionDataSource.aiEstimate);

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
