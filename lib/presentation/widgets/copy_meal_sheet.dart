import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

typedef LoadMealLogsForDateFn = Future<List<MealLogEntry>> Function(
  String isoDate,
);

/// Result returned when the user confirms a meal copy operation.
class CopyMealResult {
  final List<MealLogEntry> entries;
  final DateTime targetDate;
  final MealType targetMealType;

  const CopyMealResult({
    required this.entries,
    required this.targetDate,
    required this.targetMealType,
  });
}

enum _CopyMealDirection { copyTo, copyFrom }

/// Compact bidirectional bottom sheet for copying meals between dates and meal
/// periods:
/// - **Copy To** (`showCopyTo`): copies current meal items to a target date
///   (smart default: `Hoje` when viewing a past day, `Amanhã` when viewing `Hoje`)
///   and target [MealType].
/// - **Copy From** (`showCopyFrom`): loads a chosen source date + [MealType],
///   previews items/kcal (or disables confirmation if empty), and copies them
///   into the active date + meal.
class CopyMealSheet extends StatefulWidget {
  final _CopyMealDirection _direction;
  final List<MealLogEntry> sourceEntries;
  final DateTime referenceDate;
  final MealType initialMealType;
  final LoadMealLogsForDateFn? loadLogsForDate;
  final DateTime Function()? clock;

  const CopyMealSheet._(
    this._direction, {
    required this.sourceEntries,
    required this.referenceDate,
    required this.initialMealType,
    this.loadLogsForDate,
    this.clock,
  });

  /// Computes smart default destination date for `Copiar refeição...`:
  /// - Past day -> `Hoje`
  /// - Today (or future) -> `Amanhã`
  static DateTime defaultTargetDateFor({
    required DateTime sourceDate,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final src = DateTime(sourceDate.year, sourceDate.month, sourceDate.day);
    if (src.isBefore(today)) {
      return today;
    }
    return DateTime(today.year, today.month, today.day + 1);
  }

  static Future<CopyMealResult?> showCopyTo(
    BuildContext context, {
    required List<MealLogEntry> sourceEntries,
    required DateTime sourceDate,
    required MealType sourceMealType,
    DateTime Function()? clock,
  }) {
    return showModalBottomSheet<CopyMealResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => CopyMealSheet._(
        _CopyMealDirection.copyTo,
        sourceEntries: sourceEntries,
        referenceDate: sourceDate,
        initialMealType: sourceMealType,
        clock: clock,
      ),
    );
  }

  static Future<CopyMealResult?> showCopyFrom(
    BuildContext context, {
    required DateTime targetDate,
    required MealType targetMealType,
    required LoadMealLogsForDateFn loadLogsForDate,
    DateTime Function()? clock,
  }) {
    return showModalBottomSheet<CopyMealResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => CopyMealSheet._(
        _CopyMealDirection.copyFrom,
        sourceEntries: const [],
        referenceDate: targetDate,
        initialMealType: targetMealType,
        loadLogsForDate: loadLogsForDate,
        clock: clock,
      ),
    );
  }

  @override
  State<CopyMealSheet> createState() => _CopyMealSheetState();
}

class _CopyMealSheetState extends State<CopyMealSheet> {
  late DateTime _selectedDate;
  late MealType _selectedMealType;
  List<MealLogEntry> _loadedDayLogs = const [];
  bool _loadingSource = false;

  DateTime get _today {
    final now = (widget.clock ?? DateTime.now)();
    return DateTime(now.year, now.month, now.day);
  }

  bool get _isCopyTo => widget._direction == _CopyMealDirection.copyTo;

  @override
  void initState() {
    super.initState();
    _selectedMealType = widget.initialMealType;
    if (_isCopyTo) {
      _selectedDate = CopyMealSheet.defaultTargetDateFor(
        sourceDate: widget.referenceDate,
        now: _today,
      );
    } else {
      final ref = widget.referenceDate;
      _selectedDate = DateTime(ref.year, ref.month, ref.day - 1);
      _loadSourceDate(_selectedDate);
    }
  }

  Future<void> _loadSourceDate(DateTime date) async {
    final loader = widget.loadLogsForDate;
    if (loader == null) return;
    if (mounted) setState(() => _loadingSource = true);
    try {
      final logs = await loader(AppDateUtils.toIsoDate(date));
      if (!mounted) return;
      setState(() {
        _loadedDayLogs = logs.where((e) => !e.isDeleted).toList();
        _loadingSource = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadedDayLogs = const [];
        _loadingSource = false;
      });
    }
  }

