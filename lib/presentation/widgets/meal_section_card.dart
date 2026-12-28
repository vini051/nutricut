import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

/// Expandable meal period card showing kcal & protein subtotals, individual
/// food entries with fast portion editing, deletion, and "Salvar como Prato Favorito".
class MealSectionCard extends StatefulWidget {
  final MealType mealType;
  final List<MealLogEntry> entries;
  final VoidCallback onAddToMeal;
  final ValueChanged<MealLogEntry> onEditEntry;
  final ValueChanged<MealLogEntry> onDeleteEntry;
  final ValueChanged<MealLogEntry>? onLongPressEntry;
  final VoidCallback onSaveAsFavorite;

  const MealSectionCard({
    super.key,
    required this.mealType,
    required this.entries,
    required this.onAddToMeal,
    required this.onEditEntry,
    required this.onDeleteEntry,
    this.onLongPressEntry,
    required this.onSaveAsFavorite,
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
                              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (hasItems) ...[
                    PopupMenuButton<String>(
                      tooltip: 'Opções da refeição',
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      onSelected: (val) {
                        if (val == 'favorite') {
                          widget.onSaveAsFavorite();
                        } else if (val == 'add') {
                          widget.onAddToMeal();
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'favorite',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.bookmark_add_outlined, size: 20),
                            title: Text('Salvar como Prato Favorito'),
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
                  ] else
                    IconButton(
                      tooltip: 'Adicionar alimento em ${widget.mealType.label}',
                      icon: Icon(
                        Icons.add_circle_outline_rounded,
                        color: scheme.primary,
                      ),
                      onPressed: widget.onAddToMeal,
                    ),
                ],
              ),
            ),
          ),
          if (hasItems && _expanded) ...[
            const Divider(),
            ...widget.entries.map(
              (entry) => _MealEntryRow(
                entry: entry,
                onTap: () => widget.onEditEntry(entry),
                onLongPress: widget.onLongPressEntry != null
                    ? () => widget.onLongPressEntry!(entry)
                    : null,
                onDelete: () => widget.onDeleteEntry(entry),
              ),
            ),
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
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onDelete;

  const _MealEntryRow({
    required this.entry,
    required this.onTap,
    this.onLongPress,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
                        if (entry.source.contains('ai')) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 13,
                            color: scheme.primary.withValues(alpha: 0.85),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${entry.grams.round()}g • P ${entry.protein.toStringAsFixed(1)}g  C ${entry.carbs.toStringAsFixed(1)}g  G ${entry.fat.toStringAsFixed(1)}g',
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
