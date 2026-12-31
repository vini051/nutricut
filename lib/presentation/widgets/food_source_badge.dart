import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';

/// Fixed app-wide semantic badge taxonomy (strictly 1 source badge per item):
/// - **TACO**: verified emerald green (`Icons.verified_rounded`)
/// - **Personalizado**: sky blue (only for `isRecipe == false`)
/// - **Receita**: violet/indigo (never paired with `Personalizado`)
/// - **Open Food Facts / Web**: cyan (`#06B6D4`)
/// - **Estimativa IA**: amber
/// - **Recente** (optional temporal status, NOT a source): neutral gray with
///   subtle border so it never competes visually with TACO green.
class FoodBadgeStyle {
  static const Color tacoColor = AppTheme.emerald;
  static const Color customColor = AppTheme.skyCarbs;
  static const Color recipeColor = AppTheme.violetFiber;
  static const Color externalCyan = Color(0xFF06B6D4);
  static const Color aiAmber = AppTheme.amber;

  final String label;
  final Color color;
  final IconData? icon;

  const FoodBadgeStyle({
    required this.label,
    required this.color,
    this.icon,
  });

  factory FoodBadgeStyle.forFoodItem(FoodItem food) {
    if (food.isRecipe) {
      return const FoodBadgeStyle(
        label: 'Receita',
        color: recipeColor,
        icon: Icons.menu_book_rounded,
      );
    }
    switch (food.source) {
      case FoodSource.taco:
        return const FoodBadgeStyle(
          label: 'TACO',
          color: tacoColor,
          icon: Icons.verified_rounded,
        );
      case FoodSource.custom:
        return const FoodBadgeStyle(
          label: 'Personalizado',
          color: customColor,
        );
      case FoodSource.openFoodFacts:
        return const FoodBadgeStyle(
          label: 'Open Food Facts',
          color: externalCyan,
        );
      case FoodSource.ai:
        return const FoodBadgeStyle(
          label: 'Estimativa IA',
          color: aiAmber,
        );
    }
  }

  factory FoodBadgeStyle.forNutritionSource(
    NutritionDataSource source, {
    bool isRecipe = false,
  }) {
    if (isRecipe) {
      return const FoodBadgeStyle(
        label: 'Receita',
        color: recipeColor,
        icon: Icons.menu_book_rounded,
      );
    }
    switch (source) {
      case NutritionDataSource.taco:
        return const FoodBadgeStyle(
          label: 'TACO',
          color: tacoColor,
          icon: Icons.verified_rounded,
        );
      case NutritionDataSource.custom:
        return const FoodBadgeStyle(
          label: 'Personalizado',
          color: customColor,
        );
      case NutritionDataSource.openFoodFacts:
        return const FoodBadgeStyle(
          label: 'OpenFoodFacts',
          color: externalCyan,
        );
      case NutritionDataSource.webSearch:
        return const FoodBadgeStyle(
          label: 'Web',
          color: externalCyan,
          icon: Icons.public_rounded,
        );
      case NutritionDataSource.aiEstimate:
        return const FoodBadgeStyle(
          label: 'Estimativa IA',
          color: aiAmber,
        );
    }
  }
}

/// Compact semantic badge chip for food/nutrition sources.
class FoodSourceBadge extends StatelessWidget {
  final FoodBadgeStyle style;

  const FoodSourceBadge({super.key, required this.style});

  factory FoodSourceBadge.fromFoodItem(FoodItem food, {Key? key}) =>
      FoodSourceBadge(key: key, style: FoodBadgeStyle.forFoodItem(food));

