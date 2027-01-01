import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';

typedef LocalFoodSearchFn = Future<List<FoodItem>> Function(String query);

/// Opens the shared local food picker (`Alternativas da busca` + live SQLite
/// search across `TACO` & `Personalizados`), optionally excluding [excludedFoodIds]
/// (used by `RecipeEditorSheet` to prevent self-referencing an edited recipe).
Future<NutritionAlternative?> showLocalFoodPickerSheet(
  BuildContext context, {
  DraftMealItem? currentItem,
  required LocalFoodSearchFn searchLocalFoods,
  Set<String> excludedFoodIds = const {},
}) {
  return showModalBottomSheet<NutritionAlternative>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _FoodSwapBottomSheet(
      currentItem: currentItem,
      searchLocalFoods: searchLocalFoods,
      excludedFoodIds: excludedFoodIds,
    ),
  );
}

/// Opens the shared compact per-100g macro editor sheet for a [DraftMealItem].
Future<DraftMealItem?> showDraftMacrosEditorSheet(
  BuildContext context, {
  required DraftMealItem item,
}) {
  return showModalBottomSheet<DraftMealItem>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _EditDraftMacrosSheet(item: item),
  );
}

/// Shared discrete origin badge (`Base Pessoal`, `TACO`, `OpenFoodFacts`,
/// `Pesquisa Web`, `Estimativa IA`).
Widget buildNutritionSourceBadge(
  NutritionDataSource source, {
  bool includeKey = false,
}) {
  return _NutritionSourceBadge(source: source, includeKey: includeKey);
}

class ReviewConfirmResult {
  final List<DraftMealItem> items;
  final MealType mealType;
  final bool saveCustomFoods;
  final bool deleteRequested;
  final bool saveToCatalogOnly;
  final bool groupAsRecipeRequested;

  const ReviewConfirmResult({
    required this.items,
    required this.mealType,
    required this.saveCustomFoods,
    this.deleteRequested = false,
    this.saveToCatalogOnly = false,
    this.groupAsRecipeRequested = false,
  });
}

/// Golden Rule Human-in-the-Loop Confirmation Bottom Sheet.
/// Every AI (audio/vision/text), barcode, or manual portion passes through here
/// so the user can adjust grams (-10g / +10g / +50g or direct typing), swap
/// between retained `CUSTOM`/`TACO` alternatives or live SQLite search, edit
/// item macros, opt-in per item to "Salvar nos Meus Alimentos", save directly
/// to catalog only ("Só salvar na base"), remove unwanted items, choose the
/// meal period, and confirm explicitly.
class ReviewItemsSheet extends StatefulWidget {
  final List<DraftMealItem> initialItems;
  final MealType initialMealType;
  final String? headerBadgeText;
  final String? transcriptOrSummary;
  final String? confidenceNote;
  final String confirmLabel;
  final bool isEditingExisting;
  final LocalFoodSearchFn? onSearchLocalFoods;

  const ReviewItemsSheet({
    super.key,
    required this.initialItems,
    required this.initialMealType,
    this.headerBadgeText,
    this.transcriptOrSummary,
    this.confidenceNote,
    this.confirmLabel = 'Confirmar e Registrar',
    this.isEditingExisting = false,
    this.onSearchLocalFoods,
  });

  static Future<ReviewConfirmResult?> show(
    BuildContext context, {
    required List<DraftMealItem> items,
    required MealType mealType,
    String? headerBadgeText,
    String? transcriptOrSummary,
    String? confidenceNote,
    String confirmLabel = 'Confirmar e Registrar',
    bool isEditingExisting = false,
    LocalFoodSearchFn? onSearchLocalFoods,
  }) {
    return showModalBottomSheet<ReviewConfirmResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ReviewItemsSheet(
        initialItems: items,
        initialMealType: mealType,
        headerBadgeText: headerBadgeText,
        transcriptOrSummary: transcriptOrSummary,
        confidenceNote: confidenceNote,
        confirmLabel: confirmLabel,
        isEditingExisting: isEditingExisting,
        onSearchLocalFoods: onSearchLocalFoods,
      ),
    );
  }

  @override
  State<ReviewItemsSheet> createState() => _ReviewItemsSheetState();
}

