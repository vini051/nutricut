import 'dart:typed_data';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';

double _safeScalePer100g(double per100g, double grams) {
  if (!per100g.isFinite || !grams.isFinite || per100g <= 0 || grams <= 0) {
    return 0.0;
  }
  final result = (per100g * grams) / 100.0;
  return result.isFinite && result >= 0 ? result : 0.0;
}

/// Origin of the nutritional values attached to a draft item in review.
/// Matches the Agentic RAG source spectrum:
/// CUSTOM / TACO (unified local retrieval) -> OPEN_FOOD_FACTS -> WEB_SEARCH -> AI_ESTIMATE.
enum NutritionDataSource {
  custom('CUSTOM', 'Base Pessoal'),
  taco('TACO', 'TACO'),
  openFoodFacts('OPEN_FOOD_FACTS', 'OpenFoodFacts'),
  webSearch('WEB_SEARCH', 'Pesquisa Web'),
  aiEstimate('AI_ESTIMATE', 'Estimativa IA');

  const NutritionDataSource(this.apiValue, this.displayLabel);

  final String apiValue;
  final String displayLabel;

  /// Asymmetric default persistence policy: anchored external sources
  /// (`OPEN_FOOD_FACTS` and `WEB_SEARCH`) default to `saveToBase = true` so
  /// verified products are automatically promoted into `custom_foods` upon
  /// confirmation (with an opt-out switch). Unanchored `AI_ESTIMATE` and
  /// already-local `TACO`/`CUSTOM` items default to `false`.
  bool get defaultSaveToBase =>
      this == NutritionDataSource.openFoodFacts ||
      this == NutritionDataSource.webSearch;

  static NutritionDataSource fromApiValue(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    for (final value in NutritionDataSource.values) {
      if (value.apiValue == normalized) return value;
    }
    if (normalized.contains('CUSTOM') || normalized.contains('PESSOAL')) {
      return NutritionDataSource.custom;
    }
    if (normalized.contains('TACO')) {
      return NutritionDataSource.taco;
    }
    if (normalized.contains('OPEN_FOOD') || normalized.contains('OFF')) {
      return NutritionDataSource.openFoodFacts;
    }
    if (normalized.contains('WEB') ||
        normalized.contains('SEARCH') ||
        normalized.contains('TBCA')) {
      return NutritionDataSource.webSearch;
    }
    return NutritionDataSource.aiEstimate;
  }

  static NutritionDataSource fromFoodSource(FoodSource source) {
    switch (source) {
      case FoodSource.taco:
        return NutritionDataSource.taco;
      case FoodSource.custom:
        return NutritionDataSource.custom;
      case FoodSource.openFoodFacts:
        return NutritionDataSource.openFoodFacts;
      case FoodSource.ai:
        return NutritionDataSource.aiEstimate;
    }
  }
}

/// Lightweight in-memory local candidate retained from `lookup_nutrition_data`
/// so the user can swap between `CUSTOM` and `TACO` entries inside
/// `ReviewItemsSheet` instantaneously with zero extra network or API cost.
class NutritionAlternative {
  final String id;
  final String name;
  final String? brand;
  final String? barcode;
  final NutritionDataSource source;
  final double matchScore;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final double defaultServingG;
  final String? defaultServingLabel;

  const NutritionAlternative({
    required this.id,
    required this.name,
    this.brand,
    this.barcode,
    required this.source,
    this.matchScore = 0.0,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.defaultServingG = 100,
    this.defaultServingLabel,
  });

  factory NutritionAlternative.fromFoodItem(
    FoodItem food, {
    double matchScore = 1.0,
  }) {
    return NutritionAlternative(
      id: food.id,
      name: food.displayName,
      brand: food.brand,
      barcode: food.barcode,
      source: NutritionDataSource.fromFoodSource(food.source),
      matchScore: matchScore,
      kcalPer100g: food.kcalPer100g,
      proteinPer100g: food.proteinPer100g,
      carbsPer100g: food.carbsPer100g,
      fatPer100g: food.fatPer100g,
      fiberPer100g: food.fiberPer100g,
      defaultServingG: food.defaultServingG,
      defaultServingLabel: food.defaultServingLabel,
    );
  }
}

