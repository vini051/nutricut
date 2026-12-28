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
import 'package:nutricut/data/repositories/food_repository_impl.dart';

class _TestSecureStorage extends SecureStorageService {
  @override
  Future<String?> getGeminiApiKey() async => 'AIza-secret-test-key-should-never-log';
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('taco_base.json v2 provides bioavailable 0g carb coffee and migrates v1 DB cleanly', () async {
    final tempDir = await Directory.systemTemp.createTemp('nutricut_coffee_mig_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final dbPath = p.join(tempDir.path, 'legacy_v1.db');

    // Simulate an existing v1 SQLite database containing wrong TACO 10% infusion coffee (1.9g carbs)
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
        await db.execute('CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);');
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

    // Reopen via AppDatabase (version 2) -> must migrate and upsert v2 coffee macros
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
  });

  test('GeminiService logs last 10 sanitized calls, omits API key/base64, and includes coffee rule', () async {
    final store = GeminiDebugLogStore();
    String? lastSentBody;

    final mockClient = MockClient((request) async {
      lastSentBody = request.body;
      final responsePayload = {
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'text': jsonEncode({
                    'transcript_or_summary': 'Café preto puro 180ml',
                    'suggested_meal_type': 'breakfast',
                    'items': [
                      {
                        'name': 'Café preto puro sem açúcar',
                        'estimated_grams': 180,
                        'kcal_per_100g': 2,
                        'protein_per_100g': 0.1,
                        'carbs_per_100g': 0,
                        'fat_per_100g': 0,
                        'fiber_per_100g': 0,
                      },
                    ],
                  }),
                },
              ],
            },
          },
        ],
      };
      return http.Response(jsonEncode(responsePayload), 200);
    });

    final service = GeminiService(
      secureStorage: _TestSecureStorage(),
      client: mockClient,
      debugLogStore: store,
    );

    // Send 12 calls to verify ring buffer keeps only the latest 10
    for (var i = 0; i < 12; i++) {
      await service.parseAudioMeal(
        audioBytes: Uint8List.fromList(List.filled(64, i)),
        model: 'gemini-3.5-flash-lite',
      );
    }

    expect(store.length, GeminiDebugLogStore.maxEntries);
    expect(store.entries.first.model, 'gemini-3.5-flash-lite');
    expect(store.entries.first.operation, 'audio_meal');
    expect(store.entries.first.isSuccess, isTrue);

    // Base64 media must be redacted and API key must never appear in debug logs
    expect(store.entries.first.requestPayloadJson, contains('base64 omitted'));
    expect(
      store.entries.first.requestPayloadJson,
      isNot(contains('AIza-secret-test-key')),
    );

    // Coffee zero-carb guidance must be present in system_instruction
    expect(lastSentBody, contains('0.0g carboidrato'));
    expect(lastSentBody, contains('polissacarídeos não digeríveis'));
  });
}