class _ReviewItemsSheetState extends State<ReviewItemsSheet> {
  late List<DraftMealItem> _items;
  final List<({int index, DraftMealItem item})> _removedHistory = [];
  int _addedSeq = 0;
  bool _isSubmitting = false;
  late MealType _selectedMealType;
  late final Map<MealType, GlobalKey> _mealChipKeys;
  final GlobalKey _mealScrollKey = GlobalKey();
  final ScrollController _mealScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    // Respect each DraftMealItem's asymmetric saveAsCustomFood state
    // (true by default for OFF/WEB_SEARCH, false for AI_ESTIMATE/TACO/CUSTOM).
    _items = List<DraftMealItem>.from(widget.initialItems);
    _selectedMealType = widget.initialMealType;
    _mealChipKeys = {for (final type in MealType.values) type: GlobalKey()};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToSelectedMeal();
    });
  }

  @override
  void dispose() {
    _mealScrollController.dispose();
    super.dispose();
  }

  void _scrollToSelectedMeal() {
    if (!mounted || !_mealScrollController.hasClients) return;
    final position = _mealScrollController.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return;
    }

    final chipContext = _mealChipKeys[_selectedMealType]?.currentContext;
    final scrollContext = _mealScrollKey.currentContext;
    if (chipContext == null || scrollContext == null) return;

    final chipBox = chipContext.findRenderObject() as RenderBox?;
    final scrollBox = scrollContext.findRenderObject() as RenderBox?;
    if (chipBox == null ||
        scrollBox == null ||
        !chipBox.attached ||
        !scrollBox.attached) {
      return;
    }

    final chipOffsetInScroll = chipBox.localToGlobal(
      Offset.zero,
      ancestor: scrollBox,
    );
    final chipCenter = chipOffsetInScroll.dx + (chipBox.size.width / 2);
    final viewportCenter = scrollBox.size.width / 2;
    final rawTarget = position.pixels + (chipCenter - viewportCenter);
    final clampedTarget = rawTarget.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    if ((clampedTarget - position.pixels).abs() < 1.0) return;
    _mealScrollController.animateTo(
      clampedTarget,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  LocalFoodSearchFn? _resolveLocalSearchFn() {
    if (widget.onSearchLocalFoods != null) return widget.onSearchLocalFoods;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final repo = container.read(foodRepositoryProvider);
      return (query) => repo.searchFoods(query, limit: 30);
    } catch (_) {
      return null;
    }
  }

  double get _minAllowedGrams =>
      (widget.isEditingExisting || _items.length > 1) ? 0.0 : 1.0;

  double get _totalKcal => _items.fold(0, (s, i) => s + i.kcal);
  double get _totalProtein => _items.fold(0, (s, i) => s + i.protein);
  double get _totalCarbs => _items.fold(0, (s, i) => s + i.carbs);
  double get _totalFat => _items.fold(0, (s, i) => s + i.fat);

  bool get _isZeroDeleteState =>
      widget.isEditingExisting &&
      _items.isNotEmpty &&
      _items.every((i) => i.grams <= 0);

  void _adjustGrams(int index, double delta) {
    AppHaptics.selection();
    setState(() {
      final item = _items[index];
      final next = (item.grams + delta).clamp(_minAllowedGrams, 5000.0);
      _items[index] = item.copyWith(grams: next);
    });
  }

  void _setGramsDirect(int index, double grams) {
    if (!grams.isFinite) return;
    setState(() {
      final clamped = grams.clamp(_minAllowedGrams, 5000.0);
      _items[index] = _items[index].copyWith(grams: clamped);
    });
  }

  void _toggleSaveCustomFood(int index, bool value) {
    AppHaptics.selection();
    setState(() {
      _items[index] = _items[index].copyWith(saveAsCustomFood: value);
    });
  }

  Future<void> _swapItemFood(int index) async {
    final current = _items[index];
    final searchFn = _resolveLocalSearchFn();
    await AppHaptics.selection();
    if (!mounted) return;

    final chosen = await showModalBottomSheet<NutritionAlternative>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _FoodSwapBottomSheet(
        currentItem: current,
        searchLocalFoods: searchFn,
      ),
    );

    if (chosen != null && mounted && index < _items.length) {
      await AppHaptics.confirm();
      if (!mounted) return;
      setState(() {
        _items[index] = _items[index].swappedWithAlternative(chosen);
      });
    }
  }

  Future<void> _addItemFromBase() async {
    final searchFn = _resolveLocalSearchFn();
    await AppHaptics.selection();
    if (!mounted) return;

    final chosen = await showModalBottomSheet<NutritionAlternative>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _FoodSwapBottomSheet(
        currentItem: null,
        searchLocalFoods: searchFn,
      ),
    );

    if (chosen != null && mounted) {
      await AppHaptics.confirm();
      if (!mounted) return;
      final defaultGrams =
          (chosen.defaultServingG.isFinite && chosen.defaultServingG > 0)
              ? chosen.defaultServingG
              : 100.0;
      setState(() {
        _items.add(
          DraftMealItem(
            tempId: 'added_${DateTime.now().microsecondsSinceEpoch}_${_addedSeq++}',
            foodId: chosen.id,
            name: chosen.name,
            brand: chosen.brand,
            barcode: chosen.barcode,
            grams: defaultGrams,
            kcalPer100g: chosen.kcalPer100g,
            proteinPer100g: chosen.proteinPer100g,
            carbsPer100g: chosen.carbsPer100g,
            fatPer100g: chosen.fatPer100g,
            fiberPer100g: chosen.fiberPer100g,
            householdMeasureNote: chosen.defaultServingLabel,
            source: 'manual',
            nutritionSource: chosen.source,
            canSaveAsCustomFood: false,
            saveAsCustomFood: false,
          ),
        );
      });
    }
  }

  Future<void> _editExternalItemMacros(int index) async {
    final current = _items[index];
    await AppHaptics.selection();
    if (!mounted) return;

    final edited = await showModalBottomSheet<DraftMealItem>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _EditDraftMacrosSheet(item: current),
    );

    if (edited != null && mounted && index < _items.length) {
      await AppHaptics.confirm();
      if (!mounted) return;
      setState(() {
        _items[index] = edited;
      });
    }
  }

  Future<void> _removeItem(int index) async {
    if (widget.isEditingExisting) {
      await AppHaptics.medium();
      if (mounted) {
        Navigator.of(context).pop(
          ReviewConfirmResult(
            items: const [],
            mealType: _selectedMealType,
            saveCustomFoods: false,
            deleteRequested: true,
          ),
        );
      }
      return;
    }

    await AppHaptics.light();
    if (!mounted || index >= _items.length) return;
    setState(() {
      final removed = _items.removeAt(index);
      _removedHistory.add((index: index, item: removed));
    });
  }

  void _undoLastRemoved() {
    if (_removedHistory.isEmpty) return;
    AppHaptics.selection();
    setState(() {
      final last = _removedHistory.removeLast();
      final insertAt = last.index.clamp(0, _items.length);
      _items.insert(insertAt, last.item);
    });
  }

  void _restoreAllRemoved() {
    if (_removedHistory.isEmpty) return;
    AppHaptics.confirm();
    setState(() {
      while (_removedHistory.isNotEmpty) {
        final entry = _removedHistory.removeLast();
        final insertAt = entry.index.clamp(0, _items.length);
        _items.insert(insertAt, entry.item);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final activeItems = _items.where((i) => i.grams > 0).toList();
    final canConfirm = widget.isEditingExisting
        ? _items.isNotEmpty
        : activeItems.isNotEmpty;

    final catalogItemsToSave = widget.isEditingExisting
        ? const <DraftMealItem>[]
        : resolveItemsToSaveToCatalog(_items);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.90,
      minChildSize: 0.48,
      maxChildSize: 0.95,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 14, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                widget.isEditingExisting
                                    ? 'Editar Registro'
                                    : 'Revisar e Confirmar',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (widget.headerBadgeText != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.emerald.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    widget.headerBadgeText!,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.emerald,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.isEditingExisting
                                ? 'Ajuste a gramatura, troque o alimento na base ou toque na lixeira.'
                                : 'Ajuste porções, troque itens da base ou edite macros antes de salvar.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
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
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: [
                    // Transcript / AI Context Box
                    if (widget.transcriptOrSummary != null &&
                        widget.transcriptOrSummary!.isNotEmpty) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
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
                              color: AppTheme.emerald,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '"${widget.transcriptOrSummary!}"',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontStyle: FontStyle.italic,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  if (widget.confidenceNote != null &&
                                      widget.confidenceNote!.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      widget.confidenceNote!,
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
                      const SizedBox(height: 14),
                    ],

                    // Meal period selector chips
                    Text(
                      'Refeição',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    KeyedSubtree(
                      key: _mealScrollKey,
                      child: SingleChildScrollView(
                        key: const Key('review_meal_chips_scroll'),
                        controller: _mealScrollController,
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: MealType.values.map((type) {
                            final selected = type == _selectedMealType;
                            return Padding(
                              key: _mealChipKeys[type],
                              padding: EdgeInsets.only(
                                right: type == MealType.values.last ? 0 : 8,
                              ),
                              child: ChoiceChip(
                                selected: selected,
                                avatar: Icon(
                                  type.icon,
                                  size: 16,
                                  color: selected
                                      ? scheme.onPrimaryContainer
                                      : scheme.onSurfaceVariant,
                                ),
                                label: Text(type.label),
                                onSelected: (_) {
                                  AppHaptics.selection();
                                  setState(() => _selectedMealType = type);
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    _scrollToSelectedMeal();
                                  });
                                },
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Inline undo strip when items were removed during this review session
                    if (!widget.isEditingExisting &&
                        _items.isNotEmpty &&
                        _removedHistory.isNotEmpty) ...[
                      Container(
                        key: const Key('review_undo_banner'),
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.history_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _removedHistory.length == 1
                                    ? '1 item removido nesta revisão'
                                    : '${_removedHistory.length} itens removidos nesta revisão',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            TextButton(
                              key: const Key('review_undo_remove_button'),
                              onPressed: _undoLastRemoved,
                              style: TextButton.styleFrom(
                                foregroundColor: AppTheme.emerald,
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                              child: const Text(
                                'Desfazer',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    // Editable items list OR recoverable empty state
                    if (_items.isEmpty)
                      Container(
                        key: const Key('review_empty_state'),
                        margin: const EdgeInsets.symmetric(vertical: 12),
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.restaurant_menu_rounded,
                              size: 32,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Todos os itens foram removidos.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Restaure os itens removidos ou adicione um alimento da base local.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                if (_removedHistory.isNotEmpty)
                                  FilledButton.tonalIcon(
                                    key: const Key('review_restore_items_button'),
                                    onPressed: _restoreAllRemoved,
                                    icon: const Icon(
                                      Icons.restore_rounded,
                                      size: 18,
                                    ),
                                    label: Text(
                                      _removedHistory.length == 1
                                          ? 'Restaurar item'
                                          : 'Restaurar itens (${_removedHistory.length})',
                                    ),
                                  ),
                                OutlinedButton.icon(
                                  key: const Key(
                                    'review_add_from_base_empty_button',
                                  ),
                                  onPressed: _addItemFromBase,
                                  icon: const Icon(Icons.add_rounded, size: 18),
                                  label: const Text('Adicionar da base'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                    else ...[
                      ...List.generate(_items.length, (idx) {
                        final item = _items[idx];
                        final isEligible = item.isEligibleForCatalogSave;
                        final showOptInToggle =
                            !widget.isEditingExisting && isEligible;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _EditableDraftItemCard(
                            key: ValueKey(item.tempId),
                            item: item,
                            isDark: isDark,
                            canRemove: true,
                            canSwap: true,
                            canEditMacros: !widget.isEditingExisting,
                            showOptInSaveToggle: showOptInToggle,
                            allowZero:
                                widget.isEditingExisting || _items.length > 1,
                            highlightDeleteIcon: widget.isEditingExisting,
                            onDelta: (delta) => _adjustGrams(idx, delta),
                            onDirectGrams: (g) => _setGramsDirect(idx, g),
                            onRemove: () => _removeItem(idx),
                            onSwap: () => _swapItemFood(idx),
                            onEditMacros: () => _editExternalItemMacros(idx),
                            onToggleSaveCustomFood: (v) =>
                                _toggleSaveCustomFood(idx, v),
                          ),
                        );
                      }),
                      if (!widget.isEditingExisting)
                        Padding(
                          padding: const EdgeInsets.only(top: 2, bottom: 4),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final showRecipeBtn = activeItems.length >= 2;
                              final addLabel = showRecipeBtn
                                  ? 'Adicionar'
                                  : 'Adicionar da base';
                              const recipeLabel = 'Criar Receita';
                              final scaler = MediaQuery.textScalerOf(context);
                              final textDir = Directionality.of(context);

                              double sharedFontSize = 12.5;
                              const double iconSize = 15.0;
                              const double iconGap = 4.0;
                              const double hPad = 8.0;
                              const double rowGap = 8.0;
                              const int addFlex = 43;
                              const int recipeFlex = 57;

                              if (showRecipeBtn &&
                                  constraints.maxWidth.isFinite &&
                                  constraints.maxWidth > 0) {
                                final addBudget =
                                    ((constraints.maxWidth - rowGap) *
                                            addFlex /
                                            (addFlex + recipeFlex)) -
                                        (hPad * 2) -
                                        iconSize -
                                        iconGap -
                                        4.0;
                                final recipeBudget =
                                    ((constraints.maxWidth - rowGap) *
                                            recipeFlex /
                                            (addFlex + recipeFlex)) -
                                        (hPad * 2) -
                                        iconSize -
                                        iconGap -
                                        4.0;

                                double measureWidth(String text, double size) {
                                  final tp = TextPainter(
                                    text: TextSpan(
                                      text: text,
                                      style: TextStyle(
                                        fontSize: size,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    maxLines: 1,
                                    textScaler: scaler,
                                    textDirection: textDir,
                                  )..layout();
                                  return tp.width;
                                }

                                // Step down ONE uniform font size across both buttons
                                // only if either label would exceed its slot budget.
                                while (sharedFontSize > 9.5 &&
                                    (measureWidth(addLabel, sharedFontSize) >
                                            addBudget ||
                                        measureWidth(
                                              recipeLabel,
                                              sharedFontSize,
                                            ) >
                                            recipeBudget)) {
                                  sharedFontSize -= 0.5;
                                }
                              }

                              final sharedTextStyle = TextStyle(
                                fontSize: sharedFontSize,
                                fontWeight: FontWeight.w700,
                              );

                              return Row(
                                key: const Key('review_scrollable_actions_row'),
                                children: [
                                  Expanded(
                                    flex: showRecipeBtn ? addFlex : 1,
                                    child: OutlinedButton(
                                      key: const Key(
                                        'review_add_from_base_button',
                                      ),
                                      onPressed: _addItemFromBase,
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: AppTheme.emerald,
                                        side: BorderSide(
                                          color: AppTheme.emerald.withValues(
                                            alpha: 0.45,
                                          ),
                                        ),
                                        minimumSize: const Size(0, 40),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: hPad,
                                          vertical: 10,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          const Icon(
                                            Icons.add_rounded,
                                            size: iconSize,
                                          ),
                                          const SizedBox(width: iconGap),
                                          Text(
                                            addLabel,
                                            maxLines: 1,
                                            softWrap: false,
                                            style: sharedTextStyle,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (showRecipeBtn) ...[
                                    const SizedBox(width: rowGap),
                                    Expanded(
                                      flex: recipeFlex,
                                      child: OutlinedButton(
                                        key: const Key(
                                          'review_group_as_recipe_button',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: AppTheme.violetFiber,
                                          side: BorderSide(
                                            color: AppTheme.violetFiber
                                                .withValues(alpha: 0.5),
                                          ),
                                          minimumSize: const Size(0, 40),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: hPad,
                                            vertical: 10,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                          ),
                                        ),
                                        onPressed: _isSubmitting
                                            ? null
                                            : () async {
                                                setState(
                                                  () => _isSubmitting = true,
                                                );
                                                await AppHaptics.selection();
                                                if (!context.mounted) return;
                                                Navigator.of(context).pop(
                                                  ReviewConfirmResult(
                                                    items: activeItems,
                                                    mealType: _selectedMealType,
                                                    saveCustomFoods: false,
                                                    groupAsRecipeRequested:
                                                        true,
                                                  ),
                                                );
                                              },
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            const Icon(
                                              Icons.menu_book_rounded,
                                              size: iconSize,
                                            ),
                                            const SizedBox(width: iconGap),
                                            Text(
                                              recipeLabel,
                                              maxLines: 1,
                                              softWrap: false,
                                              style: sharedTextStyle,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              );
                            },
                          ),
                        ),
                    ],
                  ],
                ),
              ),

              // Decluttered Sticky Footer: Total + optional Só salvar na base (N) + Confirmar e Registrar
              Container(
                key: const Key('review_sticky_footer'),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  border: Border(top: BorderSide(color: scheme.outline)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: _MiniTotalPill(
                            label: 'Total',
                            value: '${_totalKcal.round()} kcal',
                            color: scheme.onSurface,
                            bold: true,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: _MiniTotalPill(
                            label: 'Prot',
                            value: '${_totalProtein.toStringAsFixed(1)}g',
                            color: AppTheme.emerald,
                            bold: true,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: _MiniTotalPill(
                            label: 'Carb',
                            value: '${_totalCarbs.toStringAsFixed(1)}g',
                            color: AppTheme.skyCarbs,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: _MiniTotalPill(
                            label: 'Gord',
                            value: '${_totalFat.toStringAsFixed(1)}g',
                            color: AppTheme.amber,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (!widget.isEditingExisting &&
                        catalogItemsToSave.isNotEmpty) ...[
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: const Key('review_save_catalog_only_button'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.emerald,
                            side: BorderSide(
                              color: AppTheme.emerald.withValues(alpha: 0.55),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _isSubmitting
                              ? null
                              : () async {
                                  setState(() => _isSubmitting = true);
                                  await AppHaptics.confirm();
                                  if (!context.mounted) return;
                                  Navigator.of(context).pop(
                                    ReviewConfirmResult(
                                      items: catalogItemsToSave,
                                      mealType: _selectedMealType,
                                      saveCustomFoods: true,
                                      saveToCatalogOnly: true,
                                    ),
                                  );
                                },
                          icon: const Icon(
                            Icons.bookmark_add_outlined,
                            size: 16,
                          ),
                          label: Text(
                            'Só salvar na base (${catalogItemsToSave.length})',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const Key('review_confirm_button'),
                        style: _isZeroDeleteState
                            ? FilledButton.styleFrom(
                                backgroundColor: AppTheme.coral,
                                foregroundColor: Colors.white,
                              )
                            : null,
                        onPressed: (!canConfirm || _isSubmitting)
                            ? null
                            : () async {
                                setState(() => _isSubmitting = true);
                                await AppHaptics.confirm();
                                if (!context.mounted) return;
                                if (_isZeroDeleteState) {
                                  Navigator.of(context).pop(
                                    ReviewConfirmResult(
                                      items: const [],
                                      mealType: _selectedMealType,
                                      saveCustomFoods: false,
                                      deleteRequested: true,
                                    ),
                                  );
                                  return;
                                }
                                final anyOptedIn = activeItems.any(
                                  (i) => i.saveAsCustomFood,
                                );
                                Navigator.of(context).pop(
                                  ReviewConfirmResult(
                                    items: activeItems,
                                    mealType: _selectedMealType,
                                    saveCustomFoods: anyOptedIn,
                                  ),
                                );
                              },
                        icon: Icon(
                          _isZeroDeleteState
                              ? Icons.delete_outline_rounded
                              : Icons.check_rounded,
                        ),
                        label: Text(
                          _isZeroDeleteState
                              ? 'Excluir registro (0g)'
                              : widget.confirmLabel,
                        ),
                      ),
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

/// High-contrast per-item opt-in switch ("Salvar nos Meus Alimentos") keeping
/// crisp Dark Mode visibility when off (`#9CA3AF` thumb on `#2A2F3A` track with
/// `#4B5563` outline) and emerald accent when explicitly enabled by the user.
class _ItemOptInSaveSwitch extends StatelessWidget {
  final String itemTempId;
  final bool value;
  final bool isDark;
  final ValueChanged<bool> onChanged;

  const _ItemOptInSaveSwitch({
    required this.itemTempId,
    required this.value,
    required this.isDark,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inactiveThumb = isDark
        ? const Color(0xFF9CA3AF)
        : const Color(0xFF64748B);
    final inactiveTrack = isDark
        ? const Color(0xFF2A2F3A)
        : const Color(0xFFE2E8F0);
    final inactiveOutline = isDark
        ? const Color(0xFF4B5563)
        : const Color(0xFF94A3B8);

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            Icon(
              Icons.bookmark_add_outlined,
              size: 14,
              color: value ? AppTheme.emerald : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Salvar nos Meus Alimentos',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: value ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
            SizedBox(
              height: 30,
              child: Transform.scale(
                scale: 0.82,
                alignment: Alignment.centerRight,
                child: Switch(
                  key: Key('review_save_item_$itemTempId'),
                  value: value,
                  onChanged: onChanged,
                  activeThumbColor: Colors.white,
                  activeTrackColor: AppTheme.emerald,
                  inactiveThumbColor: inactiveThumb,
                  inactiveTrackColor: inactiveTrack,
                  trackOutlineColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return Colors.transparent;
                    }
                    return inactiveOutline;
                  }),
                  trackOutlineWidth: WidgetStateProperty.all(1.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditableDraftItemCard extends StatefulWidget {
  final DraftMealItem item;
  final bool isDark;
  final bool canRemove;
  final bool canSwap;
  final bool canEditMacros;
  final bool showOptInSaveToggle;
  final bool allowZero;
  final bool highlightDeleteIcon;
  final ValueChanged<double> onDelta;
  final ValueChanged<double> onDirectGrams;
  final VoidCallback onRemove;
  final VoidCallback onSwap;
  final VoidCallback onEditMacros;
  final ValueChanged<bool> onToggleSaveCustomFood;

  const _EditableDraftItemCard({
    super.key,
    required this.item,
    required this.isDark,
    required this.canRemove,
    required this.canSwap,
    required this.canEditMacros,
    required this.showOptInSaveToggle,
    required this.allowZero,
    required this.highlightDeleteIcon,
    required this.onDelta,
    required this.onDirectGrams,
    required this.onRemove,
    required this.onSwap,
    required this.onEditMacros,
    required this.onToggleSaveCustomFood,
  });

  @override
  State<_EditableDraftItemCard> createState() => _EditableDraftItemCardState();
}

class _EditableDraftItemCardState extends State<_EditableDraftItemCard> {
  late final TextEditingController _gramsCtrl;
  final FocusNode _focusNode = FocusNode();
  bool _isUserTyping = false;

  String _formatGrams(double grams) {
    final rounded = grams.roundToDouble();
    if ((grams - rounded).abs() < 0.05) {
      return grams.round().toString();
    }
    return grams.toStringAsFixed(1);
  }

  @override
  void initState() {
    super.initState();
    _gramsCtrl = TextEditingController(text: _formatGrams(widget.item.grams));
  }

  @override
  void didUpdateWidget(covariant _EditableDraftItemCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Sync controller whenever grams changes from outside (e.g., quick buttons)
    // even while the TextField has focus; only skip during live keystrokes.
    if (!_isUserTyping &&
        (oldWidget.item.grams - widget.item.grams).abs() >= 0.01) {
      _setControllerTextSynced(_formatGrams(widget.item.grams));
    }
  }

  void _setControllerTextSynced(String text) {
    if (_gramsCtrl.text == text) return;
    _gramsCtrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _handleQuickDelta(double delta) {
    final minAllowed = widget.allowZero ? 0.0 : 1.0;
    final next = (widget.item.grams + delta).clamp(minAllowed, 5000.0);
    _isUserTyping = false;
    _setControllerTextSynced(_formatGrams(next));
    widget.onDelta(delta);
  }

  @override
  void dispose() {
    _gramsCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final item = widget.item;
    final isZero = item.grams <= 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isZero
              ? AppTheme.coral.withValues(alpha: 0.6)
              : scheme.outline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  item.name,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (widget.canRemove)
                IconButton(
                  key: Key('review_delete_item_${item.tempId}'),
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.all(4),
                    minimumSize: const Size(28, 28),
                  ),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Remover item',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: widget.highlightDeleteIcon
                        ? AppTheme.coral.withValues(alpha: 0.9)
                        : scheme.onSurfaceVariant,
                  ),
                  onPressed: widget.onRemove,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _NutritionSourceBadge(source: item.nutritionSource),
              if (widget.canSwap)
                InkWell(
                  key: Key('review_swap_item_${item.tempId}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onSwap,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.swap_horiz_rounded,
                          size: 13,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          'Trocar',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (widget.canEditMacros)
                InkWell(
                  key: Key('review_edit_macros_${item.tempId}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onEditMacros,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.tune_rounded,
                          size: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          'Editar',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (item.householdMeasureNote != null &&
              item.householdMeasureNote!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              item.householdMeasureNote!,
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 5),

          // Live recalculated macro line
          Text(
            isZero
                ? '0g — será removido ao confirmar'
                : '${item.kcal.round()} kcal  |  ${item.protein.toStringAsFixed(1)}g Prot  •  ${item.carbs.toStringAsFixed(1)}g Carb  •  ${item.fat.toStringAsFixed(1)}g Gord',
            style: AppTheme.tabular(
              TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: isZero ? AppTheme.coral : AppTheme.emerald,
              ),
            ),
          ),
          const SizedBox(height: 8),

          // Quick +/- adjusters & direct grams field
          Row(
            children: [
              _QuickAdjustButton(
                label: '-10g',
                onTap: () => _handleQuickDelta(-10),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 78,
                child: TextField(
                  key: Key('review_grams_field_${item.tempId}'),
                  controller: _gramsCtrl,
                  focusNode: _focusNode,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  textAlign: TextAlign.center,
                  style: AppTheme.tabular(
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    suffixText: 'g',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 9,
                    ),
                  ),
                  onChanged: (raw) {
                    _isUserTyping = true;
                    final trimmed = raw.trim();
                    if (trimmed.isEmpty) {
                      if (widget.allowZero) {
                        widget.onDirectGrams(0);
                      }
                    } else {
                      final parsed = double.tryParse(
                        trimmed.replaceAll(',', '.'),
                      );
                      if (parsed != null && parsed.isFinite) {
                        if (parsed > 0 || (widget.allowZero && parsed == 0)) {
                          widget.onDirectGrams(parsed);
                        }
                      }
                    }
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _isUserTyping = false;
                    });
                  },
                ),
              ),
              const SizedBox(width: 6),
              _QuickAdjustButton(
                label: '+10g',
                onTap: () => _handleQuickDelta(10),
              ),
              const SizedBox(width: 6),
              _QuickAdjustButton(
                label: '+50g',
                onTap: () => _handleQuickDelta(50),
                highlighted: true,
              ),
            ],
          ),

          if (widget.showOptInSaveToggle) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: scheme.outline.withValues(alpha: 0.6)),
            _ItemOptInSaveSwitch(
              itemTempId: item.tempId,
              value: item.saveAsCustomFood,
              isDark: widget.isDark,
              onChanged: widget.onToggleSaveCustomFood,
            ),
          ],
        ],
      ),
    );
  }
}

/// Local swap/add bottom sheet with up to 2 sections:
/// 1. In-memory search alternatives (`CUSTOM` & `TACO` from `lookup_nutrition_data`)
/// 2. Live instant SQLite search (`TACO` + `Personalizados`)
class _FoodSwapBottomSheet extends StatefulWidget {
  final DraftMealItem? currentItem;
  final LocalFoodSearchFn? searchLocalFoods;
  final Set<String> excludedFoodIds;

  const _FoodSwapBottomSheet({
    required this.currentItem,
    this.searchLocalFoods,
    this.excludedFoodIds = const {},
  });

  @override
  State<_FoodSwapBottomSheet> createState() => _FoodSwapBottomSheetState();
}

class _FoodSwapBottomSheetState extends State<_FoodSwapBottomSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<FoodItem> _searchResults = const [];
  bool _searching = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    if (widget.searchLocalFoods != null) {
      _runSearch('');
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 160), () {
      _runSearch(value);
    });
  }

  Future<void> _runSearch(String query) async {
    final searchFn = widget.searchLocalFoods;
    if (searchFn == null) return;
    if (mounted) setState(() => _searching = true);
    try {
      final results = await searchFn(query);
      final filtered = widget.excludedFoodIds.isEmpty
          ? results
          : results
              .where((f) => !widget.excludedFoodIds.contains(f.id))
              .toList();
      if (mounted) {
        setState(() {
          _searchResults = filtered;
          _searching = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _searching = false);
    }
  }

  String _formatGramsLabel(double grams) {
    final rounded = grams.roundToDouble();
    if ((grams - rounded).abs() < 0.05) {
      return grams.round().toString();
    }
    return grams.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current = widget.currentItem;
    final isSwapMode = current != null;
    final rawAlternatives =
        current?.alternatives ?? const <NutritionAlternative>[];
    final alternatives = widget.excludedFoodIds.isEmpty
        ? rawAlternatives
        : rawAlternatives
            .where((a) => !widget.excludedFoodIds.contains(a.id))
            .toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.50,
      maxChildSize: 0.94,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isSwapMode
                                ? 'Trocar Alimento'
                                : 'Adicionar da Base Local',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: scheme.onSurface,
                            ),
                          ),
                          Text(
                            isSwapMode
                                ? 'A porção atual (${_formatGramsLabel(current.grams)}g) será mantida.'
                                : 'Escolha um alimento da Tabela TACO ou dos Meus Alimentos.',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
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
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    // Section 1: In-memory alternatives from lookup_nutrition_data
                    if (alternatives.isNotEmpty) ...[
                      Text(
                        'Alternativas da busca',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.emerald,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ...alternatives.map((alt) {
                        final isSelected =
                            current?.foodId != null && current!.foodId == alt.id;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _SwapOptionTile(
                            key: Key('swap_alt_${alt.id}'),
                            name: alt.name,
                            source: alt.source,
                            portionMeta: alt.defaultServingLabel ??
                                '${alt.defaultServingG.round()}g',
                            kcalPer100g: alt.kcalPer100g,
                            proteinPer100g: alt.proteinPer100g,
                            carbsPer100g: alt.carbsPer100g,
                            fatPer100g: alt.fatPer100g,
                            isCurrent: isSelected,
                            onTap: () => Navigator.of(context).pop(alt),
                          ),
                        );
                      }),
                      const SizedBox(height: 12),
                    ],

                    // Section 2: Instant local SQLite search
                    if (widget.searchLocalFoods != null) ...[
                      Text(
                        'Buscar na base local',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        key: const Key('swap_local_search_field'),
                        controller: _searchCtrl,
                        onChanged: _onQueryChanged,
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search_rounded, size: 19),
                          hintText: 'Buscar na TACO, Meus ou Receitas...',
                          suffixIcon: _query.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 18),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    _onQueryChanged('');
                                  },
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (_searching)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      else if (_searchResults.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Center(
                            child: Text(
                              'Nenhum alimento encontrado na base local.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      else
                        ..._searchResults.map((food) {
                          final alt = NutritionAlternative.fromFoodItem(food);
                          final isSelected =
                              current?.foodId != null && current!.foodId == food.id;
                          final portionMeta = (food.isRecipe &&
                                  food.recipeYieldG != null)
                              ? '${food.recipeYieldG!.round()}g (porção ${food.defaultServingG.round()}g)'
                              : (food.defaultServingLabel != null &&
                                      food.defaultServingLabel!.trim().isNotEmpty
                                  ? food.defaultServingLabel!.trim()
                                  : '${food.defaultServingG.round()}g');
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _SwapOptionTile(
                              key: Key('swap_local_${food.id}'),
                              name: food.displayName,
                              source: alt.source,
                              isRecipe: food.isRecipe,
                              portionMeta: portionMeta,
                              kcalPer100g: food.kcalPer100g,
                              proteinPer100g: food.proteinPer100g,
                              carbsPer100g: food.carbsPer100g,
                              fatPer100g: food.fatPer100g,
                              isCurrent: isSelected,
                              onTap: () => Navigator.of(context).pop(alt),
                            ),
                          );
                        }),
                    ],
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

class _SwapOptionTile extends StatelessWidget {
  final String name;
  final NutritionDataSource source;
  final bool isRecipe;
  final String portionMeta;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final bool isCurrent;
  final VoidCallback onTap;

  const _SwapOptionTile({
    super.key,
    required this.name,
    required this.source,
    this.isRecipe = false,
    this.portionMeta = '100g',
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    required this.isCurrent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: isCurrent
          ? AppTheme.emerald.withValues(alpha: 0.12)
          : scheme.surfaceContainerHigh.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isCurrent
                  ? AppTheme.emerald.withValues(alpha: 0.5)
                  : scheme.outline,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Line 1: Full title without competing badges
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // Line 2: Fixed source badge + portion/yield
                    Row(
                      children: [
                        FoodSourceBadge.fromNutritionSource(
                          source,
                          isRecipe: isRecipe,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '• $portionMeta',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.tabular(
                              TextStyle(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    // Line 3: Compact per-100g macros
                    Text(
                      'Por 100g: ${proteinPer100g.toStringAsFixed(1)}g P • ${carbsPer100g.toStringAsFixed(1)}g C • ${fatPer100g.toStringAsFixed(1)}g G',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.tabular(
                        TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.15,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${kcalPer100g.round()}',
                    style: AppTheme.tabular(
                      TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: isCurrent ? AppTheme.emerald : scheme.onSurface,
                        height: 1.1,
                      ),
                    ),
                  ),
                  Text(
                    'kcal/100g',
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact sub-sheet for editing name and per-100g macros of external items
/// (`OPEN_FOOD_FACTS`, `WEB_SEARCH`, `AI_ESTIMATE`) before confirming or opting
/// in to "Salvar nos Meus Alimentos".
class _EditDraftMacrosSheet extends StatefulWidget {
  final DraftMealItem item;

  const _EditDraftMacrosSheet({required this.item});

  @override
  State<_EditDraftMacrosSheet> createState() => _EditDraftMacrosSheetState();
}

class _EditDraftMacrosSheetState extends State<_EditDraftMacrosSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _kcalCtrl;
  late final TextEditingController _protCtrl;
  late final TextEditingController _carbsCtrl;
  late final TextEditingController _fatCtrl;
  late final TextEditingController _fiberCtrl;

  @override
  void initState() {
    super.initState();
    final i = widget.item;
    _nameCtrl = TextEditingController(text: i.name);
    _kcalCtrl = TextEditingController(text: i.kcalPer100g.toStringAsFixed(1));
    _protCtrl = TextEditingController(text: i.proteinPer100g.toStringAsFixed(1));
    _carbsCtrl = TextEditingController(text: i.carbsPer100g.toStringAsFixed(1));
    _fatCtrl = TextEditingController(text: i.fatPer100g.toStringAsFixed(1));
    _fiberCtrl = TextEditingController(text: i.fiberPer100g.toStringAsFixed(1));
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _kcalCtrl.dispose();
    _protCtrl.dispose();
    _carbsCtrl.dispose();
    _fatCtrl.dispose();
    _fiberCtrl.dispose();
    super.dispose();
  }

  double _parseNum(TextEditingController c, double fallback) {
    final parsed = double.tryParse(c.text.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed < 0) return fallback;
    return parsed;
  }

  void _apply() {
    if (!_formKey.currentState!.validate()) return;
    final i = widget.item;
    final nextName = _nameCtrl.text.trim();
    final nextKcal = _parseNum(_kcalCtrl, i.kcalPer100g);
    final nextProt = _parseNum(_protCtrl, i.proteinPer100g);
    final nextCarbs = _parseNum(_carbsCtrl, i.carbsPer100g);
    final nextFat = _parseNum(_fatCtrl, i.fatPer100g);
    final nextFiber = _parseNum(_fiberCtrl, i.fiberPer100g);

    final didModify = nextName != i.name ||
        (nextKcal - i.kcalPer100g).abs() >= 0.05 ||
        (nextProt - i.proteinPer100g).abs() >= 0.05 ||
        (nextCarbs - i.carbsPer100g).abs() >= 0.05 ||
        (nextFat - i.fatPer100g).abs() >= 0.05 ||
        (nextFiber - i.fiberPer100g).abs() >= 0.05;

    Navigator.of(context).pop(
      i.copyWith(
        clearFoodId: didModify && i.nutritionSource == NutritionDataSource.taco,
        name: nextName,
        kcalPer100g: nextKcal,
        proteinPer100g: nextProt,
        carbsPer100g: nextCarbs,
        fatPer100g: nextFat,
        fiberPer100g: nextFiber,
        editedInReview: i.editedInReview || didModify,
        canSaveAsCustomFood: i.canSaveAsCustomFood || didModify,
        saveAsCustomFood: didModify ? true : i.saveAsCustomFood,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          14,
          18,
          MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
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
                const SizedBox(height: 12),
                Text(
                  'Editar Alimento (por 100g)',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('edit_draft_name_field'),
                  controller: _nameCtrl,
                  decoration: const InputDecoration(labelText: 'Nome *'),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Obrigatório' : null,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _DraftNumField(
                        fieldKey: const Key('edit_draft_kcal_field'),
                        controller: _kcalCtrl,
                        label: 'kcal / 100g',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DraftNumField(
                        fieldKey: const Key('edit_draft_prot_field'),
                        controller: _protCtrl,
                        label: 'Prot (g)',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _DraftNumField(
                        fieldKey: const Key('edit_draft_carbs_field'),
                        controller: _carbsCtrl,
                        label: 'Carb (g)',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DraftNumField(
                        fieldKey: const Key('edit_draft_fat_field'),
                        controller: _fatCtrl,
                        label: 'Gord (g)',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _DraftNumField(
                  fieldKey: const Key('edit_draft_fiber_field'),
                  controller: _fiberCtrl,
                  label: 'Fibras (g)',
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('edit_draft_apply_button'),
                    onPressed: _apply,
                    icon: const Icon(Icons.check_rounded),
                    label: const Text('Aplicar Alterações'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DraftNumField extends StatelessWidget {
  final Key? fieldKey;
  final TextEditingController controller;
  final String label;

  const _DraftNumField({
    this.fieldKey,
    required this.controller,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: fieldKey,
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      style: AppTheme.tabular(const TextStyle(fontWeight: FontWeight.w600)),
      decoration: InputDecoration(labelText: label, isDense: true),
      validator: (v) {
        final txt = (v ?? '').trim().replaceAll(',', '.');
        if (txt.isEmpty) return 'Obrigatório';
        final parsed = double.tryParse(txt);
        if (parsed == null || !parsed.isFinite || parsed < 0) {
          return 'Inválido';
        }
        return null;
      },
    );
  }
}

class _QuickAdjustButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  const _QuickAdjustButton({
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: highlighted
                ? AppTheme.emerald.withValues(alpha: 0.14)
                : scheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: highlighted
                  ? AppTheme.emerald.withValues(alpha: 0.45)
                  : scheme.outline,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: AppTheme.tabular(
                TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: highlighted ? AppTheme.emerald : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniTotalPill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final bool bold;

  const _MiniTotalPill({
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
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: AppTheme.tabular(
              TextStyle(
                fontSize: bold ? 14.5 : 13,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _NutritionSourceBadge extends StatelessWidget {
  final NutritionDataSource source;
  final bool includeKey;

  const _NutritionSourceBadge({
    required this.source,
    this.includeKey = true,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    late final Color accent;
    late final IconData icon;

    switch (source) {
      case NutritionDataSource.custom:
        accent = isDark ? FoodBadgeStyle.customColor : const Color(0xFF0284C7);
        icon = Icons.person_outline_rounded;
      case NutritionDataSource.taco:
        accent = isDark ? FoodBadgeStyle.tacoColor : AppTheme.emeraldDark;
        icon = Icons.verified_rounded;
      case NutritionDataSource.openFoodFacts:
        accent = isDark ? FoodBadgeStyle.externalCyan : const Color(0xFF0891B2);
        icon = Icons.qr_code_2_rounded;
      case NutritionDataSource.webSearch:
        accent = isDark ? FoodBadgeStyle.externalCyan : const Color(0xFF0891B2);
        icon = Icons.public_rounded;
      case NutritionDataSource.aiEstimate:
        accent = isDark ? FoodBadgeStyle.aiAmber : const Color(0xFFD97706);
        icon = Icons.auto_awesome_outlined;
    }

    return Container(
      key: includeKey ? Key('source_badge_${source.apiValue}') : null,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: accent),
          const SizedBox(width: 3),
          Text(
            source.displayLabel,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: accent,
              letterSpacing: -0.1,
            ),
          ),
        ],
      ),
    );
  }
}
