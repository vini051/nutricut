import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:nutricut/domain/repositories/food_repository.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/utils/gemini_preflight_guard.dart';
import 'package:nutricut/presentation/widgets/ai_processing_overlay.dart';
import 'package:nutricut/presentation/widgets/audio_recording_sheet.dart';
import 'package:nutricut/presentation/widgets/food_source_badge.dart';
import 'package:nutricut/presentation/widgets/nutrition_label_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/recipe_editor_sheet.dart';
import 'package:nutricut/presentation/widgets/review_items_sheet.dart';

/// Compact single-page Manual Search & Catalog screen (zero TabBar):
/// - Search input directly under AppBar (`"Buscar na TACO, Meus ou Receitas..."`)
/// - Single horizontal row of 4 mutually exclusive chips: `Todos | TACO | Meus | Receitas`
/// - Compact 3-line cards with fixed semantic source badge taxonomy
/// - CRUD (Edit/Delete with tombstones) + resilient Gemini free-text estimation
///   and audio-first recipe dictation CTA when `Receitas` is empty.
class ManualSearchScreen extends ConsumerStatefulWidget {
  final MealType? defaultMealType;
  final FoodSourceFilter initialFilter;

  const ManualSearchScreen({
    super.key,
    this.defaultMealType,
    this.initialFilter = FoodSourceFilter.all,
  });

  static Future<void> open(
    BuildContext context, {
    MealType? defaultMealType,
    FoodSourceFilter initialFilter = FoodSourceFilter.all,
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ManualSearchScreen(
          defaultMealType: defaultMealType,
          initialFilter: initialFilter,
        ),
      ),
    );
  }

  @override
  ConsumerState<ManualSearchScreen> createState() => _ManualSearchScreenState();
}

