import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/core/utils/permission_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/onboarding/setup_banner.dart';
import 'package:nutricut/presentation/screens/scanner/barcode_scanner_screen.dart';
import 'package:nutricut/presentation/screens/search/manual_search_screen.dart';
import 'package:nutricut/presentation/screens/settings/settings_screen.dart';
import 'package:nutricut/presentation/utils/gemini_preflight_guard.dart';
import 'package:nutricut/presentation/widgets/ai_processing_overlay.dart';
import 'package:nutricut/presentation/widgets/audio_recording_sheet.dart';
import 'package:nutricut/presentation/widgets/calorie_ring_card.dart';
import 'package:nutricut/presentation/widgets/copy_meal_sheet.dart';
import 'package:nutricut/presentation/widgets/meal_section_card.dart';
import 'package:nutricut/presentation/widgets/multimodal_bottom_bar.dart';
import 'package:nutricut/presentation/widgets/plate_photo_context_sheet.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';
import 'package:nutricut/presentation/widgets/sync_status_badge.dart';

enum _VisionChoice {
  dishCamera,
  dishGallery,
  labelCamera,
  labelGallery,
}

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final ImagePicker _imagePicker = ImagePicker();
  bool _isActionInFlight = false;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  void _setInFlight(bool value) {
    if (mounted) {
      setState(() => _isActionInFlight = value);
    } else {
      _isActionInFlight = value;
    }
  }

  Future<void> _pickDate() async {
    final current = ref.read(selectedDateProvider);
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      locale: const Locale('pt', 'BR'),
    );
    if (picked != null && mounted) {
      await AppHaptics.selection();
      if (!mounted) return;
      ref.read(selectedDateProvider.notifier).setDate(picked);
    }
  }

  // ---------------------------------------------------------------------------
  // Multimodal Flow 1: Voice Recording -> Gemini -> Review Sheet (with 503 buffer)
  // ---------------------------------------------------------------------------
  Future<void> _startVoiceFlow() async {
    if (_isActionInFlight) return;
    _setInFlight(true);
    try {
      final hasKey = await ensureGeminiApiKeyConfigured(
        context,
        ref,
        featureLabel: 'usar voz e visão IA',
      );
      if (!hasKey || !mounted) return;

      final granted = await PermissionService.ensureMicrophonePermission(
        context,
      );
      if (!granted || !mounted) return;

      final audio = await AudioRecordingSheet.show(context);
      if (audio == null || !mounted) return;

      if (audio.targetMode == PendingAiTargetMode.recipe) {
        await _submitAudioRecipeToGemini(
          bytes: audio.bytes,
          mimeType: audio.mimeType,
          duration: audio.duration,
        );
      } else {
        await _submitAudioToGemini(
          bytes: audio.bytes,
          mimeType: audio.mimeType,
          duration: audio.duration,
        );
      }
    } finally {
      _setInFlight(false);
    }
  }

  Future<void> _handleRecipeEditorResult(RecipeEditorResult res) async {
    await ref.read(dailyLogsProvider.notifier).saveMaterializedRecipe(
          recipe: res.recipe,
          logPortionGrams: res.shouldLogPortion ? res.logPortionGrams : null,
          mealType: res.shouldLogPortion ? res.mealType : null,
        );
    if (!mounted) return;
    if (res.shouldLogPortion) {
      AppSnackBar.show(
        context,
        '${res.recipe.name} salva e registrada em ${res.mealType!.label}!',
      );
    } else {
      AppSnackBar.show(context, 'Receita salva em Meus Alimentos');
    }
  }

  Future<void> _openRecipeEditorFromReviewItems(
    List<DraftMealItem> items, {
    required MealType mealType,
  }) async {
    final rawSum = items.fold<double>(
      0.0,
      (sum, i) => sum + (i.grams.isFinite && i.grams > 0 ? i.grams : 0.0),
    );
    final res = await RecipeEditorSheet.show(
      context,
      initialIngredients: items,
      initialYieldG: rawSum > 0 ? rawSum : null,
      initialPortionG: rawSum > 0 ? rawSum : 200.0,
      initialMealType: mealType,
    );
    if (res != null && mounted) {
      await _handleRecipeEditorResult(res);
    }
  }

  Future<void> _submitAudioRecipeToGemini({
    required Uint8List bytes,
    required String mimeType,
    required Duration duration,
  }) async {
    final settings = await ref.read(settingsProvider.future);
    if (!mounted) return;

    unawaited(
      AiProcessingDialog.show(
        context,
        title: 'Analisando sua receita...',
        subtitle:
            'Extraindo ingredientes, rendimento e macros via ${settings.geminiModel}',
      ),
    );

    try {
      final parsed = await ref.read(geminiServiceProvider).parseRecipeFromAudio(
            audioBytes: bytes,
            mimeType: mimeType,
            model: settings.geminiModel,
          );
      ref.read(pendingAiInputProvider.notifier).clear();
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();

      final result = await RecipeEditorSheet.show(
        context,
        initialAiResult: parsed,
      );
      if (result != null && mounted) {
        await _handleRecipeEditorResult(result);
      }
    } catch (e) {
      final isDomainValidation =
          e is AppException && e.type == AppErrorType.validation;
      if (isDomainValidation) {
        ref.read(pendingAiInputProvider.notifier).clear();
      } else {
        ref.read(pendingAiInputProvider.notifier).preserve(
              PendingAiInput(
                kind: PendingAiInputKind.audio,
                targetMode: PendingAiTargetMode.recipe,
                bytes: bytes,
                mimeType: mimeType,
                audioDuration: duration,
                errorMessage: e is AppException ? e.message : e.toString(),
                failedAt: DateTime.now(),
              ),
            );
      }
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        if (isDomainValidation) {
          AppSnackBar.showWarning(
            context,
            e.details != null ? '${e.message} ${e.details}' : e.message,
          );
        } else {
          _showErrorSnackBar(e);
        }
      }
    }
  }

  Future<void> _handleReviewConfirmResult(
    ReviewConfirmResult confirmed, {
    required String loggedSuccessMessage,
  }) async {
    if (confirmed.groupAsRecipeRequested) {
      await _openRecipeEditorFromReviewItems(
        confirmed.items,
        mealType: confirmed.mealType,
      );
      return;
    }

    if (confirmed.saveToCatalogOnly) {
      final savedCount = await ref
          .read(dailyLogsProvider.notifier)
          .saveDraftItemsToCatalogOnly(confirmed.items);
      if (mounted && savedCount > 0) {
        AppSnackBar.show(
          context,
          savedCount == 1
              ? 'Salvo em Meus Alimentos'
              : '$savedCount itens salvos em Meus Alimentos',
        );
      }
      return;
    }

    await ref.read(dailyLogsProvider.notifier).confirmDraftItems(
          items: confirmed.items,
          mealType: confirmed.mealType,
          saveNewCustomFoods: confirmed.saveCustomFoods,
        );
    if (mounted) {
      AppSnackBar.show(context, loggedSuccessMessage);
    }
  }

  Future<void> _submitAudioToGemini({
    required Uint8List bytes,
    required String mimeType,
    required Duration duration,
  }) async {
    final settings = await ref.read(settingsProvider.future);
    if (!mounted) return;

    unawaited(
      AiProcessingDialog.show(
        context,
        title: 'Analisando sua refeição...',
        subtitle:
            'Transcrevendo áudio e calculando macros via ${settings.geminiModel}',
      ),
    );

    try {
      final parsed = await ref.read(geminiServiceProvider).parseAudioMeal(
            audioBytes: bytes,
            mimeType: mimeType,
            model: settings.geminiModel,
          );
      ref.read(pendingAiInputProvider.notifier).clear();
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();

      final confirmed = await ReviewItemsSheet.show(
        context,
        items: parsed.items,
        mealType: parsed.suggestedMealType,
        headerBadgeText: 'Voz IA',
        transcriptOrSummary: parsed.verbatimTranscript,
        confidenceNote: parsed.confidenceNote,
      );

      if (confirmed != null && mounted) {
        await _handleReviewConfirmResult(
          confirmed,
          loggedSuccessMessage:
              '${confirmed.items.length} item(ns) registrados em ${confirmed.mealType.label}!',
        );
      }
    } catch (e) {
      final isDomainValidation =
          e is AppException && e.type == AppErrorType.validation;
      if (isDomainValidation) {
        ref.read(pendingAiInputProvider.notifier).clear();
      } else {
        // Preserve audio buffer so user can retry in 1 tap without re-recording!
        ref.read(pendingAiInputProvider.notifier).preserve(
              PendingAiInput(
                kind: PendingAiInputKind.audio,
                bytes: bytes,
                mimeType: mimeType,
                audioDuration: duration,
                errorMessage: e is AppException ? e.message : e.toString(),
                failedAt: DateTime.now(),
              ),
            );
      }
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        if (isDomainValidation) {
          AppSnackBar.showWarning(
            context,
            e.details != null ? '${e.message} ${e.details}' : e.message,
          );
        } else {
          _showErrorSnackBar(e);
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Multimodal Flow 2: Computer Vision (Dish Photo OR Nutrition Label OCR)
  // ---------------------------------------------------------------------------
  Future<void> _startCameraFlow() async {
    if (_isActionInFlight) return;
    _setInFlight(true);
    try {
      final hasKey = await ensureGeminiApiKeyConfigured(
        context,
        ref,
        featureLabel: 'usar voz e visão IA',
      );
      if (!hasKey || !mounted) return;

    final choice = await showModalBottomSheet<_VisionChoice>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.outline,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Visão Computacional (Gemini)',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Escolha entre fotografar uma refeição montada ou ler uma tabela nutricional.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                if (!_isDesktop)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    leading: const CircleAvatar(
                      backgroundColor: Color(0x2210B981),
                      child: Icon(
                        Icons.restaurant_rounded,
                        color: AppTheme.emerald,
                      ),
                    ),
                    title: const Text(
                      'Fotografar Prato (Câmera)',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Identifica os alimentos e estima o peso em gramas',
                    ),
                    onTap: () => Navigator.of(ctx).pop(_VisionChoice.dishCamera),
                  ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0x2238BDF8),
                    child: Icon(
                      Icons.photo_library_outlined,
                      color: AppTheme.skyCarbs,
                    ),
                  ),
                  title: const Text(
                    'Foto do Prato (Galeria)',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Seleciona uma foto da galeria para estimar macros',
                  ),
                  onTap: () => Navigator.of(ctx).pop(_VisionChoice.dishGallery),
                ),
                const Divider(height: 16),
                if (!_isDesktop)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    leading: const CircleAvatar(
                      backgroundColor: Color(0x22F59E0B),
                      child: Icon(
                        Icons.document_scanner_outlined,
                        color: AppTheme.amber,
                      ),
                    ),
                    title: const Text(
                      'Scanner de Rótulo (Câmera)',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Faz OCR da tabela nutricional por 100g e salva na base',
                    ),
                    onTap: () =>
                        Navigator.of(ctx).pop(_VisionChoice.labelCamera),
                  ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0x22A78BFA),
                    child: Icon(
                      Icons.image_search_outlined,
                      color: AppTheme.violetFiber,
                    ),
                  ),
                  title: const Text(
                    'Scanner de Rótulo (Galeria)',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Importa tabela nutricional de uma foto salva',
                  ),
                  onTap: () =>
                      Navigator.of(ctx).pop(_VisionChoice.labelGallery),
                ),
              ],
            ),
          ),
        );
      },
    );

      if (choice == null || !mounted) return;

      final usesCamera = choice == _VisionChoice.dishCamera ||
          choice == _VisionChoice.labelCamera;
      if (usesCamera) {
        final granted = await PermissionService.ensureCameraPermission(context);
        if (!granted || !mounted) return;
      }

      final XFile? file;
      try {
        file = await _imagePicker.pickImage(
          source: usesCamera ? ImageSource.camera : ImageSource.gallery,
          imageQuality: 82,
          maxWidth: 1600,
        );
      } catch (e) {
        if (mounted) _showErrorSnackBar(e);
        return;
      }
      if (file == null || !mounted) return;

      final bytes = await file.readAsBytes();
      if (!mounted) return;

      final isLabelMode = choice == _VisionChoice.labelCamera ||
          choice == _VisionChoice.labelGallery;

      if (isLabelMode) {
        await _submitPhotoToGemini(bytes: bytes, isLabelMode: true);
      } else {
        final contextPayload = await PlatePhotoContextSheet.show(
          context,
          imageBytes: bytes,
        );
        if (contextPayload == null || !mounted) return;
        await _submitPhotoToGemini(
          bytes: contextPayload.imageBytes,
          mimeType: contextPayload.imageMimeType,
          isLabelMode: false,
          textContext: contextPayload.textContext,
          audioBytes: contextPayload.audioBytes,
          audioMimeType: contextPayload.audioMimeType,
          audioDuration: contextPayload.audioDuration,
        );
      }
    } finally {
      _setInFlight(false);
    }
  }

  Future<void> _submitPhotoToGemini({
    required Uint8List bytes,
    required bool isLabelMode,
    String mimeType = 'image/jpeg',
    String? initialBarcode,
    String? textContext,
    Uint8List? audioBytes,
    String? audioMimeType,
    Duration? audioDuration,
  }) async {
    final settings = await ref.read(settingsProvider.future);
    if (!mounted) return;

    unawaited(
      AiProcessingDialog.show(
        context,
        title: isLabelMode
            ? 'Lendo tabela nutricional...'
            : 'Analisando seu prato...',
        subtitle: isLabelMode
            ? 'Convertendo rótulo para valores por 100g via OCR'
            : 'Identificando alimentos e consultando a base via ${settings.geminiModel}',
      ),
    );

    try {
      if (isLabelMode) {
        final ocr = await ref
            .read(geminiServiceProvider)
            .parseNutritionLabelPhoto(
              imageBytes: bytes,
              mimeType: mimeType,
              model: settings.geminiModel,
              barcode: initialBarcode,
            );
        ref.read(pendingAiInputProvider.notifier).clear();
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();

        final draft = ocr.toDraftMealItem(
          tempId: const Uuid().v4(),
          barcodeOverride: initialBarcode,
        );
        final barcodeSuffix =
            (draft.barcode != null && draft.barcode!.isNotEmpty)
                ? ' • EAN ${draft.barcode}'
                : '';
        final confirmed = await ReviewItemsSheet.show(
          context,
          items: [draft],
          mealType: AppDateUtils.suggestMealTypeForTime(),
          headerBadgeText: 'Rótulo OCR',
          transcriptOrSummary:
              'Tabela nutricional extraída por 100g$barcodeSuffix. Salve na base ou registre no diário.',
        );

        if (confirmed != null && mounted) {
          await _handleReviewConfirmResult(
            confirmed,
            loggedSuccessMessage:
                '${confirmed.items.first.name} registrado em ${confirmed.mealType.label}!',
          );
        }
      } else {
        final parsed = await ref.read(geminiServiceProvider).parseDishPhoto(
              imageBytes: bytes,
              mimeType: mimeType,
              textContext: textContext,
              audioBytes: audioBytes,
              audioMimeType: audioMimeType ?? 'audio/mp4',
              model: settings.geminiModel,
            );
        ref.read(pendingAiInputProvider.notifier).clear();
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();

        final confirmed = await ReviewItemsSheet.show(
          context,
          items: parsed.items,
          mealType: parsed.suggestedMealType,
          headerBadgeText: 'Visão IA',
          transcriptOrSummary: parsed.verbatimTranscript,
          confidenceNote: parsed.confidenceNote,
        );

        if (confirmed != null && mounted) {
          await _handleReviewConfirmResult(
            confirmed,
            loggedSuccessMessage:
                'Refeição registrada em ${confirmed.mealType.label}!',
          );
        }
      }
    } catch (e) {
      final isDomainValidation =
          e is AppException && e.type == AppErrorType.validation;
      if (isDomainValidation) {
        ref.read(pendingAiInputProvider.notifier).clear();
      } else {
        // Preserve captured photo bytes + optional multimodal context (and any
        // scanned barcode) so user can retry in 1 tap on 503/offline.
        ref.read(pendingAiInputProvider.notifier).preserve(
              PendingAiInput(
                kind: isLabelMode
                    ? PendingAiInputKind.labelPhoto
                    : PendingAiInputKind.dishPhoto,
                bytes: bytes,
                mimeType: mimeType,
                textContext: isLabelMode ? null : textContext,
                contextAudioBytes: isLabelMode ? null : audioBytes,
                contextAudioMimeType: isLabelMode ? null : audioMimeType,
                contextAudioDuration: isLabelMode ? null : audioDuration,
                initialBarcode: initialBarcode,
                errorMessage: e is AppException ? e.message : e.toString(),
                failedAt: DateTime.now(),
              ),
            );
      }
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        if (isDomainValidation) {
          AppSnackBar.showWarning(
            context,
            e.details != null ? '${e.message} ${e.details}' : e.message,
          );
        } else {
          _showErrorSnackBar(e);
        }
      }
    }
  }

  /// Launches the nutrition label photo OCR flow directly (used when the user
  /// taps "Ler rótulo com IA" from BarcodeScannerScreen's not-found panel).
  Future<void> _startDirectLabelPhotoFlow({String? initialBarcode}) async {
    final hasKey = await ensureGeminiApiKeyConfigured(
      context,
      ref,
      featureLabel: 'ler rótulos com IA',
    );
    if (!hasKey || !mounted) return;

    final usesCamera = !_isDesktop;
    if (usesCamera) {
      final granted = await PermissionService.ensureCameraPermission(context);
      if (!granted || !mounted) return;
    }

    final XFile? file;
    try {
      file = await _imagePicker.pickImage(
        source: usesCamera ? ImageSource.camera : ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1600,
      );
    } catch (e) {
      if (mounted) _showErrorSnackBar(e);
      return;
    }
    if (file == null || !mounted) return;

    final bytes = await file.readAsBytes();
    if (!mounted) return;

    await _submitPhotoToGemini(
      bytes: bytes,
      isLabelMode: true,
      initialBarcode: initialBarcode,
    );
  }

  /// 1-tap retry for preserved audio or photo payload after transient/503 failure.
  Future<void> _retryPendingAiInput() async {
    if (_isActionInFlight) return;
    final pending = ref.read(pendingAiInputProvider);
    if (pending == null) return;

    _setInFlight(true);
    try {
      switch (pending.kind) {
        case PendingAiInputKind.audio:
          if (pending.bytes != null) {
            if (pending.isRecipeMode) {
              await _submitAudioRecipeToGemini(
                bytes: pending.bytes!,
                mimeType: pending.mimeType ?? 'audio/mp4',
                duration: pending.audioDuration ?? Duration.zero,
              );
            } else {
              await _submitAudioToGemini(
                bytes: pending.bytes!,
                mimeType: pending.mimeType ?? 'audio/mp4',
                duration: pending.audioDuration ?? Duration.zero,
              );
            }
          }
        case PendingAiInputKind.dishPhoto:
          if (pending.bytes != null) {
            await _submitPhotoToGemini(
              bytes: pending.bytes!,
              mimeType: pending.mimeType ?? 'image/jpeg',
              isLabelMode: false,
              textContext: pending.textContext,
              audioBytes: pending.contextAudioBytes,
              audioMimeType: pending.contextAudioMimeType,
              audioDuration: pending.contextAudioDuration,
            );
          }
        case PendingAiInputKind.labelPhoto:
          if (pending.bytes != null) {
            await _submitPhotoToGemini(
              bytes: pending.bytes!,
              mimeType: pending.mimeType ?? 'image/jpeg',
              isLabelMode: true,
              initialBarcode: pending.initialBarcode,
            );
          }
        case PendingAiInputKind.text:
          break;
      }
    } finally {
      _setInFlight(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Multimodal Flow 3: Barcode Scanner -> Open Food Facts -> Review Sheet
  // ---------------------------------------------------------------------------
  Future<void> _startBarcodeFlow() async {
    if (_isActionInFlight) return;
    _setInFlight(true);
    try {
      if (!_isDesktop) {
        final granted = await PermissionService.ensureCameraPermission(context);
        if (!granted || !mounted) return;
      }
      final outcome = await BarcodeScannerScreen.open(context);
      if (outcome == null || !mounted) return;

      if (outcome.action == BarcodeScanAction.scanLabelWithAi) {
        await _startDirectLabelPhotoFlow(initialBarcode: outcome.barcode);
        return;
      }

      final food = outcome.food;
      if (food == null) return;

      if (outcome.action == BarcodeScanAction.manualFoodCreated &&
          !outcome.logImmediately) {
        AppSnackBar.show(
          context,
          '${food.name} cadastrado na sua base local!',
        );
        return;
      }

      final isFromExternalOff = food.source == FoodSource.openFoodFacts;
      final draft = DraftMealItem.fromFoodItem(
        food,
        tempId: const Uuid().v4(),
        source: 'barcode',
        canSaveAsCustomFood: isFromExternalOff,
        saveAsCustomFood: isFromExternalOff,
      );

      final confirmed = await ReviewItemsSheet.show(
        context,
        items: [draft],
        mealType: AppDateUtils.suggestMealTypeForTime(),
        headerBadgeText: isFromExternalOff
            ? 'Open Food Facts'
            : food.source.label,
        transcriptOrSummary:
            'Produto identificado (${food.barcode ?? ''}). Informe a gramatura consumida.',
      );

      if (confirmed != null && mounted) {
        await _handleReviewConfirmResult(
          confirmed,
          loggedSuccessMessage:
              '${confirmed.items.first.name} registrado em ${confirmed.mealType.label}!',
        );
      }
    } finally {
      _setInFlight(false);
    }
  }

  // ---------------------------------------------------------------------------
  // Entry Quick Edit, Delete (with Undo), and Save Meal as Favorite
  // ---------------------------------------------------------------------------
  Future<void> _editExistingEntry(MealLogEntry entry) async {
    FoodItem? linkedFood;
    if (entry.foodId != null && entry.foodId!.isNotEmpty) {
      linkedFood = await ref.read(foodRepositoryProvider).findById(
            entry.foodId!,
          );
    }
    if (!mounted) return;

    final resolvedSource = resolveNutritionSourceForLog(
      entry,
      linkedFood: linkedFood,
    );

    final draft = DraftMealItem(
      tempId: entry.id,
      foodId: entry.foodId,
      name: entry.foodName,
      grams: entry.grams,
      kcalPer100g: entry.kcalPer100g,
      proteinPer100g: entry.proteinPer100g,
      carbsPer100g: entry.carbsPer100g,
      fatPer100g: entry.fatPer100g,
      fiberPer100g: entry.fiberPer100g,
      householdMeasureNote: entry.notes,
      source: entry.source,
      nutritionSource: resolvedSource,
      canSaveAsCustomFood: false,
      saveAsCustomFood: false,
    );

    final updated = await ReviewItemsSheet.show(
      context,
      items: [draft],
      mealType: entry.mealType,
      headerBadgeText: 'Editar Porção',
      confirmLabel: 'Salvar Alteração',
      isEditingExisting: true,
    );

    if (updated == null || !mounted) return;

    // Logical 0g rule or discreet trash icon -> delete entry cleanly (tombstone + sync)
    if (updated.deleteRequested ||
        updated.items.isEmpty ||
        updated.items.first.grams <= 0) {
      await _deleteEntry(entry);
      return;
    }

    final edited = updated.items.first;
    final wasSwapped =
        edited.foodId != entry.foodId || edited.name != entry.foodName;
    final updatedEntry = applyEditedDraftToMealLog(
      original: entry,
      edited: edited,
      mealType: updated.mealType,
    );

    await ref.read(dailyLogsProvider.notifier).updateEntry(updatedEntry);
    if (mounted) {
      AppSnackBar.show(
        context,
        wasSwapped ? 'Registro atualizado' : 'Porção atualizada',
      );
    }
  }

  Future<void> _showEntryContextMenu(MealLogEntry entry) async {
    await AppHaptics.medium();
    if (!mounted) return;

    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.outline,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  entry.foodName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${entry.grams.round()}g • ${entry.kcal.round()} kcal • ${entry.protein.toStringAsFixed(1)}g prot (${entry.mealType.label})',
                  style: AppTheme.tabular(
                    TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(height: 12),
                const Divider(),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Icon(Icons.edit_outlined, color: scheme.onSurface),
                  title: const Text(
                    'Editar porção',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  onTap: () => Navigator.of(ctx).pop('edit'),
                ),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppTheme.coral,
                  ),
                  title: const Text(
                    'Excluir registro',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.coral,
                    ),
                  ),
                  onTap: () => Navigator.of(ctx).pop('delete'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'edit') {
      await _editExistingEntry(entry);
    } else if (action == 'delete') {
      await _deleteEntry(entry);
    }
  }

  Future<void> _deleteEntry(MealLogEntry entry) async {
    await ref.read(dailyLogsProvider.notifier).deleteEntry(entry.id);
    if (!mounted) return;
    AppSnackBar.show(
      context,
      'Item removido',
      action: SnackBarAction(
        label: 'Desfazer',
        onPressed: () {
          ref.read(dailyLogsProvider.notifier).updateEntry(
                entry.copyWith(clearDeletedAt: true),
              );
        },
      ),
    );
  }

  Future<void> _copyMealTo(
    MealType sourceMealType,
    List<MealLogEntry> entries,
  ) async {
    final selectedDate = ref.read(selectedDateProvider);
    final res = await CopyMealSheet.showCopyTo(
      context,
      sourceEntries: entries,
      sourceDate: selectedDate,
      sourceMealType: sourceMealType,
    );
    if (res == null || !mounted) return;

    final copied = await ref.read(dailyLogsProvider.notifier).copyMealEntries(
          sourceEntries: res.entries,
          targetDate: res.targetDate,
          targetMealType: res.targetMealType,
        );
    if (!mounted || copied.isEmpty) return;

    final dayLabel = AppDateUtils.friendlyDateLabel(res.targetDate);
    AppSnackBar.show(
      context,
      copied.length == 1
          ? '1 item copiado para ${res.targetMealType.label} ($dayLabel)'
          : '${copied.length} itens copiados para ${res.targetMealType.label} ($dayLabel)',
    );
  }

  Future<void> _copyFromYesterday(
    MealType mealType,
    List<MealLogEntry> yesterdayEntries,
  ) async {
    if (yesterdayEntries.isEmpty) return;
    await AppHaptics.confirm();
    if (!mounted) return;

    final selectedDate = ref.read(selectedDateProvider);
    final copied = await ref.read(dailyLogsProvider.notifier).copyMealEntries(
          sourceEntries: yesterdayEntries,
          targetDate: selectedDate,
          targetMealType: mealType,
        );
    if (!mounted || copied.isEmpty) return;

    AppSnackBar.show(
      context,
      copied.length == 1
          ? '1 item copiado de ontem'
          : '${copied.length} itens copiados de ontem',
    );
  }

  Future<void> _copyFromOtherDay(MealType targetMealType) async {
    final selectedDate = ref.read(selectedDateProvider);
    final mealRepo = ref.read(mealLogRepositoryProvider);
    final res = await CopyMealSheet.showCopyFrom(
      context,
      targetDate: selectedDate,
      targetMealType: targetMealType,
      loadLogsForDate: (iso) => mealRepo.getLogsForDate(iso),
    );
    if (res == null || !mounted) return;

    final copied = await ref.read(dailyLogsProvider.notifier).copyMealEntries(
          sourceEntries: res.entries,
          targetDate: res.targetDate,
          targetMealType: res.targetMealType,
        );
    if (!mounted || copied.isEmpty) return;

    AppSnackBar.show(
      context,
      copied.length == 1
          ? '1 item copiado para ${targetMealType.label}'
          : '${copied.length} itens copiados para ${targetMealType.label}',
    );
  }

  Future<void> _saveMealAsRecipe(
    MealType mealType,
    List<MealLogEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    final drafts = entries
        .map(
          (e) => DraftMealItem(
            tempId: const Uuid().v4(),
            foodId: e.foodId,
            name: e.foodName,
            grams: e.grams,
            kcalPer100g: e.kcalPer100g,
            proteinPer100g: e.proteinPer100g,
            carbsPer100g: e.carbsPer100g,
            fatPer100g: e.fatPer100g,
            fiberPer100g: e.fiberPer100g,
            householdMeasureNote: e.notes,
            source: e.source,
            nutritionSource: resolveNutritionSourceForLog(e),
          ),
        )
        .toList();

    await _openRecipeEditorFromReviewItems(drafts, mealType: mealType);
  }

  void _showErrorSnackBar(Object error) {
    final isMissingKey =
        error is AppException && error.type == AppErrorType.missingApiKey;
    final text = error is AppException && error.details != null
        ? '${error.message} ${error.details}'
        : error.toString();
    AppSnackBar.showError(
      context,
      text,
      action: isMissingKey
          ? SnackBarAction(
              label: 'Configurar',
              textColor: Colors.white,
              onPressed: () => SettingsScreen.open(context),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selectedDate = ref.watch(selectedDateProvider);
    final isToday = AppDateUtils.isSameDay(selectedDate, DateTime.now());
    final settings =
        ref.watch(settingsProvider).value ?? UserSettings.defaults();
    final creds =
        ref.watch(credentialsPresenceProvider).value ??
        const CredentialsPresence();
    final logsAsync = ref.watch(dailyLogsProvider);
    final yesterdayLogs = ref.watch(yesterdayLogsProvider).value ?? const [];
    final customFoodsById =
        ref.watch(customFoodLookupMapProvider).value ?? const <String, FoodItem>{};
    final totals = ref.watch(dailyTotalsProvider);
    final pendingAi = ref.watch(pendingAiInputProvider);

    final logs = logsAsync.value ?? const <MealLogEntry>[];
    final grouped = <MealType, List<MealLogEntry>>{
      for (final type in MealType.values) type: [],
    };
    for (final entry in logs) {
      grouped[entry.mealType]!.add(entry);
    }

    final groupedYesterday = <MealType, List<MealLogEntry>>{
      for (final type in MealType.values) type: [],
    };
    for (final entry in yesterdayLogs) {
      groupedYesterday[entry.mealType]!.add(entry);
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppTheme.emerald, Color(0xFF059669)],
                ),
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(
                Icons.bolt_rounded,
                size: 19,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 9),
            const Text('NutriCut'),
          ],
        ),
        actions: [
          SyncStatusBadge(
            onOpenSettings: () => SettingsScreen.open(context),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Configurações',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => SettingsScreen.open(context),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: RefreshIndicator(
        color: AppTheme.emerald,
        onRefresh: () async {
          await ref.read(syncControllerProvider.notifier).syncNow(silent: true);
          if (!mounted) return;
          await ref.read(dailyLogsProvider.notifier).reload();
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
          children: [
            // Date Navigator Bar
            _DateNavigatorRow(
              selectedDate: selectedDate,
              isToday: isToday,
              onPrevious: () {
                AppHaptics.selection();
                ref.read(selectedDateProvider.notifier).goToPreviousDay();
              },
              onNext: () {
                AppHaptics.selection();
                ref.read(selectedDateProvider.notifier).goToNextDay();
              },
              onPickCalendar: _pickDate,
              onJumpToday: () {
                AppHaptics.selection();
                ref.read(selectedDateProvider.notifier).goToToday();
              },
            ),
            const SizedBox(height: 12),

            // Setup Onboarding Banner (if unconfigured & not dismissed)
            if (!settings.onboardingDismissed)
              SetupOnboardingBanner(
                hasGeminiKey: creds.hasGeminiKey,
                hasGithubSync:
                    settings.hasGithubRepoConfigured && creds.hasGithubPat,
                onOpenSettings: () => SettingsScreen.open(context),
                onDismiss: () =>
                    ref.read(settingsProvider.notifier).dismissOnboarding(),
              ),

            // Recoverable Pending AI Input Banner (503 / network failure)
            if (pendingAi != null) ...[
              _PendingAiRecoveryBanner(
                pending: pendingAi,
                busy: _isActionInFlight,
                onRetry: _retryPendingAiInput,
                onDismiss: () =>
                    ref.read(pendingAiInputProvider.notifier).clear(),
              ),
              const SizedBox(height: 12),
            ],

            // Executive Calorie Ring & Macro Progress Card
            CalorieRingCard(totals: totals, settings: settings),
            const SizedBox(height: 16),

            // Friendly Empty Day Banner
            if (logsAsync.hasValue && logs.isEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: scheme.outline),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.emerald.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.mic_none_rounded,
                        color: AppTheme.emerald,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dia limpo — pronto para começar!',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Toque em "Falar" para ditar sua refeição, fotografe seu prato ou busque na Tabela TACO offline.',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Grouped Daily Meal Sections
            ...MealType.values.map((mealType) {
              final mealEntries = grouped[mealType] ?? const [];
              final yesterdayEntries = groupedYesterday[mealType] ?? const [];
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: MealSectionCard(
                  mealType: mealType,
                  entries: mealEntries,
                  customFoodsById: customFoodsById,
                  onAddToMeal: () => ManualSearchScreen.open(
                    context,
                    defaultMealType: mealType,
                  ),
                  onEditEntry: _editExistingEntry,
                  onDeleteEntry: _deleteEntry,
                  onLongPressEntry: _showEntryContextMenu,
                  onCopyMealTo: () => _copyMealTo(mealType, mealEntries),
                  onSaveAsRecipe: () => _saveMealAsRecipe(mealType, mealEntries),
                  onCopyFromYesterday: yesterdayEntries.isNotEmpty
                      ? () => _copyFromYesterday(mealType, yesterdayEntries)
                      : null,
                  onCopyFromOtherDay: () => _copyFromOtherDay(mealType),
                ),
              );
            }),
          ],
        ),
      ),
      extendBody: true,
      bottomNavigationBar: MultimodalBottomBar(
        enabled: !_isActionInFlight,
        onVoiceTap: _startVoiceFlow,
        onCameraTap: _startCameraFlow,
        onBarcodeTap: _startBarcodeFlow,
        onSearchTap: () => ManualSearchScreen.open(context),
        onRecipesTap: () => ManualSearchScreen.open(
          context,
          initialFilter: FoodSourceFilter.recipes,
        ),
      ),
    );
  }
}

