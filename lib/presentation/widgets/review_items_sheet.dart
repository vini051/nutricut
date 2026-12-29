import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

class ReviewConfirmResult {
  final List<DraftMealItem> items;
  final MealType mealType;
  final bool saveCustomFoods;
  final bool deleteRequested;

  const ReviewConfirmResult({
    required this.items,
    required this.mealType,
    required this.saveCustomFoods,
    this.deleteRequested = false,
  });
}

/// Golden Rule Human-in-the-Loop Confirmation Bottom Sheet.
/// Every AI (audio/vision/text), barcode, or manual portion passes through here
/// so the user can adjust grams (-10g / +10g / +50g or direct typing), inspect
/// real-time recalculated macros, choose the meal period, and confirm explicitly.
class ReviewItemsSheet extends StatefulWidget {
  final List<DraftMealItem> initialItems;
  final MealType initialMealType;
  final String? headerBadgeText;
  final String? transcriptOrSummary;
  final String? confidenceNote;
  final String confirmLabel;
  final bool isEditingExisting;

  const ReviewItemsSheet({
    super.key,
    required this.initialItems,
    required this.initialMealType,
    this.headerBadgeText,
    this.transcriptOrSummary,
    this.confidenceNote,
    this.confirmLabel = 'Confirmar e Registrar',
    this.isEditingExisting = false,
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
      ),
    );
  }

  @override
  State<ReviewItemsSheet> createState() => _ReviewItemsSheetState();
}

class _ReviewItemsSheetState extends State<ReviewItemsSheet> {
  late List<DraftMealItem> _items;
  late MealType _selectedMealType;
  late final Map<MealType, GlobalKey> _mealChipKeys;
  bool _saveCustomFoods = false;

