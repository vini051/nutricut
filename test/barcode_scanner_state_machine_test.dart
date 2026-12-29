import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/scanner/barcode_scanner_screen.dart';

class _InMemoryBarcodeFoodRepo implements FoodRepository {
  final List<FoodItem> savedFoods = [];
  int findByBarcodeCalls = 0;

  @override
  Future<FoodItem?> findByBarcode(String barcode) async {
    findByBarcodeCalls++;
    for (final f in savedFoods) {
      if (f.barcode == barcode) return f;
    }
    return null;
  }

  @override
  Future<void> saveFood(FoodItem food) async {
    savedFoods.removeWhere((f) => f.id == food.id);
    savedFoods.add(food);
  }

  @override
  Future<int> countFoods() async => savedFoods.length;

  @override
  Future<FoodItem?> findById(String id) async => null;

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = true}) async =>
      savedFoods;

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async => const [];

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
  Future<void> upsertMany(List<FoodItem> foods) async {}
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  group('Patch Consolidado — BarcodeScannerScreen state machine & anti-loop', () {
    testWidgets(
      'rapid consecutive onDetect callbacks with the same unknown EAN execute only 1 lookup, lock stably in notFound without loop, and enforce 3s cooldown on rescan',
      (tester) async {
        final fakeRepo = _InMemoryBarcodeFoodRepo();
        var offHttpCalls = 0;
        var pauseCalls = 0;
        var resumeCalls = 0;
        var fakeNow = DateTime.utc(2026, 12, 29, 14, 0, 0);

        final offMock = OpenFoodFactsService(
          client: MockClient((request) async {
            offHttpCalls++;
            return http.Response('{"status": 0}', 200);
          }),
        );

        void Function(String)? emitBarcode;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              foodRepositoryProvider.overrideWithValue(fakeRepo),
              openFoodFactsServiceProvider.overrideWithValue(offMock),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: BarcodeScannerScreen(
                clock: () => fakeNow,
                rescanCooldown: const Duration(seconds: 3),
                onPauseScanner: () async => pauseCalls++,
                onResumeScanner: () async => resumeCalls++,
                scannerViewBuilder: (context, onDetected) {
                  emitBarcode = onDetected;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(emitBarcode, isNotNull);

        // 1. Burst 5 consecutive rapid onDetect frames for the same unknown EAN
        for (var i = 0; i < 5; i++) {
          emitBarcode!('7899999999999');
        }
        await tester.pumpAndSettle();

        // MUST execute ONLY 1 lookup, pause scanner once, and display stable notFound panel
        expect(fakeRepo.findByBarcodeCalls, 1);
        expect(offHttpCalls, 1);
        expect(pauseCalls, 1);
        expect(find.byKey(const Key('barcode_not_found_panel')), findsOneWidget);
        expect(find.text('EAN: 7899999999999'), findsOneWidget);
        expect(find.byKey(const Key('barcode_action_scan_label')), findsOneWidget);
        expect(find.byKey(const Key('barcode_action_manual_create')), findsOneWidget);
        expect(find.byKey(const Key('barcode_action_rescan')), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);

        // 2. Additional detections while locked in notFound MUST be ignored
        emitBarcode!('7899999999999');
        emitBarcode!('7891111111111');
        await tester.pumpAndSettle();
        expect(fakeRepo.findByBarcodeCalls, 1);
        expect(offHttpCalls, 1);

        // 3. Tap "Escanear outro código" -> resumes scanner and starts 3s cooldown for same EAN
        await tester.tap(find.byKey(const Key('barcode_action_rescan')));
        await tester.pumpAndSettle();
        expect(resumeCalls, 1);
        expect(find.byKey(const Key('barcode_not_found_panel')), findsNothing);

        // Same EAN at +1s and +2.5s MUST be ignored by 3s cooldown!
        fakeNow = fakeNow.add(const Duration(seconds: 1));
        emitBarcode!('7899999999999');
        await tester.pumpAndSettle();
        expect(fakeRepo.findByBarcodeCalls, 1);
        expect(offHttpCalls, 1);

        fakeNow = fakeNow.add(const Duration(milliseconds: 1500)); // +2.5s total
        emitBarcode!('7899999999999');
        await tester.pumpAndSettle();
        expect(fakeRepo.findByBarcodeCalls, 1);
        expect(offHttpCalls, 1);

        // After 3s cooldown (+3.1s total), the same EAN is allowed again!
        fakeNow = fakeNow.add(const Duration(milliseconds: 600)); // +3.1s total
        emitBarcode!('7899999999999');
        await tester.pumpAndSettle();
        expect(fakeRepo.findByBarcodeCalls, 2);
        expect(offHttpCalls, 2);
        expect(pauseCalls, 2);
        expect(find.byKey(const Key('barcode_not_found_panel')), findsOneWidget);
      },
    );

    testWidgets(
      'notFound panel "Ler rótulo com IA" pops with scanLabelWithAi outcome carrying EAN, and "Cadastrar manualmente" pre-fills EAN in NutritionLabelEditorSheet',
      (tester) async {
        final fakeRepo = _InMemoryBarcodeFoodRepo();
        final offMock = OpenFoodFactsService(
          client: MockClient((_) async => http.Response('{"status": 0}', 200)),
        );

        void Function(String)? emitBarcode;
        BarcodeScanOutcome? outcome;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              foodRepositoryProvider.overrideWithValue(fakeRepo),
              openFoodFactsServiceProvider.overrideWithValue(offMock),
              syncControllerProvider.overrideWith(_NoOpSyncController.new),
            ],
            child: MaterialApp(
              theme: AppTheme.darkTheme(),
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        outcome = await Navigator.of(context).push<BarcodeScanOutcome>(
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

        // A. Test "Cadastrar manualmente" pre-fills barcode field in NutritionLabelEditorSheet
        await tester.tap(find.text('Abrir Scanner'));
        await tester.pumpAndSettle();
        emitBarcode!('7894444555566');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('barcode_action_manual_create')));
        await tester.pumpAndSettle();

        final barcodeField = tester.widget<TextFormField>(
          find.byKey(const Key('label_editor_barcode_field')),
        );
        expect(barcodeField.controller?.text, '7894444555566');

        // Close editor sheet and test "Ler rótulo com IA"
        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('barcode_action_scan_label')));
        await tester.pumpAndSettle();

        expect(outcome, isNotNull);
        expect(outcome!.action, BarcodeScanAction.scanLabelWithAi);
        expect(outcome!.barcode, '7894444555566');
      },
    );
  });
}
