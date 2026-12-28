import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/meal_type.dart';
import 'package:nutricut/domain/entities/saved_meal.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/widgets/ai_processing_overlay.dart';
import 'package:nutricut/presentation/widgets/nutrition_label_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

/// Manual Search & Favorites screen:
/// - Tab 1: Instant debounced accent-insensitive SQLite search (TACO + Custom foods)
///   + Layer 3 Gemini free-text estimation fallback + "+ Novo Alimento"
/// - Tab 2: "Pratos Favoritos" for 1-tap meal logging
class ManualSearchScreen extends ConsumerStatefulWidget {
  final MealType? defaultMealType;
  final int initialTabIndex;

  const ManualSearchScreen({
    super.key,
    this.defaultMealType,
    this.initialTabIndex = 0,
  });

  static Future<void> open(
    BuildContext context, {
    MealType? defaultMealType,
    int initialTabIndex = 0,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ManualSearchScreen(
          defaultMealType: defaultMealType,
          initialTabIndex: initialTabIndex,
        ),
      ),
    );
  }

  @override
  ConsumerState<ManualSearchScreen> createState() => _ManualSearchScreenState();
}

class _ManualSearchScreenState extends ConsumerState<ManualSearchScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<FoodItem> _results = const [];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _runSearch('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _tabController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _query = value;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      _runSearch(value);
    });
  }

  Future<void> _runSearch(String query) async {
    if (mounted) setState(() => _loading = true);
    final items = await ref.read(foodRepositoryProvider).searchFoods(query);
    if (mounted) {
      setState(() {
        _results = items;
        _loading = false;
      });
    }
  }

  MealType get _effectiveMealType =>
      widget.defaultMealType ?? AppDateUtils.suggestMealTypeForTime();

  Future<void> _selectFood(FoodItem food) async {
    await AppHaptics.selection();
    if (!mounted) return;
    final draft = DraftMealItem.fromFoodItem(
      food,
      tempId: const Uuid().v4(),
      source: 'manual',
    );
    final confirmed = await ReviewItemsSheet.show(
      context,
      items: [draft],
      mealType: _effectiveMealType,
      headerBadgeText: food.source.label,
    );
    if (confirmed != null && mounted) {
      await ref.read(dailyLogsProvider.notifier).confirmDraftItems(
            items: confirmed.items,
            mealType: confirmed.mealType,
            saveNewCustomFoods: confirmed.saveCustomFoods,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${food.name} registrado em ${confirmed.mealType.label}!',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _estimateWithGemini(String freeText) async {
    final text = freeText.trim();
    if (text.isEmpty) return;

    final settings = await ref.read(settingsProvider.future);
    if (!mounted) return;

    unawaited(
      AiProcessingDialog.show(
        context,
        title: 'Estimando com Gemini...',
        subtitle: 'Calculando macros de "$text" via TACO/USDA',
      ),
    );

    try {
      final parsed = await ref
          .read(geminiServiceProvider)
          .parseTextMealFallback(
            description: text,
            model: settings.geminiModel,
          );
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).pop();

      final confirmed = await ReviewItemsSheet.show(
        context,
        items: parsed.items,
        mealType: widget.defaultMealType ?? parsed.suggestedMealType,
        headerBadgeText: 'IA Gemini',
        transcriptOrSummary: parsed.transcriptOrSummary,
        confidenceNote: parsed.confidenceNote,
      );

      if (confirmed != null && mounted) {
        await ref.read(dailyLogsProvider.notifier).confirmDraftItems(
              items: confirmed.items,
              mealType: confirmed.mealType,
              saveNewCustomFoods: confirmed.saveCustomFoods,
            );
        if (mounted) Navigator.of(context).pop();
      }
    } on AppException catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e.details != null ? '${e.message} ${e.details}' : e.message,
            ),
            backgroundColor: AppTheme.coral,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro na estimativa IA: $e'),
            backgroundColor: AppTheme.coral,
          ),
        );
      }
    }
  }

  Future<void> _createCustomFood() async {
    final res = await NutritionLabelEditorSheet.show(context);
    if (res == null || !mounted) return;

    await ref.read(foodRepositoryProvider).saveFood(res.food);
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    await _runSearch(_query);

    if (res.logImmediately && mounted) {
      await _selectFood(res.food);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${res.food.name} salvo na base local!')),
      );
    }
  }

  Future<void> _quickLogFavorite(SavedMeal meal) async {
    await AppHaptics.confirm();
    final targetMeal = widget.defaultMealType ?? meal.defaultMealType;
    await ref
        .read(dailyLogsProvider.notifier)
        .logSavedMeal(meal, overrideMealType: targetMeal);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${meal.name}" adicionado em ${targetMeal.label} (${meal.totalKcal.round()} kcal)',
          ),
        ),
      );
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final savedMealsAsync = ref.watch(savedMealsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Adicionar Alimento'),
        actions: [
          TextButton.icon(
            onPressed: _createCustomFood,
            icon: const Icon(Icons.add_rounded, size: 19),
            label: const Text('Novo'),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Base TACO & Meus'),
            Tab(text: 'Pratos Favoritos'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          // TAB 1: Debounced Local Search + Gemini Fallback
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: TextField(
                  controller: _searchCtrl,
                  autofocus: widget.initialTabIndex == 0,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: 'Buscar na Tabela TACO ou descrever para IA...',
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () {
                              _searchCtrl.clear();
                              _onSearchChanged('');
                            },
                          )
                        : null,
                  ),
                ),
              ),
              if (_query.trim().length >= 3)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => _estimateWithGemini(_query),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.emerald.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppTheme.emerald.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.auto_awesome_rounded,
                            size: 18,
                            color: AppTheme.emerald,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Estimar "${_query.trim()}" com IA Gemini',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.emerald,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.arrow_forward_ios_rounded,
                            size: 14,
                            color: AppTheme.emerald,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _results.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 46,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    'Nenhum item encontrado na base local.',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Use a estimativa inteligente com IA acima ou cadastre o alimento manualmente.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                            itemCount: _results.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, idx) {
                              final food = _results[idx];
                              return _FoodSearchTile(
                                food: food,
                                onTap: () => _selectFood(food),
                              );
                            },
                          ),
              ),
            ],
          ),

          // TAB 2: Saved Favorite Meals (1-tap logging)
          savedMealsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, _) => Center(child: Text('Erro: $err')),
            data: (meals) {
              if (meals.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.bookmark_border_rounded,
                          size: 52,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Nenhum Prato Favorito ainda',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'No Dashboard, toque no menu (⋮) de qualquer refeição registrada e escolha "Salvar como Prato Favorito" para lançar em 1 toque.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: meals.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, idx) {
                  final meal = meals[idx];
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  meal.name,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${meal.items.length} itens • ${meal.totalKcal.round()} kcal • ${meal.totalProtein.toStringAsFixed(1)}g prot',
                                  style: AppTheme.tabular(
                                    const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppTheme.emerald,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  meal.items
                                      .map((i) => '${i.foodName} (${i.grams.round()}g)')
                                      .join(', '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            children: [
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                ),
                                onPressed: () => _quickLogFavorite(meal),
                                child: const Text('+1 toque'),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Excluir favorito',
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: scheme.onSurfaceVariant,
                                ),
                                onPressed: () => ref
                                    .read(savedMealsProvider.notifier)
                                    .deleteSavedMeal(meal.id),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }
}

class _FoodSearchTile extends StatelessWidget {
  final FoodItem food;
  final VoidCallback onTap;

  const _FoodSearchTile({required this.food, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCustom = food.source != FoodSource.taco;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                            food.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: isCustom
                                ? AppTheme.skyCarbs.withValues(alpha: 0.14)
                                : scheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            food.source.label,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: isCustom
                                  ? AppTheme.skyCarbs
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Por 100g: ${food.proteinPer100g.toStringAsFixed(1)}g P • ${food.carbsPer100g.toStringAsFixed(1)}g C • ${food.fatPer100g.toStringAsFixed(1)}g G',
                      style: AppTheme.tabular(
                        TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (food.defaultServingLabel != null &&
                        food.defaultServingLabel!.isNotEmpty)
                      Text(
                        food.defaultServingLabel!,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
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
                    '${food.kcalPer100g.round()}',
                    style: AppTheme.tabular(
                      TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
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