  @override
  void initState() {
    super.initState();
    _items = List<DraftMealItem>.from(widget.initialItems);
    _selectedMealType = widget.initialMealType;
    _mealChipKeys = {for (final type in MealType.values) type: GlobalKey()};
    _saveCustomFoods = _items.any(
      (i) => i.source == 'barcode' && i.canSaveAsCustomFood,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToSelectedMeal();
    });
  }

  void _scrollToSelectedMeal() {
    if (!mounted) return;
    final keyContext = _mealChipKeys[_selectedMealType]?.currentContext;
    if (keyContext == null) return;
    Scrollable.ensureVisible(
      keyContext,
      alignment: 0.5,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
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
    setState(() {
      final clamped = grams.clamp(_minAllowedGrams, 5000.0);
      _items[index] = _items[index].copyWith(grams: clamped);
    });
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
    setState(() {
      _items.removeAt(index);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final hasSaveableItems =
        !widget.isEditingExisting &&
        _items.any((i) => i.canSaveAsCustomFood && i.foodId == null);
    final activeItems = _items.where((i) => i.grams > 0).toList();
    final canConfirm = widget.isEditingExisting
        ? _items.isNotEmpty
        : activeItems.isNotEmpty;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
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
                                ? 'Ajuste a gramatura, zere para remover ou toque na lixeira.'
                                : 'Ajuste as gramaturas antes de salvar no seu diário.',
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
                    SingleChildScrollView(
                      key: const Key('review_meal_chips_scroll'),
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
                    const SizedBox(height: 16),

                    // Editable items list
                    if (_items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text(
                            'Todos os itens foram removidos.',
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      )
                    else
                      ...List.generate(_items.length, (idx) {
                        final item = _items[idx];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _EditableDraftItemCard(
                            key: ValueKey(item.tempId),
                            item: item,
                            canRemove:
                                widget.isEditingExisting || _items.length > 1,
                            allowZero:
                                widget.isEditingExisting || _items.length > 1,
                            highlightDeleteIcon: widget.isEditingExisting,
                            onDelta: (delta) => _adjustGrams(idx, delta),
                            onDirectGrams: (g) => _setGramsDirect(idx, g),
                            onRemove: () => _removeItem(idx),
                          ),
                        );
                      }),

                    if (hasSaveableItems) ...[
                      const SizedBox(height: 6),
                      _HighContrastSaveSwitch(
                        value: _saveCustomFoods,
                        isDark: isDark,
                        onChanged: (v) {
                          AppHaptics.selection();
                          setState(() => _saveCustomFoods = v);
                        },
                      ),
                    ],
                  ],
                ),
              ),

              // Sticky Totals & Confirm CTA Footer
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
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
                        _MiniTotalPill(
                          label: 'Total',
                          value: '${_totalKcal.round()} kcal',
                          color: scheme.onSurface,
                          bold: true,
                        ),
                        _MiniTotalPill(
                          label: 'Prot',
                          value: '${_totalProtein.toStringAsFixed(1)}g',
                          color: AppTheme.emerald,
                          bold: true,
                        ),
                        _MiniTotalPill(
                          label: 'Carb',
                          value: '${_totalCarbs.toStringAsFixed(1)}g',
                          color: AppTheme.skyCarbs,
                        ),
                        _MiniTotalPill(
                          label: 'Gord',
                          value: '${_totalFat.toStringAsFixed(1)}g',
                          color: AppTheme.amber,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: _isZeroDeleteState
                            ? FilledButton.styleFrom(
                                backgroundColor: AppTheme.coral,
                                foregroundColor: Colors.white,
                              )
                            : null,
                        onPressed: !canConfirm
                            ? null
                            : () async {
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
                                Navigator.of(context).pop(
                                  ReviewConfirmResult(
                                    items: activeItems,
                                    mealType: _selectedMealType,
                                    saveCustomFoods: _saveCustomFoods,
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

/// High-contrast styled switch ensuring crisp visibility in Dark Mode when off
/// (`#9CA3AF` thumb on `#2A2F3A` track with `#4B5563` outline) while keeping
/// the emerald accent when enabled.
class _HighContrastSaveSwitch extends StatelessWidget {
  final bool value;
  final bool isDark;
  final ValueChanged<bool> onChanged;

  const _HighContrastSaveSwitch({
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
      borderRadius: BorderRadius.circular(14),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Salvar novos itens na base local',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Disponível offline na busca e sincronizado no GitHub',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Switch(
              key: const Key('review_save_custom_foods_switch'),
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
          ],
        ),
      ),
    );
  }
}

class _EditableDraftItemCard extends StatefulWidget {
  final DraftMealItem item;
  final bool canRemove;
  final bool allowZero;
  final bool highlightDeleteIcon;
  final ValueChanged<double> onDelta;
  final ValueChanged<double> onDirectGrams;
  final VoidCallback onRemove;

  const _EditableDraftItemCard({
    super.key,
    required this.item,
    required this.canRemove,
    required this.allowZero,
    required this.highlightDeleteIcon,
    required this.onDelta,
    required this.onDirectGrams,
    required this.onRemove,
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
      padding: const EdgeInsets.all(13),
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
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        if (!widget.highlightDeleteIcon)
                          _NutritionSourceBadge(source: item.nutritionSource),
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
                  ],
                ),
              ),
              if (widget.canRemove)
                IconButton(
                  key: Key('review_delete_item_${item.tempId}'),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Excluir item',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: widget.highlightDeleteIcon
                        ? AppTheme.coral.withValues(alpha: 0.9)
                        : scheme.onSurfaceVariant,
                  ),
                  onPressed: widget.onRemove,
                ),
            ],
          ),
          const SizedBox(height: 8),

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
          const SizedBox(height: 11),

          // Quick +/- adjusters & direct grams field
          Row(
            children: [
              _QuickAdjustButton(
                label: '-10g',
                onTap: () => _handleQuickDelta(-10),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 82,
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
                      if (parsed != null) {
                        if (parsed > 0 || (widget.allowZero && parsed == 0)) {
                          widget.onDirectGrams(parsed);
                        }
                      }
                    }
                    // Reset typing guard after current frame so subsequent
                    // external updates always resync cleanly.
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
        ],
      ),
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
          padding: const EdgeInsets.symmetric(vertical: 9),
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
          child: Text(
            label,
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
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
        ),
        Text(
          value,
          style: AppTheme.tabular(
            TextStyle(
              fontSize: bold ? 14.5 : 13,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _NutritionSourceBadge extends StatelessWidget {
  final NutritionDataSource source;

  const _NutritionSourceBadge({required this.source});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    late final Color accent;
    late final IconData icon;

    switch (source) {
      case NutritionDataSource.custom:
        accent = isDark ? const Color(0xFF818CF8) : const Color(0xFF4F46E5);
        icon = Icons.person_outline_rounded;
      case NutritionDataSource.taco:
        accent = isDark ? AppTheme.emerald : AppTheme.emeraldDark;
        icon = Icons.verified_outlined;
      case NutritionDataSource.openFoodFacts:
        accent = isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0D9488);
        icon = Icons.qr_code_2_rounded;
      case NutritionDataSource.webSearch:
        accent = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
        icon = Icons.public_rounded;
      case NutritionDataSource.aiEstimate:
        accent = isDark ? AppTheme.amber : const Color(0xFFD97706);
        icon = Icons.auto_awesome_outlined;
    }

    return Container(
      key: Key('source_badge_${source.apiValue}'),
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