/// Mutable draft item shown in the Human-in-the-Loop review bottom sheet before
/// saving to SQLite. Recalculates live macros whenever `grams` changes.
class DraftMealItem {
  final String tempId;
  final String? foodId;
  final String name;
  final String? brand;
  final String? barcode;
  final double grams;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final String? householdMeasureNote;
  final String source; // input method: audio_ai, vision_ai, barcode, manual, favorite
  final NutritionDataSource nutritionSource;
  final bool canSaveAsCustomFood;
  final bool? _saveAsCustomFoodOverride;
  final bool editedInReview;
  final List<NutritionAlternative> alternatives;

  const DraftMealItem({
    required this.tempId,
    this.foodId,
    required this.name,
    this.brand,
    this.barcode,
    required this.grams,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.householdMeasureNote,
    this.source = 'manual',
    this.nutritionSource = NutritionDataSource.aiEstimate,
    this.canSaveAsCustomFood = false,
    bool? saveAsCustomFood,
    this.editedInReview = false,
    this.alternatives = const [],
  }) : _saveAsCustomFoodOverride = saveAsCustomFood;

  /// Effective "Salvar nos Meus Alimentos" flag: respects explicit toggle
  /// overrides and otherwise applies the asymmetric reliability default
  /// (`true` for `OPEN_FOOD_FACTS` & `WEB_SEARCH`, `false` for `AI_ESTIMATE`,
  /// `TACO`, and `CUSTOM`).
  bool get saveAsCustomFood =>
      _saveAsCustomFoodOverride ?? nutritionSource.defaultSaveToBase;

  double get kcal => _safeScalePer100g(kcalPer100g, grams);
  double get protein => _safeScalePer100g(proteinPer100g, grams);
  double get carbs => _safeScalePer100g(carbsPer100g, grams);
  double get fat => _safeScalePer100g(fatPer100g, grams);
  double get fiber => _safeScalePer100g(fiberPer100g, grams);

  bool get isExternalNutritionSource =>
      nutritionSource == NutritionDataSource.openFoodFacts ||
      nutritionSource == NutritionDataSource.webSearch ||
      nutritionSource == NutritionDataSource.aiEstimate;

  /// Deterministic eligibility rule for "Só salvar na base (N)" and
  /// persistence in `custom_foods`: eligible ONLY for external sources
  /// (`OPEN_FOOD_FACTS`, `WEB_SEARCH`, `AI_ESTIMATE`, label OCR) OR when name
  /// or per-100g macros were edited during review. Intact `TACO` and unedited
  /// `CUSTOM` items are excluded to avoid catalog duplication.
  bool get isEligibleForCatalogSave =>
      isExternalNutritionSource || source == 'label_ocr' || editedInReview;

  DraftMealItem copyWith({
    String? tempId,
    String? foodId,
    bool clearFoodId = false,
    String? name,
    String? brand,
    bool clearBrand = false,
    String? barcode,
    bool clearBarcode = false,
    double? grams,
    double? kcalPer100g,
    double? proteinPer100g,
    double? carbsPer100g,
    double? fatPer100g,
    double? fiberPer100g,
    String? householdMeasureNote,
    String? source,
    NutritionDataSource? nutritionSource,
    bool? canSaveAsCustomFood,
    bool? saveAsCustomFood,
    bool? editedInReview,
    List<NutritionAlternative>? alternatives,
  }) {
    return DraftMealItem(
      tempId: tempId ?? this.tempId,
      foodId: clearFoodId ? null : (foodId ?? this.foodId),
      name: name ?? this.name,
      brand: clearBrand ? null : (brand ?? this.brand),
      barcode: clearBarcode ? null : (barcode ?? this.barcode),
      grams: grams ?? this.grams,
      kcalPer100g: kcalPer100g ?? this.kcalPer100g,
      proteinPer100g: proteinPer100g ?? this.proteinPer100g,
      carbsPer100g: carbsPer100g ?? this.carbsPer100g,
      fatPer100g: fatPer100g ?? this.fatPer100g,
      fiberPer100g: fiberPer100g ?? this.fiberPer100g,
      householdMeasureNote: householdMeasureNote ?? this.householdMeasureNote,
      source: source ?? this.source,
      nutritionSource: nutritionSource ?? this.nutritionSource,
      canSaveAsCustomFood: canSaveAsCustomFood ?? this.canSaveAsCustomFood,
      saveAsCustomFood: saveAsCustomFood ?? _saveAsCustomFoodOverride,
      editedInReview: editedInReview ?? this.editedInReview,
      alternatives: alternatives ?? this.alternatives,
    );
  }

