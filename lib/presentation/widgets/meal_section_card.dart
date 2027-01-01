import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';

/// Expandable meal period card showing kcal & protein subtotals, individual
/// food entries with fast portion editing, deletion, bidirectional meal copy,
/// and "Salvar como receita".
class MealSectionCard extends StatefulWidget {
  final MealType mealType;
  final List<MealLogEntry> entries;
  final Map<String, FoodItem> customFoodsById;
  final VoidCallback onAddToMeal;
  final ValueChanged<MealLogEntry> onEditEntry;
  final ValueChanged<MealLogEntry> onDeleteEntry;
  final ValueChanged<MealLogEntry>? onLongPressEntry;
  final VoidCallback onCopyMealTo;
  final VoidCallback onSaveAsRecipe;
  final VoidCallback? onCopyFromYesterday;
  final VoidCallback onCopyFromOtherDay;

  const MealSectionCard({
    super.key,
    required this.mealType,
    required this.entries,
    this.customFoodsById = const {},
    required this.onAddToMeal,
    required this.onEditEntry,
    required this.onDeleteEntry,
    this.onLongPressEntry,
    required this.onCopyMealTo,
    required this.onSaveAsRecipe,
    this.onCopyFromYesterday,
    required this.onCopyFromOtherDay,
  });

  @override
  State<MealSectionCard> createState() => _MealSectionCardState();
}

class _MealSectionCardState extends State<MealSectionCard> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.entries.isNotEmpty;
  }

  @override
  void didUpdateWidget(covariant MealSectionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries.isEmpty && widget.entries.isNotEmpty) {
      _expanded = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final totals = MacroTotals.fromEntries(widget.entries);
    final hasItems = widget.entries.isNotEmpty;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: hasItems
                ? () => setState(() => _expanded = !_expanded)
                : widget.onAddToMeal,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: hasItems
                          ? AppTheme.emerald.withValues(alpha: 0.14)
                          : scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      widget.mealType.icon,
                      size: 19,
                      color: hasItems
                          ? AppTheme.emerald
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.mealType.label,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (hasItems)
                          Text(
                            '${totals.kcal.round()} kcal • ${totals.protein.toStringAsFixed(1)}g prot • ${totals.carbs.round()}g carb • ${totals.fat.round()}g gord',
                            style: AppTheme.tabular(
                              TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        else
                          Text(
                            'Nenhum registro ainda',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.75,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (hasItems) ...[
                    PopupMenuButton<String>(
                      key: Key('meal_section_menu_${widget.mealType.key}'),
                      tooltip: 'Opções da refeição',
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      onSelected: (val) {
                        if (val == 'copy_to') {
                          widget.onCopyMealTo();
                        } else if (val == 'save_recipe') {
                          widget.onSaveAsRecipe();
                        } else if (val == 'add') {
                          widget.onAddToMeal();
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'copy_to',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.copy_all_rounded, size: 20),
                            title: Text('Copiar refeição...'),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'save_recipe',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.soup_kitchen_outlined,
                              size: 20,
                              color: AppTheme.violetFiber,
                            ),
                            title: Text('Salvar como receita'),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'add',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.add_rounded, size: 20),
                            title: Text('Adicionar alimento'),
                          ),
                        ),
                      ],
                    ),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: scheme.onSurfaceVariant,
                    ),
                  ] else ...[
                    if (widget.onCopyFromYesterday != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: TextButton.icon(
                          key: Key(
                            'meal_quick_copy_yesterday_${widget.mealType.key}',
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: AppTheme.emerald,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: widget.onCopyFromYesterday,
                          icon: const Icon(Icons.history_rounded, size: 15),
                          label: const Text(
                            'Ontem',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    PopupMenuButton<String>(
                      key: Key('meal_section_menu_${widget.mealType.key}'),
                      tooltip: 'Opções da refeição',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      onSelected: (val) {
                        if (val == 'copy_yesterday') {
                          widget.onCopyFromYesterday?.call();
                        } else if (val == 'copy_from') {
                          widget.onCopyFromOtherDay();
                        } else if (val == 'add') {
                          widget.onAddToMeal();
                        }
                      },
                      itemBuilder: (_) => [
                        if (widget.onCopyFromYesterday != null)
                          const PopupMenuItem(
                            value: 'copy_yesterday',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                Icons.history_rounded,
                                size: 20,
                                color: AppTheme.emerald,
                              ),
                              title: Text('Copiar de ontem'),
                            ),
                          ),
                        const PopupMenuItem(
                          value: 'copy_from',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.calendar_month_outlined,
                              size: 20,
                            ),
                            title: Text('Copiar de outro dia...'),
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'add',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.add_rounded, size: 20),
                            title: Text('Adicionar alimento'),
                          ),
                        ),
                      ],
                    ),
                    IconButton(
                      tooltip: 'Adicionar alimento em ${widget.mealType.label}',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.add_circle_outline_rounded,
                        color: scheme.primary,
                      ),
                      onPressed: widget.onAddToMeal,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (hasItems && _expanded) ...[
            const Divider(),
            ...widget.entries.map((entry) {
              final linkedFood = entry.foodId != null
                  ? widget.customFoodsById[entry.foodId!]
                  : null;
              return _MealEntryRow(
                entry: entry,
                linkedFood: linkedFood,
                onTap: () => widget.onEditEntry(entry),
                onLongPress: widget.onLongPressEntry != null
                    ? () => widget.onLongPressEntry!(entry)
                    : null,
                onDelete: () => widget.onDeleteEntry(entry),
              );
            }),
            InkWell(
              onTap: widget.onAddToMeal,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.add_rounded, size: 16, color: scheme.primary),
                    const SizedBox(width: 4),
                    Text(
                      'Adicionar item',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MealEntryRow extends StatelessWidget {
  final MealLogEntry entry;
  final FoodItem? linkedFood;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onDelete;

  const _MealEntryRow({
    required this.entry,
    this.linkedFood,
    required this.onTap,
    this.onLongPress,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final nutritionSource = resolveNutritionSourceForLog(
      entry,
      linkedFood: linkedFood,
    );
    // O(1) recipe resolution via linkedFood; if foodId is null or hard-deleted,
    // falls back safely to Personalizado (blue) with isRecipe = false.
    final isRecipe = linkedFood?.isRecipe == true;

    return Dismissible(
      key: ValueKey(entry.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        color: AppTheme.coral.withValues(alpha: 0.16),
        child: const Icon(Icons.delete_outline_rounded, color: AppTheme.coral),
      ),
      onDismissed: (_) {
        AppHaptics.medium();
        onDelete();
      },
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            entry.foodName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        NutritionSourceHomeIcon(
                          key: Key('home_entry_source_icon_${entry.id}'),
                          source: nutritionSource,
                          isRecipe: isRecipe,
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${entry.grams.round()}g • P ${entry.protein.toStringAsFixed(1)}g  C ${entry.carbs.toStringAsFixed(1)}g  G ${entry.fat.toStringAsFixed(1)}g',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.tabular(
                        TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${entry.kcal.round()}',
                    style: AppTheme.tabular(
                      TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  Text(
                    'kcal',
                    style: TextStyle(
                      fontSize: 10.5,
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
