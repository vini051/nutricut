import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/core/utils/permission_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/recipe_ingredient.dart';
import 'package:nutricut/domain/services/recipe_nutrition_calculator.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/utils/gemini_preflight_guard.dart';
import 'package:nutricut/presentation/widgets/ai_processing_overlay.dart';
import 'package:nutricut/presentation/widgets/audio_recording_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

typedef DictateRecipeFn = Future<AiRecipeParseResult?> Function(
  BuildContext context,
);

/// Result returned when the user saves a recipe in [RecipeEditorSheet].
class RecipeEditorResult {
  final FoodItem recipe;
  final double? logPortionGrams;
  final MealType? mealType;
  final bool isEditingExisting;

  const RecipeEditorResult({
    required this.recipe,
    this.logPortionGrams,
    this.mealType,
    this.isEditingExisting = false,
  });

  bool get shouldLogPortion =>
      !isEditingExisting &&
      logPortionGrams != null &&
      logPortionGrams! > 0 &&
      mealType != null;
}

/// Reusable dark-themed bottom sheet for creating, dictating via AI audio,
/// grouping from `ReviewItemsSheet`, or editing an existing materialized recipe
/// stored directly inside `custom_foods`.
class RecipeEditorSheet extends ConsumerStatefulWidget {
  final FoodItem? existingRecipe;
  final AiRecipeParseResult? initialAiResult;
  final String? initialName;
  final List<DraftMealItem>? initialIngredients;
  final double? initialYieldG;
  final double? initialPortionG;
  final MealType? initialMealType;
  final String? initialNotes;
  final LocalFoodSearchFn? onSearchLocalFoods;
  final DictateRecipeFn? onDictateRecipeOverride;

  const RecipeEditorSheet({
    super.key,
    this.existingRecipe,
    this.initialAiResult,
    this.initialName,
    this.initialIngredients,
    this.initialYieldG,
    this.initialPortionG,
    this.initialMealType,
    this.initialNotes,
    this.onSearchLocalFoods,
    this.onDictateRecipeOverride,
  });

  static Future<RecipeEditorResult?> show(
    BuildContext context, {
    FoodItem? existingRecipe,
    AiRecipeParseResult? initialAiResult,
    String? initialName,
    List<DraftMealItem>? initialIngredients,
    double? initialYieldG,
    double? initialPortionG,
    MealType? initialMealType,
    String? initialNotes,
    LocalFoodSearchFn? onSearchLocalFoods,
    DictateRecipeFn? onDictateRecipeOverride,
  }) {
    return showModalBottomSheet<RecipeEditorResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => RecipeEditorSheet(
        existingRecipe: existingRecipe,
        initialAiResult: initialAiResult,
        initialName: initialName,
        initialIngredients: initialIngredients,
        initialYieldG: initialYieldG,
        initialPortionG: initialPortionG,
        initialMealType: initialMealType,
        initialNotes: initialNotes,
        onSearchLocalFoods: onSearchLocalFoods,
        onDictateRecipeOverride: onDictateRecipeOverride,
      ),
    );
  }

  @override
  ConsumerState<RecipeEditorSheet> createState() => _RecipeEditorSheetState();
}

class _RecipeEditorSheetState extends ConsumerState<RecipeEditorSheet> {
  static const _uuid = Uuid();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _yieldCtrl;
  late final TextEditingController _defaultPortionCtrl;
  late final TextEditingController _logPortionCtrl;

  late List<DraftMealItem> _ingredients;
  late MealType _selectedMealType;
  late final Map<MealType, GlobalKey> _mealChipKeys;
  final GlobalKey _mealScrollKey = GlobalKey();
  final ScrollController _mealScrollController = ScrollController();

  String? _transcript;
  String? _notes;
  bool _isDictating = false;
  bool _isSubmitting = false;

  bool get _isEditing => widget.existingRecipe != null;

  Set<String> get _excludedFoodIds => {
        if (widget.existingRecipe != null) widget.existingRecipe!.id,
      };