  /// Replaces food identity & macros from a candidate while preserving the
  /// current portion mass (`grams`) and retained search alternatives.
  /// Clears `saveAsCustomFood` to `false` when swapping into a local `TACO` or
  /// `CUSTOM` item, and preserves the current switch state if the replacement
  /// remains an external `OFF`/`WEB_SEARCH` item.
  DraftMealItem swappedWithAlternative(NutritionAlternative alt) {
    final isLocalTarget = alt.source == NutritionDataSource.taco ||
        alt.source == NutritionDataSource.custom;
    return DraftMealItem(
      tempId: tempId,
      foodId: alt.id,
      name: alt.name,
      brand: alt.brand,
      barcode: alt.barcode,
      grams: grams,
      kcalPer100g: alt.kcalPer100g,
      proteinPer100g: alt.proteinPer100g,
      carbsPer100g: alt.carbsPer100g,
      fatPer100g: alt.fatPer100g,
      fiberPer100g: alt.fiberPer100g,
      householdMeasureNote: householdMeasureNote,
      source: source,
      nutritionSource: alt.source,
      canSaveAsCustomFood: !isLocalTarget,
      saveAsCustomFood: isLocalTarget ? false : saveAsCustomFood,
      editedInReview: false,
      alternatives: alternatives,
    );
  }

  factory DraftMealItem.fromFoodItem(
    FoodItem food, {
    required String tempId,
    double? grams,
    String source = 'manual',
    bool canSaveAsCustomFood = false,
    bool? saveAsCustomFood,
    bool editedInReview = false,
    List<NutritionAlternative> alternatives = const [],
  }) {
    final safeGrams = grams ?? food.defaultServingG;
    final resolvedNutritionSource =
        NutritionDataSource.fromFoodSource(food.source);
    return DraftMealItem(
      tempId: tempId,
      foodId: food.id,
      name: food.displayName,
      brand: food.brand,
      barcode: food.barcode,
      grams: (safeGrams.isFinite && safeGrams > 0) ? safeGrams : 100.0,
      kcalPer100g: food.kcalPer100g,
      proteinPer100g: food.proteinPer100g,
      carbsPer100g: food.carbsPer100g,
      fatPer100g: food.fatPer100g,
      fiberPer100g: food.fiberPer100g,
      householdMeasureNote: food.defaultServingLabel,
      source: source,
      nutritionSource: resolvedNutritionSource,
      canSaveAsCustomFood: canSaveAsCustomFood,
      saveAsCustomFood:
          saveAsCustomFood ?? resolvedNutritionSource.defaultSaveToBase,
      editedInReview: editedInReview,
      alternatives: alternatives,
    );
  }

  RecipeIngredient toRecipeIngredient() => RecipeIngredient(
        id: tempId,
        foodId: foodId,
        name: name,
        source: nutritionSource.apiValue,
        grams: grams,
        kcalPer100g: kcalPer100g,
        proteinPer100g: proteinPer100g,
        carbsPer100g: carbsPer100g,
        fatPer100g: fatPer100g,
        fiberPer100g: fiberPer100g,
      );

  factory DraftMealItem.fromRecipeIngredient(
    RecipeIngredient ingredient, {
    List<NutritionAlternative> alternatives = const [],
  }) {
    final safeGrams =
        (ingredient.grams.isFinite && ingredient.grams > 0)
            ? ingredient.grams
            : 100.0;
    return DraftMealItem(
      tempId: ingredient.id,
      foodId: ingredient.foodId,
      name: ingredient.name,
      grams: safeGrams,
      kcalPer100g: ingredient.kcalPer100g,
      proteinPer100g: ingredient.proteinPer100g,
      carbsPer100g: ingredient.carbsPer100g,
      fatPer100g: ingredient.fatPer100g,
      fiberPer100g: ingredient.fiberPer100g,
      source: 'recipe',
      nutritionSource: NutritionDataSource.fromApiValue(ingredient.source),
      canSaveAsCustomFood: false,
      saveAsCustomFood: false,
      alternatives: alternatives,
    );
  }
}

/// Resolves the exact subset of items that "Só salvar na base (N)" will save
/// into `custom_foods`: strictly eligible items whose switch
/// (`saveAsCustomFood`) is ON (`true`). Returns empty when `N == 0` so the
/// secondary button hides coherently with the visual state of the switches.
List<DraftMealItem> resolveItemsToSaveToCatalog(List<DraftMealItem> items) {
  return items
      .where((i) => i.isEligibleForCatalogSave && i.saveAsCustomFood)
      .toList();
}