  factory FoodSourceBadge.fromNutritionSource(
    NutritionDataSource source, {
    bool isRecipe = false,
    Key? key,
  }) =>
      FoodSourceBadge(
        key: key,
        style: FoodBadgeStyle.forNutritionSource(source, isRecipe: isRecipe),
      );

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: style.color.withValues(alpha: 0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (style.icon != null) ...[
            Icon(style.icon, size: 11, color: style.color),
            const SizedBox(width: 3),
          ],
          Text(
            style.label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: style.color,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Single semantic origin icon rendered inline next to each meal log item on
/// `HomeScreen`, aligned 1:1 with [FoodBadgeStyle] colors:
/// - `TACO`: `Icons.verified_rounded` in emerald green (`15`)
/// - `Receita`: `Icons.menu_book_rounded` in indigo/violet (`14.5`)
/// - `Personalizado`: `Icons.person_rounded` in sky blue (`14.5`)
/// - `OPEN_FOOD_FACTS` / `WEB_SEARCH`: `Icons.public_rounded` in cyan (`14.5`)
/// - `AI_ESTIMATE`: `Icons.auto_awesome` in amber (`15`)
class NutritionSourceHomeIcon extends StatelessWidget {
  final NutritionDataSource source;
  final bool isRecipe;

  const NutritionSourceHomeIcon({
    super.key,
    required this.source,
    this.isRecipe = false,
  });

  static ({IconData icon, Color color, double size, String tooltip}) resolve({
    required NutritionDataSource source,
    required bool isRecipe,
  }) {
    if (isRecipe) {
      return (
        icon: Icons.menu_book_rounded,
        color: FoodBadgeStyle.recipeColor,
        size: 14.5,
        tooltip: 'Receita personalizada',
      );
    }
    switch (source) {
      case NutritionDataSource.taco:
        return (
          icon: Icons.verified_rounded,
          color: FoodBadgeStyle.tacoColor,
          size: 15.0,
          tooltip: 'Base TACO verificada',
        );
      case NutritionDataSource.custom:
        return (
          icon: Icons.person_rounded,
          color: FoodBadgeStyle.customColor,
          size: 14.5,
          tooltip: 'Alimento personalizado',
        );
      case NutritionDataSource.openFoodFacts:
      case NutritionDataSource.webSearch:
        return (
          icon: Icons.public_rounded,
          color: FoodBadgeStyle.externalCyan,
          size: 14.5,
          tooltip: 'Fonte externa',
        );
      case NutritionDataSource.aiEstimate:
        return (
          icon: Icons.auto_awesome,
          color: FoodBadgeStyle.aiAmber,
          size: 15.0,
          tooltip: 'Estimativa IA',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = resolve(source: source, isRecipe: isRecipe);
    return Tooltip(
      message: spec.tooltip,
      child: Semantics(
        label: spec.tooltip,
        child: Icon(
          spec.icon,
          size: spec.size,
          color: spec.color.withValues(alpha: 0.90),
        ),
      ),
    );
  }
}

/// Neutral gray temporal status pill ("Recente") with subtle border that never
/// competes visually with TACO's verified green badge.
class RecentStatusBadge extends StatelessWidget {
  const RecentStatusBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outline),
      ),
      child: Text(
        'Recente',
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
          height: 1.1,
        ),
      ),
    );
  }
}

/// Compact 3-line food card shared between `ManualSearchScreen` and the local
/// picker/swap bottom sheet (`Trocar` / `+ Adicionar da base`):
/// - **Line 1:** Full food title (`maxLines: 1`, zero badges competing).
/// - **Line 2:** `[Source Badge]` + optional `[Recente]` + `• portion/yield`.
/// - **Line 3:** `Por 100g: X.Xg P • Y.Yg C • Z.Zg G` (`12sp`, tabular).
class CompactFoodTile extends StatelessWidget {
  final FoodItem food;
  final bool isRecent;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const CompactFoodTile({
    super.key,
    required this.food,
    this.isRecent = false,
    required this.onTap,
    this.onEdit,
    this.onDelete,
  });

  String _inlineMetaSuffix() {
    if (food.isRecipe && food.recipeYieldG != null) {
      return '${food.recipeYieldG!.round()}g (porção ${food.defaultServingG.round()}g)';
    }
    if (food.defaultServingLabel != null &&
        food.defaultServingLabel!.trim().isNotEmpty) {
      return food.defaultServingLabel!.trim();
    }
    return '${food.defaultServingG.round()}g';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isCustom = food.source != FoodSource.taco;
    final hasActions = isCustom && (onEdit != null || onDelete != null);

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 10, hasActions ? 4 : 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Line 1: Full title (no badges competing on this line)
                    Text(
                      food.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // Line 2: Compact inline metadata (1 source badge + optional Recente + portion/yield)
                    Row(
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FoodSourceBadge.fromFoodItem(
                                  food,
                                  key: food.isRecipe
                                      ? Key('food_tile_recipe_badge_${food.id}')
                                      : Key(
                                          'food_tile_source_badge_${food.id}',
                                        ),
                                ),
                                if (isRecent) ...[
                                  const SizedBox(width: 4),
                                  const RecentStatusBadge(),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '• ${_inlineMetaSuffix()}',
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
                    // Line 3: Compact macros per 100g
                    Text(
                      'Por 100g: ${food.proteinPer100g.toStringAsFixed(1)}g P • ${food.carbsPer100g.toStringAsFixed(1)}g C • ${food.fatPer100g.toStringAsFixed(1)}g G',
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
              const SizedBox(width: 6),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${food.kcalPer100g.round()}',
                    style: AppTheme.tabular(
                      TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                        height: 1.1,
                      ),
                    ),
                  ),
                  Text(
                    'kcal/100g',
                    style: TextStyle(
                      fontSize: 9.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (hasActions)
                SizedBox(
                  width: 30,
                  child: PopupMenuButton<String>(
                    key: Key('custom_food_menu_${food.id}'),
                    tooltip: food.isRecipe
                        ? 'Opções da receita'
                        : 'Opções do alimento personalizado',
                    padding: EdgeInsets.zero,
                    iconSize: 19,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 19,
                      color: scheme.onSurfaceVariant,
                    ),
                  onSelected: (value) {
                    if (value == 'edit') {
                      onEdit?.call();
                    } else if (value == 'delete') {
                      onDelete?.call();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'edit',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.edit_outlined, size: 19),
                        title: Text('Editar'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          size: 19,
                          color: AppTheme.coral,
                        ),
                        title: Text(
                          'Excluir',
                          style: TextStyle(color: AppTheme.coral),
                        ),
                      ),
                    ),
                  ],
                ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
