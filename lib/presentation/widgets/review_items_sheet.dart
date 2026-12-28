import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

class ReviewConfirmResult {
  final List<DraftMealItem> items;
  final MealType mealType;
  final bool saveCustomFoods;

  const ReviewConfirmResult({
    required this.items,
    required this.mealType,
    required this.saveCustomFoods,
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

  const ReviewItemsSheet({
    super.key,
    required this.initialItems,
    required this.initialMealType,
    this.headerBadgeText,
    this.transcriptOrSummary,
    this.confidenceNote,
    this.confirmLabel = 'Confirmar e Registrar',
  });

  static Future<ReviewConfirmResult?> show(
    BuildContext context, {
    required List<DraftMealItem> items,
    required MealType mealType,
    String? headerBadgeText,
    String? transcriptOrSummary,
    String? confidenceNote,
    String confirmLabel = 'Confirmar e Registrar',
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
      ),
    );
  }

  @override
  State<ReviewItemsSheet> createState() => _ReviewItemsSheetState();
}

class _ReviewItemsSheetState extends State<ReviewItemsSheet> {
  late List<DraftMealItem> _items;
  late MealType _selectedMealType;
  bool _saveCustomFoods = false;

  @override
  void initState() {
    super.initState();
    _items = List<DraftMealItem>.from(widget.initialItems);
    _selectedMealType = widget.initialMealType;
    _saveCustomFoods = _items.any(
      (i) => i.source == 'barcode' && i.canSaveAsCustomFood,
    );
  }

  double get _totalKcal => _items.fold(0, (s, i) => s + i.kcal);
  double get _totalProtein => _items.fold(0, (s, i) => s + i.protein);
  double get _totalCarbs => _items.fold(0, (s, i) => s + i.carbs);
  double get _totalFat => _items.fold(0, (s, i) => s + i.fat);

  void _adjustGrams(int index, double delta) {
    AppHaptics.selection();
    setState(() {
      final item = _items[index];
      final next = (item.grams + delta).clamp(1.0, 5000.0);
      _items[index] = item.copyWith(grams: next);
    });
  }

  void _setGramsDirect(int index, double grams) {
    setState(() {
      _items[index] = _items[index].copyWith(grams: grams.clamp(1.0, 5000.0));
    });
  }

  void _removeItem(int index) {
    AppHaptics.light();
    setState(() {
      _items.removeAt(index);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasSaveableItems = _items.any((i) => i.canSaveAsCustomFood && i.foodId == null);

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
                          Row(
                            children: [
                              Text(
                                'Revisar e Confirmar',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (widget.headerBadgeText != null) ...[
                                const SizedBox(width: 8),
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
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Ajuste as gramaturas antes de salvar no seu diário.',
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
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: MealType.values.map((type) {
                          final selected = type == _selectedMealType;
                          return Padding(
                            padding: const EdgeInsets.only(right: 8),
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
                            canRemove: _items.length > 1,
                            onDelta: (delta) => _adjustGrams(idx, delta),
                            onDirectGrams: (g) => _setGramsDirect(idx, g),
                            onRemove: () => _removeItem(idx),
                          ),
                        );
                      }),

                    if (hasSaveableItems) ...[
                      const SizedBox(height: 4),
                      SwitchListTile.adaptive(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        value: _saveCustomFoods,
                        onChanged: (v) => setState(() => _saveCustomFoods = v),
                        title: const Text(
                          'Salvar novos itens na base local',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Disponível offline na busca e sincronizado no GitHub',
                          style: TextStyle(fontSize: 11.5),
                        ),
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
                        onPressed: _items.isEmpty
                            ? null
                            : () async {
                                await AppHaptics.confirm();
                                if (context.mounted) {
                                  Navigator.of(context).pop(
                                    ReviewConfirmResult(
                                      items: _items,
                                      mealType: _selectedMealType,
                                      saveCustomFoods: _saveCustomFoods,
                                    ),
                                  );
                                }
                              },
                        icon: const Icon(Icons.check_rounded),
                        label: Text(widget.confirmLabel),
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

class _EditableDraftItemCard extends StatefulWidget {
  final DraftMealItem item;
  final bool canRemove;
  final ValueChanged<double> onDelta;
  final ValueChanged<double> onDirectGrams;
  final VoidCallback onRemove;

  const _EditableDraftItemCard({
    super.key,
    required this.item,
    required this.canRemove,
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

  @override
  void initState() {
    super.initState();
    _gramsCtrl = TextEditingController(text: widget.item.grams.round().toString());
  }

  @override
  void didUpdateWidget(covariant _EditableDraftItemCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus &&
        oldWidget.item.grams.round() != widget.item.grams.round()) {
      _gramsCtrl.text = widget.item.grams.round().toString();
    }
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

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(16),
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
                    Text(
                      item.name,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (item.householdMeasureNote != null &&
                        item.householdMeasureNote!.isNotEmpty) ...[
                      const SizedBox(height: 2),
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
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Remover item',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 19,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: widget.onRemove,
                ),
            ],
          ),
          const SizedBox(height: 8),

          // Live recalculated macro line
          Text(
            '${item.kcal.round()} kcal  |  ${item.protein.toStringAsFixed(1)}g Prot  •  ${item.carbs.toStringAsFixed(1)}g Carb  •  ${item.fat.toStringAsFixed(1)}g Gord',
            style: AppTheme.tabular(
              const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppTheme.emerald,
              ),
            ),
          ),
          const SizedBox(height: 11),

          // Quick +/- adjusters & direct grams field
          Row(
            children: [
              _QuickAdjustButton(
                label: '-10g',
                onTap: () => widget.onDelta(-10),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 82,
                child: TextField(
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
                    final parsed = double.tryParse(raw.replaceAll(',', '.'));
                    if (parsed != null && parsed > 0) {
                      widget.onDirectGrams(parsed);
                    }
                  },
                ),
              ),
              const SizedBox(width: 6),
              _QuickAdjustButton(
                label: '+10g',
                onTap: () => widget.onDelta(10),
              ),
              const SizedBox(width: 6),
              _QuickAdjustButton(
                label: '+50g',
                onTap: () => widget.onDelta(50),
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