/// Result returned by Gemini audio, dish vision, or text fallback parsing.
class AiMealParseResult {
  final String? verbatimTranscript;
  final MealType suggestedMealType;
  final List<DraftMealItem> items;
  final String? confidenceNote;

  const AiMealParseResult({
    this.verbatimTranscript,
    required this.suggestedMealType,
    required this.items,
    this.confidenceNote,
  });
}

/// Result returned by Gemini audio or text parsing in Recipe Mode.
/// Extracts all full-pot ingredients, estimated ready yield, and suggested
/// immediate serving portion so `RecipeEditorSheet` can materialize density
/// deterministically in Dart.
class AiRecipeParseResult {
  final String? verbatimTranscript;
  final String recipeName;
  final double estimatedYieldG;
  final double suggestedPortionG;
  final String? notes;
  final MealType suggestedMealType;
  final List<DraftMealItem> ingredients;

  const AiRecipeParseResult({
    this.verbatimTranscript,
    required this.recipeName,
    required this.estimatedYieldG,
    required this.suggestedPortionG,
    this.notes,
    required this.suggestedMealType,
    required this.ingredients,
  });
}

/// Structured OCR extraction of a packaged product's nutrition facts label per 100g.
class NutritionLabelOcrResult {
  final String name;
  final String? brand;
  final String category;
  final String? barcode;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final double servingG;
  final String? servingLabel;

  const NutritionLabelOcrResult({
    required this.name,
    this.brand,
    this.category = 'Embalados',
    this.barcode,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    this.fiberPer100g = 0,
    this.servingG = 100,
    this.servingLabel,
  });

  /// Converts a label OCR result into an eligible [DraftMealItem] for
  /// `ReviewItemsSheet`, preserving any scanned EAN [barcode] passthrough.
  DraftMealItem toDraftMealItem({
    required String tempId,
    String? barcodeOverride,
  }) {
    final effectiveBarcode = (barcodeOverride ?? barcode)?.trim();
    final safeGrams =
        (servingG.isFinite && servingG > 0) ? servingG.clamp(1.0, 2000.0) : 100.0;
    return DraftMealItem(
      tempId: tempId,
      name: name.trim().isEmpty ? 'Alimento escaneado' : name.trim(),
      brand: (brand != null && brand!.trim().isNotEmpty) ? brand!.trim() : null,
      barcode: (effectiveBarcode != null && effectiveBarcode.isNotEmpty)
          ? effectiveBarcode
          : null,
      grams: safeGrams,
      kcalPer100g: kcalPer100g,
      proteinPer100g: proteinPer100g,
      carbsPer100g: carbsPer100g,
      fatPer100g: fatPer100g,
      fiberPer100g: fiberPer100g,
      householdMeasureNote: (servingLabel != null && servingLabel!.trim().isNotEmpty)
          ? servingLabel!.trim()
          : '1 porção (${safeGrams.round()}g)',
      source: 'label_ocr',
      nutritionSource: NutritionDataSource.aiEstimate,
      canSaveAsCustomFood: true,
      saveAsCustomFood: false,
    );
  }
}

enum PendingAiInputKind { audio, dishPhoto, labelPhoto, text }

/// Distinguishes standard meal logging vs. recipe materialization so 1-tap
/// retry after HTTP 503 re-enters the exact originating pipeline and sheet.
enum PendingAiTargetMode { meal, recipe }

/// Preserves captured audio bytes, photo bytes, or free text when Gemini fails
/// after all transient retries (e.g., persistent HTTP 503 or offline network),
/// allowing 1-tap retry without forcing the user to re-record or re-shoot.
class PendingAiInput {
  final PendingAiInputKind kind;
  final PendingAiTargetMode targetMode;
  final Uint8List? bytes;
  final String? mimeType;
  final Duration? audioDuration;
  final String? textDescription;
  final String? textContext;
  final Uint8List? contextAudioBytes;
  final String? contextAudioMimeType;
  final Duration? contextAudioDuration;
  final String? initialBarcode;
  final String errorMessage;
  final DateTime failedAt;

  const PendingAiInput({
    required this.kind,
    this.targetMode = PendingAiTargetMode.meal,
    this.bytes,
    this.mimeType,
    this.audioDuration,
    this.textDescription,
    this.textContext,
    this.contextAudioBytes,
    this.contextAudioMimeType,
    this.contextAudioDuration,
    this.initialBarcode,
    required this.errorMessage,
    required this.failedAt,
  });

  bool get isRecipeMode => targetMode == PendingAiTargetMode.recipe;