  List<MealLogEntry> get _effectiveEntries {
    if (_isCopyTo) {
      return widget.sourceEntries.where((e) => !e.isDeleted).toList();
    }
    return _loadedDayLogs
        .where((e) => e.mealType == _selectedMealType && !e.isDeleted)
        .toList();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: _today.add(const Duration(days: 365)),
      locale: const Locale('pt', 'BR'),
    );
    if (picked == null || !mounted) return;
    await AppHaptics.selection();
    if (!mounted) return;
    setState(() => _selectedDate = picked);
    if (!_isCopyTo) {
      await _loadSourceDate(picked);
    }
  }

  void _selectQuickDate(DateTime date) {
    AppHaptics.selection();
    setState(() => _selectedDate = date);
    if (!_isCopyTo) {
      _loadSourceDate(date);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entries = _effectiveEntries;
    final totals = MacroTotals.fromEntries(entries);
    final canConfirm = !_loadingSource && entries.isNotEmpty;

    final yesterday = DateTime(_today.year, _today.month, _today.day - 1);
    final dayBefore = DateTime(_today.year, _today.month, _today.day - 2);
    final tomorrow = DateTime(_today.year, _today.month, _today.day + 1);

    final quickDates = _isCopyTo
        ? [
            (label: 'Hoje', date: _today),
            (label: 'Amanhã', date: tomorrow),
          ]
        : [
            (label: 'Ontem', date: yesterday),
            (label: 'Anteontem', date: dayBefore),
            if (!AppDateUtils.isSameDay(widget.referenceDate, _today))
              (label: 'Hoje', date: _today),
          ];

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          12,
          18,
          18 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
            Row(
              children: [
                Icon(
                  Icons.copy_all_rounded,
                  color: AppTheme.emerald,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _isCopyTo
                        ? 'Copiar refeição'
                        : 'Copiar para ${widget.initialMealType.label}',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(null),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Date selector
            Text(
              _isCopyTo ? 'Data de destino' : 'Data de origem',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final q in quickDates)
                  ChoiceChip(
                    key: Key('copy_meal_quick_${q.label.toLowerCase()}'),
                    label: Text(q.label),
                    visualDensity: VisualDensity.compact,
                    selected: AppDateUtils.isSameDay(_selectedDate, q.date),
                    onSelected: (_) => _selectQuickDate(q.date),
                  ),
                ActionChip(
                  key: const Key('copy_meal_pick_date_button'),
                  avatar: const Icon(Icons.calendar_today_rounded, size: 15),
                  label: Text(
                    '${AppDateUtils.friendlyDateLabel(_selectedDate)} (${AppDateUtils.toIsoDate(_selectedDate).substring(5)})',
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: _pickDate,
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Meal type selector
            Text(
              _isCopyTo ? 'Refeição de destino' : 'Refeição de origem',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: MealType.values.map((type) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: Key('copy_meal_type_${type.key}'),
                      label: Text(
                        type.label,
                        style: const TextStyle(fontSize: 12),
                      ),
                      visualDensity: VisualDensity.compact,
                      selected: _selectedMealType == type,
                      onSelected: (_) {
                        AppHaptics.selection();
                        setState(() => _selectedMealType = type);
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 12),

            // Preview card
            Container(
              key: const Key('copy_meal_preview_box'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: scheme.outline),
              ),
              child: _loadingSource
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : entries.isEmpty
                      ? Row(
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Nenhum item registrado nessa refeição',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  entries.length == 1
                                      ? '1 item selecionado'
                                      : '${entries.length} itens selecionados',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  '${totals.kcal.round()} kcal • ${totals.protein.toStringAsFixed(1)}g P',
                                  style: AppTheme.tabular(
                                    const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.emerald,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              entries
                                  .map(
                                    (e) =>
                                        '${e.foodName} (${e.grams.round()}g)',
                                  )
                                  .join(' • '),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
            ),
            const SizedBox(height: 14),

            FilledButton.icon(
              key: const Key('copy_meal_confirm_button'),
              onPressed: canConfirm
                  ? () {
                      AppHaptics.confirm();
                      Navigator.of(context).pop(
                        CopyMealResult(
                          entries: entries,
                          targetDate: _isCopyTo
                              ? _selectedDate
                              : widget.referenceDate,
                          targetMealType: _isCopyTo
                              ? _selectedMealType
                              : widget.initialMealType,
                        ),
                      );
                    }
                  : null,
              icon: const Icon(Icons.copy_all_rounded, size: 18),
              label: Text(
                entries.length == 1
                    ? 'Copiar 1 item'
                    : 'Copiar ${entries.length} itens',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