  @override
  void initState() {
    super.initState();
    final existing = widget.existingRecipe;
    final ai = widget.initialAiResult;

    if (existing != null) {
      _ingredients = (existing.recipeIngredients ?? const <RecipeIngredient>[])
          .map(DraftMealItem.fromRecipeIngredient)
          .toList();
    } else if (ai != null) {
      _ingredients = List<DraftMealItem>.from(ai.ingredients);
    } else if (widget.initialIngredients != null) {
      _ingredients = List<DraftMealItem>.from(widget.initialIngredients!);
    } else {
      _ingredients = <DraftMealItem>[];
    }

    final rawSum = _ingredients.fold<double>(0.0, (acc, i) => acc + i.grams);

    final initName = existing?.name ?? ai?.recipeName ?? widget.initialName ?? '';
    final initYield = existing?.recipeYieldG ??
        ai?.estimatedYieldG ??
        widget.initialYieldG ??
        (rawSum > 0 ? rawSum : null);
    final initPortion = existing?.defaultServingG ??
        ai?.suggestedPortionG ??
        widget.initialPortionG ??
        200.0;

    _nameCtrl = TextEditingController(text: initName);
    _yieldCtrl = TextEditingController(
      text: initYield != null && initYield > 0 ? _formatNum(initYield) : '',
    );
    _defaultPortionCtrl = TextEditingController(text: _formatNum(initPortion));
    _logPortionCtrl = TextEditingController(text: _formatNum(initPortion));

    _transcript = ai?.verbatimTranscript;
    _notes = ai?.notes ?? widget.initialNotes;
    _selectedMealType = widget.initialMealType ??
        ai?.suggestedMealType ??
        AppDateUtils.suggestMealTypeForTime();
    _mealChipKeys = {for (final type in MealType.values) type: GlobalKey()};

    if (!_isEditing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToSelectedMeal(animate: false);
      });
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _yieldCtrl.dispose();
    _defaultPortionCtrl.dispose();
    _logPortionCtrl.dispose();
    _mealScrollController.dispose();
    super.dispose();
  }

  String _formatNum(double value) {
    if (!value.isFinite || value <= 0) return '';
    final rounded = value.roundToDouble();
    if ((value - rounded).abs() < 0.05) return value.round().toString();
    return value.toStringAsFixed(1);
  }

  double _parsePositive(TextEditingController ctrl, {double fallback = 0}) {
    final parsed = double.tryParse(ctrl.text.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed <= 0) return fallback;
    return parsed;
  }

  double get _yieldG => _parsePositive(_yieldCtrl);
  double get _defaultPortionG =>
      _parsePositive(_defaultPortionCtrl, fallback: 200.0);
  double get _logPortionG => _parsePositive(_logPortionCtrl);

  double get _activePreviewPortionG =>
      _isEditing ? _defaultPortionG : (_logPortionG > 0 ? _logPortionG : _defaultPortionG);

  RecipeNutritionSummary get _summary => RecipeNutritionCalculator.calculate(
        ingredients: _ingredients.map((d) => d.toRecipeIngredient()).toList(),
        yieldG: _yieldG,
      );

  bool get _canSaveRecipe =>
      !_isSubmitting &&
      !_isDictating &&
      _nameCtrl.text.trim().isNotEmpty &&
      _summary.isValid;

  bool get _canSaveAndLog => _canSaveRecipe && _logPortionG > 0;

  void _scrollToSelectedMeal({bool animate = true}) {
    if (!mounted || !_mealScrollController.hasClients) return;
    final chipCtx = _mealChipKeys[_selectedMealType]?.currentContext;
    final viewportCtx = _mealScrollKey.currentContext;
    if (chipCtx == null || viewportCtx == null) return;
    final chipBox = chipCtx.findRenderObject() as RenderBox?;
    final viewportBox = viewportCtx.findRenderObject() as RenderBox?;
    if (chipBox == null ||
        viewportBox == null ||
        !chipBox.attached ||
        !viewportBox.attached) {
      return;
    }

    final chipOffsetInViewport = chipBox.localToGlobal(
      Offset.zero,
      ancestor: viewportBox,
    );
    final chipCenterX = chipOffsetInViewport.dx + (chipBox.size.width / 2);
    final viewportCenterX = viewportBox.size.width / 2;
    final delta = chipCenterX - viewportCenterX;
    final position = _mealScrollController.position;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    if (animate) {
      _mealScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    } else {
      _mealScrollController.jumpTo(target);
    }
  }

  LocalFoodSearchFn _resolveSearchFn() {
    if (widget.onSearchLocalFoods != null) {
      return widget.onSearchLocalFoods!;
    }
    return (q) => ref.read(foodRepositoryProvider).searchFoods(q, limit: 35);
  }

  Future<void> _dictateByAudio() async {
    if (_isDictating || _isSubmitting) return;
    await AppHaptics.selection();
    if (!mounted) return;

    setState(() => _isDictating = true);
    try {
      final hasKey = await ensureGeminiApiKeyConfigured(
        context,
        ref,
        featureLabel: 'ditar receitas por voz',
      );
      if (!hasKey || !mounted) return;

      final AiRecipeParseResult? parsed;
      if (widget.onDictateRecipeOverride != null) {
        parsed = await widget.onDictateRecipeOverride!(context);
      } else {
        final granted =
            await PermissionService.ensureMicrophonePermission(context);
        if (!granted || !mounted) return;

        final audio = await AudioRecordingSheet.show(
          context,
          initialMode: PendingAiTargetMode.recipe,
          showModeSelector: false,
        );
        if (audio == null || !mounted) return;

        final settings = await ref.read(settingsProvider.future);
        if (!mounted) return;

        unawaited(
          AiProcessingDialog.show(
            context,
            title: 'Montando sua receita...',
            subtitle:
                'Calculando ingredientes e rendimento via ${settings.geminiModel}',
          ),
        );

        try {
          parsed = await ref.read(geminiServiceProvider).parseRecipeFromAudio(
                audioBytes: audio.bytes,
                mimeType: audio.mimeType,
                model: settings.geminiModel,
              );
          ref.read(pendingAiInputProvider.notifier).clear();
          if (mounted) Navigator.of(context, rootNavigator: true).pop();
        } catch (e) {
          final isDomainValidation =
              e is AppException && e.type == AppErrorType.validation;
          if (!isDomainValidation) {
            ref.read(pendingAiInputProvider.notifier).preserve(
                  PendingAiInput(
                    kind: PendingAiInputKind.audio,
                    targetMode: PendingAiTargetMode.recipe,
                    bytes: audio.bytes,
                    mimeType: audio.mimeType,
                    audioDuration: audio.duration,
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
              AppSnackBar.showError(
                context,
                e is AppException ? e.message : 'Erro ao interpretar receita: $e',
              );
            }
          }
          return;
        }
      }

      if (!mounted || parsed == null) return;
      final ai = parsed;
      setState(() {
        if (ai.recipeName.trim().isNotEmpty) {
          _nameCtrl.text = ai.recipeName.trim();
        }
        _ingredients = List<DraftMealItem>.from(ai.ingredients);
        _yieldCtrl.text = _formatNum(ai.estimatedYieldG);
        _defaultPortionCtrl.text = _formatNum(ai.suggestedPortionG);
        _logPortionCtrl.text = _formatNum(ai.suggestedPortionG);
        _transcript = ai.verbatimTranscript;
        _notes = ai.notes;
        _selectedMealType = ai.suggestedMealType;
      });
      if (!_isEditing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToSelectedMeal(animate: true);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isDictating = false);
      } else {
        _isDictating = false;
      }
    }
  }

  Future<void> _addIngredientFromBase() async {
    await AppHaptics.selection();
    if (!mounted) return;

    final picked = await showLocalFoodPickerSheet(
      context,
      currentItem: null,
      searchLocalFoods: _resolveSearchFn(),
      excludedFoodIds: _excludedFoodIds,
    );
    if (picked == null || !mounted) return;

    final defaultGrams =
        (picked.defaultServingG.isFinite && picked.defaultServingG > 0)
            ? picked.defaultServingG
            : 100.0;
    final added = DraftMealItem(
      tempId: _uuid.v4(),
      foodId: picked.id,
      name: picked.name,
      brand: picked.brand,
      barcode: picked.barcode,
      grams: defaultGrams,
      kcalPer100g: picked.kcalPer100g,
      proteinPer100g: picked.proteinPer100g,
      carbsPer100g: picked.carbsPer100g,
      fatPer100g: picked.fatPer100g,
      fiberPer100g: picked.fiberPer100g,
      householdMeasureNote: picked.defaultServingLabel,
      source: 'recipe',
      nutritionSource: picked.source,
    );

    setState(() {
      _ingredients.add(added);
      if (_yieldG <= 0) {
        final rawSum = _ingredients.fold<double>(0.0, (a, i) => a + i.grams);
        _yieldCtrl.text = _formatNum(rawSum);
      }
    });
  }

  Future<void> _swapIngredient(int index) async {
    final current = _ingredients[index];
    await AppHaptics.selection();
    if (!mounted) return;

    final picked = await showLocalFoodPickerSheet(
      context,
      currentItem: current,
      searchLocalFoods: _resolveSearchFn(),
      excludedFoodIds: _excludedFoodIds,
    );
    if (picked == null || !mounted) return;

    setState(() {
      _ingredients[index] = current.swappedWithAlternative(picked);
    });
  }

  Future<void> _editIngredientMacros(int index) async {
    final current = _ingredients[index];
    await AppHaptics.selection();
    if (!mounted) return;

    final updated = await showDraftMacrosEditorSheet(context, item: current);
    if (updated == null || !mounted) return;

    setState(() {
      _ingredients[index] = updated;
    });
  }

  void _updateIngredientGrams(int index, double grams) {
    final safe = (grams.isFinite && grams >= 1) ? grams.clamp(1.0, 20000.0) : 1.0;
    setState(() {
      _ingredients[index] = _ingredients[index].copyWith(grams: safe);
    });
  }

  void _removeIngredient(int index) {
    AppHaptics.light();
    setState(() {
      _ingredients.removeAt(index);
    });
  }

  FoodItem _buildMaterializedRecipe() {
    final existing = widget.existingRecipe;
    final summary = _summary;
    final yieldG = summary.yieldG;
    final defaultServingG = _defaultPortionG.clamp(1.0, 5000.0);
    final recipeIngredients =
        _ingredients.map((d) => d.toRecipeIngredient()).toList();

    return FoodItem(
      id: existing?.id ?? 'recipe_${_uuid.v4()}',
      name: _nameCtrl.text.trim(),
      brand: existing?.brand,
      category: 'Receitas',
      barcode: existing?.barcode,
      source: FoodSource.custom,
      kcalPer100g: summary.kcalPer100g,
      proteinPer100g: summary.proteinPer100g,
      carbsPer100g: summary.carbsPer100g,
      fatPer100g: summary.fatPer100g,
      fiberPer100g: summary.fiberPer100g,
      defaultServingG: defaultServingG,
      defaultServingLabel:
          'Rendimento: ${yieldG.round()}g • Porção: ${defaultServingG.round()}g',
      aliases: existing?.aliases,
      recipeYieldG: yieldG,
      recipeIngredients: recipeIngredients,
      updatedAt: DateTime.now().toUtc(),
      deletedAt: null,
      syncedAt: existing?.syncedAt,
    );
  }

  Future<void> _submit({required bool logPortion}) async {
    if (_isSubmitting || _isDictating) return;
    if (!_canSaveRecipe) return;
    if (logPortion && !_canSaveAndLog) return;

    setState(() => _isSubmitting = true);
    await AppHaptics.confirm();
    if (!mounted) return;

    final recipe = _buildMaterializedRecipe();
    Navigator.of(context).pop(
      RecipeEditorResult(
        recipe: recipe,
        logPortionGrams: logPortion ? _logPortionG : null,
        mealType: logPortion ? _selectedMealType : null,
        isEditingExisting: _isEditing,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = _summary;
    final portionMacros = summary.macrosForPortion(_activePreviewPortionG);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.92,
      minChildSize: 0.55,
      maxChildSize: 0.97,
      builder: (context, scrollController) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.outline,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              _isEditing ? 'Editar Receita' : 'Nova Receita',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.violetFiber.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'Receita',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.violetFiber,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const Key('recipe_dictate_audio_button'),
                      onPressed:
                          (_isDictating || _isSubmitting) ? null : _dictateByAudio,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.emerald,
                        side: BorderSide(
                          color: AppTheme.emerald.withValues(alpha: 0.45),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      icon: _isDictating
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.emerald,
                              ),
                            )
                          : const Icon(Icons.mic_rounded, size: 16),
                      label: const Text(
                        'Ditar por áudio',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(context).pop(null),
                    ),
                  ],
                ),
              ),

              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                  children: [
                    // Transcript / Yield estimation note banner
                    if ((_transcript != null && _transcript!.isNotEmpty) ||
                        (_notes != null && _notes!.isNotEmpty)) ...[
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.auto_awesome_rounded,
                              size: 16,
                              color: AppTheme.violetFiber,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (_transcript != null &&
                                      _transcript!.isNotEmpty)
                                    Text(
                                      '"$_transcript"',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontStyle: FontStyle.italic,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  if (_notes != null && _notes!.isNotEmpty) ...[
                                    if (_transcript != null &&
                                        _transcript!.isNotEmpty)
                                      const SizedBox(height: 4),
                                    Text(
                                      _notes!,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // Metadata: Name, Yield (highlighted), Default Portion
                    TextField(
                      key: const Key('recipe_name_field'),
                      controller: _nameCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Nome da receita *',
                        hintText: 'Ex: Strogonoff de Frango Fit',
                        prefixIcon: Icon(Icons.menu_book_rounded, size: 19),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Highlighted final ready yield card
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.violetFiber.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppTheme.violetFiber.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  key: const Key('recipe_yield_field'),
                                  controller: _yieldCtrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  style: AppTheme.tabular(
                                    const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    labelText: 'Peso final pronto (g) *',
                                    suffixText: 'g',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  key: const Key('recipe_default_portion_field'),
                                  controller: _defaultPortionCtrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  style: AppTheme.tabular(
                                    const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    labelText: 'Porção padrão',
                                    suffixText: 'g',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Soma dos ingredientes: ${summary.rawTotalGrams.round()} g',
                                  key: const Key('recipe_raw_sum_text'),
                                  style: AppTheme.tabular(
                                    TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              if (summary.rawTotalGrams > 0)
                                TextButton(
                                  key: const Key('recipe_use_raw_sum_button'),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    foregroundColor: AppTheme.violetFiber,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                  ),
                                  onPressed: () {
                                    AppHaptics.selection();
                                    setState(() {
                                      _yieldCtrl.text =
                                          _formatNum(summary.rawTotalGrams);
                                    });
                                  },
                                  child: Text(
                                    'Usar soma (${summary.rawTotalGrams.round()} g)',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Live Materialized Nutrition Card (Per 100g & Current Portion)
                    Container(
                      key: const Key('recipe_nutrition_summary_card'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: scheme.outline),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Densidade Materializada (Por 100 g prontos)',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.emerald,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _MacroColumn(
                                key: const Key('recipe_per100_kcal'),
                                label: 'kcal',
                                value: '${summary.kcalPer100g.round()}',
                                color: scheme.onSurface,
                                bold: true,
                              ),
                              _MacroColumn(
                                key: const Key('recipe_per100_protein'),
                                label: 'Prot',
                                value: '${summary.proteinPer100g.toStringAsFixed(1)}g',
                                color: AppTheme.emerald,
                                bold: true,
                              ),
                              _MacroColumn(
                                key: const Key('recipe_per100_carbs'),
                                label: 'Carb',
                                value: '${summary.carbsPer100g.toStringAsFixed(1)}g',
                                color: AppTheme.skyCarbs,
                              ),
                              _MacroColumn(
                                key: const Key('recipe_per100_fat'),
                                label: 'Gord',
                                value: '${summary.fatPer100g.toStringAsFixed(1)}g',
                                color: AppTheme.amber,
                              ),
                            ],
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: Divider(height: 1),
                          ),
                          Text(
                            'Porção atual (${_activePreviewPortionG.round()} g)',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _MacroColumn(
                                key: const Key('recipe_portion_kcal'),
                                label: 'kcal',
                                value: '${portionMacros.kcal.round()}',
                                color: scheme.onSurface,
                                bold: true,
                              ),
                              _MacroColumn(
                                label: 'Prot',
                                value: '${portionMacros.protein.toStringAsFixed(1)}g',
                                color: AppTheme.emerald,
                                bold: true,
                              ),
                              _MacroColumn(
                                label: 'Carb',
                                value: '${portionMacros.carbs.toStringAsFixed(1)}g',
                                color: AppTheme.skyCarbs,
                              ),
                              _MacroColumn(
                                label: 'Gord',
                                value: '${portionMacros.fat.toStringAsFixed(1)}g',
                                color: AppTheme.amber,
                              ),
                            ],
                          ),
                          if (summary.isDensityPhysicallySuspicious) ...[
                            const SizedBox(height: 10),
                            Container(
                              key: const Key('recipe_suspicious_density_alert'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.amber.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: AppTheme.amber.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.warning_amber_rounded,
                                    size: 17,
                                    color: AppTheme.amber,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Densidade acima de 900 kcal/100g. Verifique se o "Peso final pronto (g)" não está muito baixo.',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Sub-ingredients header + list
                    Row(
                      children: [
                        Text(
                          'Ingredientes da panela (${_ingredients.length})',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    if (_ingredients.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Text(
                          'Adicione ingredientes da base local ou use "Ditar por áudio" acima.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      ...List.generate(_ingredients.length, (idx) {
                        final item = _ingredients[idx];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _RecipeIngredientCard(
                            key: ValueKey(item.tempId),
                            item: item,
                            onGramsChanged: (g) => _updateIngredientGrams(idx, g),
                            onSwap: () => _swapIngredient(idx),
                            onEditMacros: () => _editIngredientMacros(idx),
                            onRemove: () => _removeIngredient(idx),
                          ),
                        );
                      }),

                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: const Key('recipe_add_ingredient_button'),
                      onPressed: _addIngredientFromBase,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.emerald,
                        side: BorderSide(
                          color: AppTheme.emerald.withValues(alpha: 0.45),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text(
                        'Adicionar ingrediente',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),

              // Compact Sticky Footer: Inline Refeição + Porção (g) above 2 action buttons
              Container(
                key: const Key('recipe_sticky_footer'),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  border: Border(top: BorderSide(color: scheme.outline)),
                ),
                child: _isEditing
                    ? SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const Key('recipe_save_changes_button'),
                          onPressed: _canSaveRecipe
                              ? () => _submit(logPortion: false)
                              : null,
                          icon: const Icon(Icons.check_rounded),
                          label: const Text('Salvar alterações'),
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Compact horizontal row: Refeição chips + Porção (g)
                          Row(
                            children: [
                              Expanded(
                                child: KeyedSubtree(
                                  key: _mealScrollKey,
                                  child: SingleChildScrollView(
                                    controller: _mealScrollController,
                                    scrollDirection: Axis.horizontal,
                                    child: Row(
                                      children: MealType.values.map((type) {
                                        final selected =
                                            type == _selectedMealType;
                                        return Padding(
                                          key: _mealChipKeys[type],
                                          padding: EdgeInsets.only(
                                            right: type == MealType.values.last
                                                ? 0
                                                : 6,
                                          ),
                                          child: ChoiceChip(
                                            selected: selected,
                                            visualDensity: VisualDensity.compact,
                                            label: Text(
                                              type.label,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            onSelected: (_) {
                                              AppHaptics.selection();
                                              setState(
                                                () => _selectedMealType = type,
                                              );
                                              WidgetsBinding.instance
                                                  .addPostFrameCallback((_) {
                                                _scrollToSelectedMeal(
                                                  animate: true,
                                                );
                                              });
                                            },
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 108,
                                child: TextField(
                                  key: const Key('recipe_log_portion_field'),
                                  controller: _logPortionCtrl,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                        decimal: true,
                                      ),
                                  style: AppTheme.tabular(
                                    const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 9,
                                    ),
                                    labelText: 'Porção (g)',
                                    suffixText: 'g',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  key: const Key('recipe_save_only_button'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: AppTheme.emerald,
                                    side: BorderSide(
                                      color: AppTheme.emerald.withValues(
                                        alpha: 0.55,
                                      ),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 11,
                                    ),
                                  ),
                                  onPressed: _canSaveRecipe
                                      ? () => _submit(logPortion: false)
                                      : null,
                                  child: const Text(
                                    'Só salvar',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: FilledButton.icon(
                                  key: const Key('recipe_save_and_log_button'),
                                  onPressed: _canSaveAndLog
                                      ? () => _submit(logPortion: true)
                                      : null,
                                  icon: const Icon(Icons.check_rounded, size: 18),
                                  label: const Text(
                                    'Salvar e registrar',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MacroColumn extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final bool bold;

  const _MacroColumn({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    this.bold = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
        ),
        Text(
          value,
          style: AppTheme.tabular(
            TextStyle(
              fontSize: 14,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _RecipeIngredientCard extends StatefulWidget {
  final DraftMealItem item;
  final ValueChanged<double> onGramsChanged;
  final VoidCallback onSwap;
  final VoidCallback onEditMacros;
  final VoidCallback onRemove;

  const _RecipeIngredientCard({
    super.key,
    required this.item,
    required this.onGramsChanged,
    required this.onSwap,
    required this.onEditMacros,
    required this.onRemove,
  });

  @override
  State<_RecipeIngredientCard> createState() => _RecipeIngredientCardState();
}

class _RecipeIngredientCardState extends State<_RecipeIngredientCard> {
  late final TextEditingController _gramsCtrl;
  late final FocusNode _gramsFocusNode;
  bool _isUserTyping = false;

  String _formatGrams(double grams) {
    final rounded = grams.roundToDouble();
    if ((grams - rounded).abs() < 0.05) return grams.round().toString();
    return grams.toStringAsFixed(1);
  }

  @override
  void initState() {
    super.initState();
    _gramsCtrl = TextEditingController(text: _formatGrams(widget.item.grams));
    _gramsFocusNode = FocusNode();
  }

  @override
  void didUpdateWidget(covariant _RecipeIngredientCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.grams != widget.item.grams && !_isUserTyping) {
      final formatted = _formatGrams(widget.item.grams);
      if (_gramsCtrl.text != formatted) {
        _gramsCtrl.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length),
        );
      }
    }
  }

  @override
  void dispose() {
    _gramsCtrl.dispose();
    _gramsFocusNode.dispose();
    super.dispose();
  }

  void _applyDelta(double delta) {
    AppHaptics.light();
    final next = (widget.item.grams + delta).clamp(1.0, 20000.0);
    _isUserTyping = false;
    final formatted = _formatGrams(next);
    _gramsCtrl.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
    widget.onGramsChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = widget.item;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          item.name,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        buildNutritionSourceBadge(item.nutritionSource),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${item.kcal.round()} kcal • P ${item.protein.toStringAsFixed(1)}g • C ${item.carbs.toStringAsFixed(1)}g • G ${item.fat.toStringAsFixed(1)}g',
                      style: AppTheme.tabular(
                        TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: Key('recipe_swap_ing_${item.tempId}'),
                tooltip: 'Trocar ingrediente',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                icon: const Icon(
                  Icons.swap_horiz_rounded,
                  size: 18,
                  color: AppTheme.emerald,
                ),
                onPressed: widget.onSwap,
              ),
              IconButton(
                key: Key('recipe_edit_ing_${item.tempId}'),
                tooltip: 'Editar macros por 100g',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                icon: Icon(
                  Icons.tune_rounded,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
                onPressed: widget.onEditMacros,
              ),
              IconButton(
                key: Key('recipe_remove_ing_${item.tempId}'),
                tooltip: 'Remover ingrediente',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: AppTheme.coral.withValues(alpha: 0.9),
                ),
                onPressed: widget.onRemove,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _StepChip(label: '-10g', onTap: () => _applyDelta(-10)),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  key: Key('recipe_ing_grams_${item.tempId}'),
                  controller: _gramsCtrl,
                  focusNode: _gramsFocusNode,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  style: AppTheme.tabular(
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    suffixText: 'g',
                  ),
                  onChanged: (raw) {
                    _isUserTyping = true;
                    final parsed = double.tryParse(
                      raw.trim().replaceAll(',', '.'),
                    );
                    if (parsed != null && parsed > 0) {
                      widget.onGramsChanged(parsed);
                    }
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _isUserTyping = false;
                    });
                  },
                ),
              ),
              const SizedBox(width: 6),
              _StepChip(label: '+10g', onTap: () => _applyDelta(10)),
              const SizedBox(width: 6),
              _StepChip(
                label: '+50g',
                highlighted: true,
                onTap: () => _applyDelta(50),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StepChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  const _StepChip({
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: highlighted
              ? AppTheme.emerald.withValues(alpha: 0.14)
              : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: highlighted
                ? AppTheme.emerald.withValues(alpha: 0.45)
                : scheme.outline,
          ),
        ),
        child: Text(
          label,
          style: AppTheme.tabular(
            TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: highlighted ? AppTheme.emerald : scheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
