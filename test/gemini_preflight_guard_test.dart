import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_service.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/scanner/barcode_scanner_screen.dart';
import 'package:nutricut/presentation/widgets/audio_recording_sheet.dart';
import 'package:nutricut/presentation/widgets/nutrition_label_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';

class _EmptyKeySecureStorage extends SecureStorageService {
  final String? rawKey;
  _EmptyKeySecureStorage({this.rawKey});

  @override
  Future<String?> getGeminiApiKey() async {
    final trimmed = rawKey?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  @override
  Future<bool> hasGeminiApiKey() async => (await getGeminiApiKey()) != null;
}

class _CountingGeminiService extends GeminiService {
  int anyCallCount = 0;

  _CountingGeminiService({required super.secureStorage});

  @override
  Future<AiRecipeParseResult> parseRecipeFromAudio({
    required Uint8List audioBytes,
    String mimeType = 'audio/mp4',
    required String model,
    DateTime? now,
  }) async {
    anyCallCount++;
    throw StateError('parseRecipeFromAudio must not be called without API key');
  }

  @override
  Future<NutritionLabelOcrResult> parseNutritionLabelPhoto({
    required Uint8List imageBytes,
    String mimeType = 'image/jpeg',
    required String model,
    String? barcode,
  }) async {
    anyCallCount++;
    throw StateError(
      'parseNutritionLabelPhoto must not be called without API key',
    );
  }
}

class _InMemoryFoodRepo implements FoodRepository {
  final List<FoodItem> foods;
  _InMemoryFoodRepo([List<FoodItem>? initial]) : foods = List.of(initial ?? []);

  @override
  Future<FoodItem?> findByBarcode(String barcode) async {
    for (final f in foods) {
      if (f.barcode == barcode) return f;
    }
    return null;
  }

  @override
  Future<int> countFoods() async => foods.length;
  @override
  Future<FoodItem?> findById(String id) async => null;
  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async =>
      const [];
  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async => const [];
  @override
  Future<void> hardDeleteByIds(List<String> ids) async {}
  @override
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {}
  @override
  Future<void> saveFood(FoodItem item) async {}
  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async => const [];
  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async => const [];
  @override
  Future<void> softDeleteFood(String id) async {}
  @override
  Future<void> upsertMany(List<FoodItem> items) async {}
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);
  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  tearDown(() {
    AppSnackBar.dismissOverlay();
  });