class _PendingAiRecoveryBanner extends StatelessWidget {
  final PendingAiInput pending;
  final bool busy;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  const _PendingAiRecoveryBanner({
    required this.pending,
    required this.busy,
    required this.onRetry,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('home_pending_ai_recovery_banner'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.coral.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.coral.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                size: 19,
                color: AppTheme.coral,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  pending.errorMessage,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              IconButton(
                key: const Key('home_pending_ai_dismiss_button'),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: 'Descartar entrada preservada',
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                onPressed: busy ? null : onDismiss,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${pending.inputSummaryLabel}. Reenvie em 1 toque sem precisar gravar ou fotografar de novo.',
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('home_pending_ai_retry_button'),
              onPressed: busy ? null : onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Tentar novamente'),
            ),
          ),
        ],
      ),
    );
  }
}

class _DateNavigatorRow extends StatelessWidget {
  final DateTime selectedDate;
  final bool isToday;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onPickCalendar;
  final VoidCallback onJumpToday;

  const _DateNavigatorRow({
    required this.selectedDate,
    required this.isToday,
    required this.onPrevious,
    required this.onNext,
    required this.onPickCalendar,
    required this.onJumpToday,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        IconButton.filledTonal(
          visualDensity: VisualDensity.compact,
          tooltip: 'Dia anterior',
          onPressed: onPrevious,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onPickCalendar,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.calendar_today_rounded,
                        size: 13,
                        color: AppTheme.emerald,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        AppDateUtils.friendlyDateLabel(selectedDate),
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    AppDateUtils.fullDateSubtitle(selectedDate),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (!isToday) ...[
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: onJumpToday,
            child: const Text('Hoje'),
          ),
        ],
        const SizedBox(width: 4),
        IconButton.filledTonal(
          visualDensity: VisualDensity.compact,
          tooltip: 'Próximo dia',
          onPressed: onNext,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }
}