class _ManualSearchScreenState extends ConsumerState<ManualSearchScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  List<FoodItem> _results = const [];
  Set<String> _recentIds = const {};
  late FoodSourceFilter _sourceFilter;
  bool _loading = true;
  bool _isEstimatingAi = false;
  bool _isDictatingRecipe = false;
  String? _failedAiQuery;
  String? _failedAiError;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _sourceFilter = widget.initialFilter == FoodSourceFilter.custom
        ? FoodSourceFilter.customSimple
        : widget.initialFilter;
    _runSearch('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    setState(() {
      _query = value;
      if (_failedAiQuery != null && value.trim() != _failedAiQuery) {
        _failedAiQuery = null;
        _failedAiError = null;
      }
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      _runSearch(value);
    });
  }

  void _onFilterChanged(FoodSourceFilter filter) {
    if (_sourceFilter == filter) return;
    AppHaptics.selection();
    setState(() => _sourceFilter = filter);
    _runSearch(_query);
  }

  bool get _isNewestFirstFilter =>
      _sourceFilter == FoodSourceFilter.customSimple ||
      _sourceFilter == FoodSourceFilter.recipes;

  Future<void> _runSearch(String query) async {
    if (mounted) setState(() => _loading = true);
    final foodRepo = ref.read(foodRepositoryProvider);
    final items = await foodRepo.searchFoods(
      query,
      filter: _sourceFilter,
    );
    Set<String> recentIds = const {};
    if (query.trim().isEmpty && !_isNewestFirstFilter) {
      final recent = await foodRepo.getRecentlyLoggedFoods(
        limit: 12,
        filter: _sourceFilter,
      );
      recentIds = {for (final r in recent) r.id};
    }
    if (mounted) {
      setState(() {
        _results = items;
        _recentIds = recentIds;
        _loading = false;
      });
    }
  }

  MealType get _effectiveMealType =>
      widget.defaultMealType ?? AppDateUtils.suggestMealTypeForTime();

  Future<void> _persistRecipeEditorResult(RecipeEditorResult res) async {
    await ref.read(dailyLogsProvider.notifier).saveMaterializedRecipe(
          recipe: res.recipe,
          logPortionGrams: res.shouldLogPortion ? res.logPortionGrams : null,
          mealType: res.shouldLogPortion ? res.mealType : null,
        );
    await _runSearch(_query);
    if (!mounted) return;
    if (res.shouldLogPortion) {
      AppSnackBar.show(
        context,
        '${res.recipe.name} salva e registrada em ${res.mealType!.label}!',
      );
      Navigator.of(context).pop();
    } else if (res.isEditingExisting) {
      AppSnackBar.show(context, '"${res.recipe.name}" atualizada!');
    } else {
      AppSnackBar.show(context, 'Receita salva em Meus Alimentos');
    }
  }

  Future<void> _handleReviewConfirmResult(
    ReviewConfirmResult confirmed, {
    required String loggedSuccessMessage,
  }) async {
    if (confirmed.groupAsRecipeRequested) {
      final rawSum = confirmed.items.fold<double>(
        0.0,
        (sum, i) => sum + (i.grams.isFinite && i.grams > 0 ? i.grams : 0.0),
      );
      final res = await RecipeEditorSheet.show(
        context,
        initialIngredients: confirmed.items,
        initialYieldG: rawSum > 0 ? rawSum : null,
        initialPortionG: rawSum > 0 ? rawSum : 200.0,
        initialMealType: confirmed.mealType,
      );
      if (res != null && mounted) {
        await _persistRecipeEditorResult(res);
      }
      return;
    }

    if (confirmed.saveToCatalogOnly) {
      final savedCount = await ref
          .read(dailyLogsProvider.notifier)
          .saveDraftItemsToCatalogOnly(confirmed.items);
      await _runSearch(_query);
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
      Navigator.of(context).pop();
    }
  }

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
      headerBadgeText: food.isRecipe ? 'Receita' : food.source.label,
    );
    if (confirmed != null && mounted) {
      await _handleReviewConfirmResult(
        confirmed,
        loggedSuccessMessage:
            '${confirmed.items.first.name} registrado em ${confirmed.mealType.label}!',
      );
    }
  }

  Future<void> _estimateWithGemini(String freeText) async {
    final text = freeText.trim();
    if (text.isEmpty || _isEstimatingAi) return;

    setState(() {
      _isEstimatingAi = true;
      _failedAiQuery = null;
      _failedAiError = null;
    });

    final hasKey = await ensureGeminiApiKeyConfigured(
      context,
      ref,
      featureLabel: 'estimar alimentos com IA',
    );
    if (!hasKey || !mounted) {
      if (mounted) {
        setState(() => _isEstimatingAi = false);
      } else {
        _isEstimatingAi = false;
      }
      return;
    }

    final settings = await ref.read(settingsProvider.future);
    if (!mounted) {
      _isEstimatingAi = false;
      return;
    }

    unawaited(
      AiProcessingDialog.show(
        context,
        title: 'Estimando com Gemini...',
        subtitle: 'Consultando base local e calculando macros de "$text"',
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
    } on AppException catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        if (e.type == AppErrorType.validation) {
          setState(() {
            _failedAiQuery = null;
            _failedAiError = null;
          });
          AppSnackBar.showWarning(
            context,
            e.details != null ? '${e.message} ${e.details}' : e.message,
          );
        } else {
          setState(() {
            _failedAiQuery = text;
            _failedAiError = e.message;
          });
          AppSnackBar.showError(
            context,
            e.details != null ? '${e.message} ${e.details}' : e.message,
          );
        }
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        setState(() {
          _failedAiQuery = text;
          _failedAiError = 'Erro na estimativa IA: $e';
        });
        AppSnackBar.showError(context, 'Erro na estimativa IA: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isEstimatingAi = false);
      } else {
        _isEstimatingAi = false;
      }
    }
  }

  Future<void> _dictateRecipeFromEmptyState() async {
    if (_isDictatingRecipe) return;
    setState(() => _isDictatingRecipe = true);
    try {
      final hasKey = await ensureGeminiApiKeyConfigured(
        context,
        ref,
        featureLabel: 'ditar receitas por voz',
      );
      if (!hasKey || !mounted) return;

      final granted = await PermissionService.ensureMicrophonePermission(
        context,
      );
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
          title: 'Analisando sua receita...',
          subtitle:
              'Extraindo ingredientes, rendimento e macros via ${settings.geminiModel}',
        ),
      );

      try {
        final parsed = await ref
            .read(geminiServiceProvider)
            .parseRecipeFromAudio(
              audioBytes: audio.bytes,
              mimeType: audio.mimeType,
              model: settings.geminiModel,
            );
        ref.read(pendingAiInputProvider.notifier).clear();
        if (!mounted) return;
        Navigator.of(context, rootNavigator: true).pop();

        final res = await RecipeEditorSheet.show(
          context,
          initialAiResult: parsed,
          initialMealType: _effectiveMealType,
        );
        if (res != null && mounted) {
          await _persistRecipeEditorResult(res);
        }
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
          final msg = e is AppException && e.details != null
              ? '${e.message} ${e.details}'
              : e.toString();
          if (isDomainValidation) {
            AppSnackBar.showWarning(context, msg);
          } else {
            AppSnackBar.showError(context, msg);
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isDictatingRecipe = false);
      } else {
        _isDictatingRecipe = false;
      }
    }
  }

  Future<void> _openCreateRecipeSheet() async {
    final res = await RecipeEditorSheet.show(
      context,
      initialMealType: _effectiveMealType,
    );
    if (res == null || !mounted) return;
    await _persistRecipeEditorResult(res);
  }

  Future<void> _createCustomFood() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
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
                  'Adicionar à Base Pessoal',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Cadastre um alimento individual ou crie uma receita com rendimento real.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  key: const Key('new_menu_food_option'),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0x2238BDF8),
                    child: Icon(
                      Icons.local_offer_outlined,
                      color: AppTheme.skyCarbs,
                    ),
                  ),
                  title: const Text(
                    'Alimento / Rótulo',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Digitar macros por 100g, ler rótulo com IA ou escanear código',
                  ),
                  onTap: () => Navigator.of(ctx).pop('food'),
                ),
                const SizedBox(height: 4),
                ListTile(
                  key: const Key('new_menu_recipe_option'),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0x22A78BFA),
                    child: Icon(
                      Icons.soup_kitchen_outlined,
                      color: AppTheme.violetFiber,
                    ),
                  ),
                  title: const Text(
                    'Nova Receita',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'Ditar por áudio ou montar ingredientes com peso final pronto',
                  ),
                  onTap: () => Navigator.of(ctx).pop('recipe'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (choice == null || !mounted) return;

    if (choice == 'recipe') {
      await _openCreateRecipeSheet();
      return;
    }

    final res = await NutritionLabelEditorSheet.show(context);
    if (res == null || !mounted) return;

    await ref.read(foodRepositoryProvider).saveFood(res.food);
    ref.invalidate(customFoodLookupMapProvider);
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    await _runSearch(_query);

    if (res.logImmediately && mounted) {
      await _selectFood(res.food);
    } else if (mounted) {
      AppSnackBar.show(context, '${res.food.name} salvo na base local!');
    }
  }

  Future<void> _editCustomFood(FoodItem food) async {
    if (food.isRecipe) {
      final res = await RecipeEditorSheet.show(
        context,
        existingRecipe: food,
      );
      if (res == null || !mounted) return;
      await _persistRecipeEditorResult(res);
      return;
    }

    final res = await NutritionLabelEditorSheet.show(
      context,
      existingFood: food,
    );
    if (res == null || !mounted) return;

    await ref.read(foodRepositoryProvider).saveFood(res.food);
    ref.invalidate(customFoodLookupMapProvider);
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    await _runSearch(_query);

    if (mounted) {
      AppSnackBar.show(context, '"${res.food.name}" atualizado!');
    }
  }

  Future<void> _deleteCustomFood(FoodItem food) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          food.isRecipe
              ? 'Excluir receita?'
              : 'Excluir alimento personalizado?',
        ),
        content: Text(
          'Remover "${food.displayName}" da sua base pessoal?\n\n'
          'Os registros antigos no diário permanecem preservados e a exclusão será sincronizada com o GitHub.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.coral,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await AppHaptics.medium();
    await ref.read(foodRepositoryProvider).softDeleteFood(food.id);
    ref.invalidate(customFoodLookupMapProvider);
    unawaited(ref.read(syncControllerProvider.notifier).triggerBackgroundPush());
    await _runSearch(_query);

    if (mounted) {
      AppSnackBar.show(context, '"${food.name}" excluído da base pessoal');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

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
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              key: const Key('manual_search_field'),
              controller: _searchCtrl,
              autofocus: widget.initialFilter == FoodSourceFilter.all,
              textInputAction: TextInputAction.search,
              onChanged: _onSearchChanged,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Buscar na TACO, Meus ou Receitas...',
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

          // Single horizontal row of 4 mutually exclusive chips: Todos | TACO | Meus | Receitas
          Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              key: const Key('manual_search_filter_chips_row'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _SourceFilterChip(
                    key: const Key('search_filter_all'),
                    label: 'Todos',
                    selected: _sourceFilter == FoodSourceFilter.all,
                    onTap: () => _onFilterChanged(FoodSourceFilter.all),
                  ),
                  const SizedBox(width: 6),
                  _SourceFilterChip(
                    key: const Key('search_filter_taco'),
                    label: 'TACO',
                    selected: _sourceFilter == FoodSourceFilter.taco,
                    onTap: () => _onFilterChanged(FoodSourceFilter.taco),
                  ),
                  const SizedBox(width: 6),
                  _SourceFilterChip(
                    key: const Key('search_filter_custom'),
                    label: 'Meus',
                    selected: _sourceFilter == FoodSourceFilter.customSimple,
                    onTap: () =>
                        _onFilterChanged(FoodSourceFilter.customSimple),
                  ),
                  const SizedBox(width: 6),
                  _SourceFilterChip(
                    key: const Key('search_filter_recipes'),
                    label: 'Receitas',
                    selected: _sourceFilter == FoodSourceFilter.recipes,
                    onTap: () => _onFilterChanged(FoodSourceFilter.recipes),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),

          // Preserved-text 1-tap retry banner after AI failure (e.g. HTTP 503)
          if (_failedAiQuery != null && _failedAiError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Container(
                key: const Key('manual_search_ai_retry_banner'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.coral.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppTheme.coral.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.cloud_off_rounded,
                      size: 18,
                      color: AppTheme.coral,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _failedAiError!,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          Text(
                            '"$_failedAiQuery" preservado',
                            maxLines: 1,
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
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      onPressed: _isEstimatingAi
                          ? null
                          : () => _estimateWithGemini(_failedAiQuery!),
                      child: const Text('Tentar novamente'),
                    ),
                  ],
                ),
              ),
            ),

          if (_query.trim().length >= 3)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _isEstimatingAi
                    ? null
                    : () => _estimateWithGemini(_query),
                child: Opacity(
                  opacity: _isEstimatingAi ? 0.55 : 1.0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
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
                            _isEstimatingAi
                                ? 'Estimando "${_query.trim()}"...'
                                : 'Estimar "${_query.trim()}" com IA Gemini',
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
            ),

          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _results.isEmpty
                    ? _buildEmptyState(scheme)
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        itemCount: _results.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, idx) {
                          final food = _results[idx];
                          final isCustom = food.source != FoodSource.taco;
                          return CompactFoodTile(
                            food: food,
                            isRecent:
                                _query.trim().isEmpty &&
                                _recentIds.contains(food.id),
                            onTap: () => _selectFood(food),
                            onEdit: isCustom
                                ? () => _editCustomFood(food)
                                : null,
                            onDelete: isCustom
                                ? () => _deleteCustomFood(food)
                                : null,
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme scheme) {
    if (_sourceFilter == FoodSourceFilter.recipes && _query.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.soup_kitchen_outlined,
                size: 46,
                color: AppTheme.violetFiber,
              ),
              const SizedBox(height: 12),
              Text(
                'Nenhuma receita salva ainda',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Dite os ingredientes da panela por áudio ou monte manualmente com o peso final pronto.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const Key('recipes_empty_dictate_button'),
                onPressed: _isDictatingRecipe
                    ? null
                    : _dictateRecipeFromEmptyState,
                icon: const Icon(Icons.mic_rounded, size: 18),
                label: const Text('Ditar receita por áudio'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('recipes_empty_create_manual_button'),
                onPressed: _openCreateRecipeSheet,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Criar manualmente'),
              ),
            ],
          ),
        ),
      );
    }

    return Center(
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
              _sourceFilter == FoodSourceFilter.customSimple
                  ? 'Nenhum alimento personalizado encontrado.'
                  : _sourceFilter == FoodSourceFilter.recipes
                      ? 'Nenhuma receita encontrada.'
                      : 'Nenhum item encontrado na base local.',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Use a estimativa inteligente com IA acima ou cadastre em "+ Novo".',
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
}

class _SourceFilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SourceFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
      selected: selected,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      onSelected: (_) => onTap(),
    );
  }
}