  group('Prompt 1/2 — Centralized GEMINI_API_KEY Preflight Guard', () {
    testWidgets(
      'RecipeEditorSheet opened via showModalBottomSheet without GEMINI_API_KEY shows modal-safe overlay feedback, never opens AudioRecordingSheet, and never invokes GeminiService',
      (tester) async {
        final emptyStorage = _EmptyKeySecureStorage(rawKey: '   ');
        final geminiSpy = _CountingGeminiService(secureStorage: emptyStorage);
        var overrideCalled = false;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secureStorageProvider.overrideWithValue(emptyStorage),
              geminiServiceProvider.overrideWithValue(geminiSpy),
              foodRepositoryProvider.overrideWithValue(_InMemoryFoodRepo()),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      onPressed: () {
                        RecipeEditorSheet.show(
                          ctx,
                          onDictateRecipeOverride: (_) async {
                            overrideCalled = true;
                            return null;
                          },
                        );
                      },
                      child: const Text('Abrir Receita'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir Receita'));
        await tester.pumpAndSettle();
        expect(find.byType(RecipeEditorSheet), findsOneWidget);

        // Tap "Ditar por áudio" with missing/whitespace GEMINI_API_KEY
        await tester.tap(find.byKey(const Key('recipe_dictate_audio_button')));
        await tester.pump();

        // Modal-safe overlay banner MUST be visible above the modal bottom sheet
        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('gemini_missing_key_configure_button')),
          findsOneWidget,
        );
        expect(find.textContaining('GEMINI_API_KEY'), findsOneWidget);

        // AudioRecordingSheet & GeminiService MUST NOT be opened/called
        expect(find.byType(AudioRecordingSheet), findsNothing);
        expect(overrideCalled, isFalse);
        expect(geminiSpy.anyCallCount, 0);

        // Auto-dismisses cleanly after 3s (no stuck banner, no pending timer)
        await tester.pump(const Duration(seconds: 4));
        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'NutritionLabelEditorSheet opened via showModalBottomSheet without GEMINI_API_KEY shows modal-safe overlay feedback and aborts before image capture',
      (tester) async {
        final emptyStorage = _EmptyKeySecureStorage();
        final geminiSpy = _CountingGeminiService(secureStorage: emptyStorage);
        var ocrOverrideCalled = false;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secureStorageProvider.overrideWithValue(emptyStorage),
              geminiServiceProvider.overrideWithValue(geminiSpy),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      onPressed: () {
                        NutritionLabelEditorSheet.show(
                          ctx,
                          onReadLabelWithAiOverride:
                              (_, {currentBarcode}) async {
                            ocrOverrideCalled = true;
                            return null;
                          },
                        );
                      },
                      child: const Text('Abrir Rótulo'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir Rótulo'));
        await tester.pumpAndSettle();
        expect(find.byType(NutritionLabelEditorSheet), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('label_editor_ocr_label_button')),
        );
        await tester.pump();

        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('gemini_missing_key_configure_button')),
          findsOneWidget,
        );
        expect(ocrOverrideCalled, isFalse);
        expect(geminiSpy.anyCallCount, 0);

        await tester.pump(const Duration(seconds: 4));
        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'BarcodeScannerScreen resolves offline SQLite & Open Food Facts without GEMINI_API_KEY, and guards only Ler rótulo com IA',
      (tester) async {
        final emptyStorage = _EmptyKeySecureStorage();
        final fakeRepo = _InMemoryFoodRepo();
        final offMock = OpenFoodFactsService(
          client: MockClient((req) async {
            if (req.url.path.contains('7891000100103')) {
              return http.Response(
                jsonEncode({
                  'status': 1,
                  'product': {
                    'product_name': 'Leite Integral Teste',
                    'brands': 'MarcaLocal',
                    'nutriments': {
                      'energy-kcal_100g': 61,
                      'proteins_100g': 3.2,
                      'carbohydrates_100g': 4.8,
                      'fat_100g': 3.2,
                    },
                  },
                }),
                200,
              );
            }
            return http.Response('{"status": 0}', 200);
          }),
        );

        void Function(String)? emitBarcode;
        BarcodeScanOutcome? outcome;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secureStorageProvider.overrideWithValue(emptyStorage),
              foodRepositoryProvider.overrideWithValue(fakeRepo),
              openFoodFactsServiceProvider.overrideWithValue(offMock),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        outcome = await Navigator.of(ctx)
                            .push<BarcodeScanOutcome>(
                          MaterialPageRoute(
                            builder: (_) => BarcodeScannerScreen(
                              scannerViewBuilder: (_, onDetected) {
                                emitBarcode = onDetected;
                                return const SizedBox.expand();
                              },
                            ),
                          ),
                        );
                      },
                      child: const Text('Abrir Scanner'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // 1) Known OFF barcode resolves normally WITHOUT any GEMINI_API_KEY
        await tester.tap(find.text('Abrir Scanner'));
        await tester.pumpAndSettle();
        emitBarcode!('7891000100103');
        await tester.pumpAndSettle();

        expect(outcome, isNotNull);
        expect(outcome!.action, BarcodeScanAction.foundFood);
        expect(outcome!.food!.name, 'Leite Integral Teste');
        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsNothing,
        );

        // 2) Unknown EAN -> notFound panel -> tapping "Ler rótulo com IA" triggers guard and keeps scanner open
        outcome = null;
        await tester.tap(find.text('Abrir Scanner'));
        await tester.pumpAndSettle();
        emitBarcode!('7890000000000');
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('barcode_not_found_panel')), findsOneWidget);
        await tester.tap(find.byKey(const Key('barcode_action_scan_label')));
        await tester.pump();

        expect(
          find.byKey(const Key('gemini_missing_key_banner')),
          findsOneWidget,
        );
        expect(outcome, isNull);
        expect(find.byType(BarcodeScannerScreen), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );
  });
}