  bool get hasTextContext =>
      textContext != null && textContext!.trim().isNotEmpty;

  bool get hasAudioContext =>
      contextAudioBytes != null && contextAudioBytes!.isNotEmpty;

  String get inputSummaryLabel {
    switch (kind) {
      case PendingAiInputKind.audio:
        final secs = audioDuration?.inSeconds ?? 0;
        final m = (secs ~/ 60).toString().padLeft(2, '0');
        final s = (secs % 60).toString().padLeft(2, '0');
        final prefix = isRecipeMode ? 'Áudio de receita' : 'Áudio gravado';
        return secs > 0
            ? '$prefix ($m:$s) preservado'
            : '$prefix preservado';
      case PendingAiInputKind.dishPhoto:
        final kb = bytes != null ? (bytes!.length / 1024).round() : 0;
        final ctxTags = <String>[
          if (hasTextContext) 'texto',
          if (hasAudioContext) 'áudio',
        ];
        final ctxSuffix =
            ctxTags.isNotEmpty ? ' + ${ctxTags.join(' + ')}' : '';
        return kb > 0
            ? 'Foto do prato ($kb KB$ctxSuffix) preservada'
            : 'Foto do prato$ctxSuffix preservada';
      case PendingAiInputKind.labelPhoto:
        final kb = bytes != null ? (bytes!.length / 1024).round() : 0;
        return kb > 0
            ? 'Foto do rótulo ($kb KB) preservada'
            : 'Foto do rótulo preservada';
      case PendingAiInputKind.text:
        return isRecipeMode
            ? 'Descrição de receita preservada para reenvio'
            : 'Descrição preservada para reenvio';
    }
  }
}

/// Resolves the most accurate [NutritionDataSource] badge for an already saved
/// [MealLogEntry] when opened in `Editar Registro`.
NutritionDataSource resolveNutritionSourceForLog(
  MealLogEntry entry, {
  FoodItem? linkedFood,
}) {
  if (linkedFood != null) {
    switch (linkedFood.source) {
      case FoodSource.taco:
        return NutritionDataSource.taco;
      case FoodSource.custom:
        return NutritionDataSource.custom;
      case FoodSource.openFoodFacts:
        return NutritionDataSource.openFoodFacts;
      case FoodSource.ai:
        return NutritionDataSource.aiEstimate;
    }
  }

  final fid = (entry.foodId ?? '').toLowerCase();
  if (fid.startsWith('taco_')) return NutritionDataSource.taco;
  if (fid.startsWith('custom_')) return NutritionDataSource.custom;
  if (fid.startsWith('off_')) return NutritionDataSource.openFoodFacts;

  switch (entry.source.toLowerCase()) {
    case 'taco':
      return NutritionDataSource.taco;
    case 'custom':
    case 'recipe':
      return NutritionDataSource.custom;
    case 'barcode':
    case 'open_food_facts':
      return NutritionDataSource.openFoodFacts;
    case 'web_search':
      return NutritionDataSource.webSearch;
    default:
      return NutritionDataSource.aiEstimate;
  }
}

/// Applies portion, meal type, and optional local-food swap changes from
/// `Editar Registro` onto a persisted [MealLogEntry], preserving exact grams
/// and stamping a fresh UTC `updatedAt` for deterministic GitHub LWW sync.
MealLogEntry applyEditedDraftToMealLog({
  required MealLogEntry original,
  required DraftMealItem edited,
  required MealType mealType,
  DateTime? now,
}) {
  final wasSwapped =
      edited.foodId != original.foodId || edited.name != original.foodName;
  final nextSource = wasSwapped
      ? switch (edited.nutritionSource) {
          NutritionDataSource.taco => 'taco',
          NutritionDataSource.custom => 'custom',
          NutritionDataSource.openFoodFacts => 'barcode',
          NutritionDataSource.webSearch => 'web_search',
          NutritionDataSource.aiEstimate => 'manual',
        }
      : original.source;

  return original.copyWith(
    foodId: edited.foodId,
    clearFoodId: edited.foodId == null,
    foodName: edited.name,
    grams: edited.grams,
    kcalPer100g: edited.kcalPer100g,
    proteinPer100g: edited.proteinPer100g,
    carbsPer100g: edited.carbsPer100g,
    fatPer100g: edited.fatPer100g,
    fiberPer100g: edited.fiberPer100g,
    source: nextSource,
    mealType: mealType,
    updatedAt: (now ?? DateTime.now()).toUtc(),
  );
}
