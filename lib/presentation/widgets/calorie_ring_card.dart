import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/domain/entities/meal_log_entry.dart';
import 'package:nutricut/domain/entities/user_settings.dart';

/// Executive Nutrition Summary Card:
/// - Hero Calorie Ring + Remaining Calorie Balance (tabular figures)
/// - Primary Highlighted Protein Progress Bar (30% cutting anchor)
/// - Secondary Carbohydrates & Fats Progress Bars + Fiber micro-badge
class CalorieRingCard extends StatelessWidget {
  final MacroTotals totals;
  final UserSettings settings;

  const CalorieRingCard({
    super.key,
    required this.totals,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    double safeFinite(double v) => v.isFinite && v >= 0 ? v : 0.0;

    final goalKcal = settings.dailyKcalGoal > 0
        ? settings.dailyKcalGoal.toDouble()
        : 0.0;
    final consumedKcal = safeFinite(totals.kcal);
    final remainingKcal = goalKcal - consumedKcal;
    final rawRatio = goalKcal > 0 ? (consumedKcal / goalKcal) : 0.0;
    final kcalRatio = rawRatio.isFinite && rawRatio >= 0 ? rawRatio : 0.0;
    final isOverKcal = remainingKcal < 0;
    final isNearLimit = !isOverKcal && kcalRatio >= 0.92;

    final ringColor = isOverKcal
        ? AppTheme.coral
        : (isNearLimit ? AppTheme.amber : AppTheme.emerald);

    final proteinGoal = safeFinite(settings.proteinGoalGrams);
    final carbsGoal = safeFinite(settings.carbsGoalGrams);
    final fatGoal = safeFinite(settings.fatGoalGrams);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top section: Calorie Ring + Consumed / Remaining hero stats
            Row(
              children: [
                SizedBox(
                  width: 118,
                  height: 118,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: kcalRatio.clamp(0.0, 1.0)),
                    duration: const Duration(milliseconds: 520),
                    curve: Curves.easeOutCubic,
                    builder: (context, animatedRatio, _) {
                      return CustomPaint(
                        painter: _CalorieRingPainter(
                          progress: animatedRatio,
                          color: ringColor,
                          trackColor: isDark
                              ? const Color(0xFF282D36)
                              : const Color(0xFFE2E8F0),
                        ),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${remainingKcal.abs().round()}',
                                style: AppTheme.tabular(
                                  TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.8,
                                    color: isOverKcal
                                        ? AppTheme.coral
                                        : scheme.onSurface,
                                  ),
                                ),
                              ),
                              Text(
                                isOverKcal ? 'kcal acima' : 'restantes',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: isOverKcal
                                      ? AppTheme.coral
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Calorias',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: ringColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${(kcalRatio * 100).round()}%',
                              style: AppTheme.tabular(
                                TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: ringColor,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: RichText(
                          text: TextSpan(
                            children: [
                              TextSpan(
                                text: '${consumedKcal.round()}',
                                style: AppTheme.tabular(
                                  TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.7,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                              TextSpan(
                                text: ' / ${settings.dailyKcalGoal} kcal',
                                style: AppTheme.tabular(
                                  TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: kcalRatio.clamp(0.0, 1.0),
                          minHeight: 7,
                          backgroundColor: isDark
                              ? const Color(0xFF282D36)
                              : const Color(0xFFE2E8F0),
                          valueColor: AlwaysStoppedAnimation<Color>(ringColor),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(
                            Icons.eco_outlined,
                            size: 13,
                            color: AppTheme.violetFiber,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              'Fibras: ${totals.fiber.toStringAsFixed(1)}g',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.tabular(
                                TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurfaceVariant,
                                ),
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

            const SizedBox(height: 18),
            const Divider(),
            const SizedBox(height: 14),

            // Primary Highlighted Macro: PROTEIN (Cutting priority)
            _PrimaryProteinBar(
              consumed: totals.protein,
              goal: proteinGoal,
              pct: settings.proteinPct,
            ),

            const SizedBox(height: 14),

            // Secondary Macros: CARBS & FAT side-by-side
            Row(
              children: [
                Expanded(
                  child: _SecondaryMacroBar(
                    label: 'Carboidratos',
                    consumed: totals.carbs,
                    goal: carbsGoal,
                    color: isDark ? AppTheme.skyCarbs : AppTheme.skyCarbsLight,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: _SecondaryMacroBar(
                    label: 'Gorduras',
                    consumed: totals.fat,
                    goal: fatGoal,
                    color: AppTheme.amber,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryProteinBar extends StatelessWidget {
  final double consumed;
  final double goal;
  final int pct;

  const _PrimaryProteinBar({
    required this.consumed,
    required this.goal,
    required this.pct,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ratio = goal > 0 ? (consumed / goal) : 0.0;
    final remaining = (goal - consumed).clamp(0.0, double.infinity);
    final goalReached = consumed >= goal && goal > 0;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.emerald.withValues(alpha: isDark ? 0.09 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.emerald.withValues(alpha: goalReached ? 0.5 : 0.22),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.fitness_center_rounded,
                size: 16,
                color: AppTheme.emerald,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Proteína ($pct%)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                flex: 0,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: '${consumed.toStringAsFixed(1)}g',
                          style: AppTheme.tabular(
                            const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.emerald,
                            ),
                          ),
                        ),
                        TextSpan(
                          text: ' / ${goal.round()}g',
                          style: AppTheme.tabular(
                            TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: ratio.clamp(0.0, 1.0)),
            duration: const Duration(milliseconds: 450),
            curve: Curves.easeOutCubic,
            builder: (context, val, _) => ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: val,
                minHeight: 9,
                backgroundColor: isDark
                    ? const Color(0xFF1E2924)
                    : const Color(0xFFD1FAE5),
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppTheme.emerald,
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            goalReached
                ? 'Meta de proteína atingida!'
                : 'Faltam ${remaining.toStringAsFixed(0)}g para a meta proteica',
            style: AppTheme.tabular(
              TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: goalReached ? AppTheme.emerald : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SecondaryMacroBar extends StatelessWidget {
  final String label;
  final double consumed;
  final double goal;
  final Color color;

  const _SecondaryMacroBar({
    required this.label,
    required this.consumed,
    required this.goal,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ratio = goal > 0 ? (consumed / goal) : 0.0;
    final exceeded = consumed > goal && goal > 0;
    final barColor = exceeded ? AppTheme.coral : color;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              '${consumed.round()}/${goal.round()}g',
              maxLines: 1,
              softWrap: false,
              style: AppTheme.tabular(
                TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: exceeded ? AppTheme.coral : scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: ratio.clamp(0.0, 1.0)),
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          builder: (context, val, _) => ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: val,
              minHeight: 6,
              backgroundColor: isDark
                  ? const Color(0xFF282D36)
                  : const Color(0xFFE2E8F0),
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
        ),
      ],
    );
  }
}

class _CalorieRingPainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color trackColor;

  const _CalorieRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const strokeWidth = 11.0;
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    final progressPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0) {
      const startAngle = -math.pi / 2;
      final sweepAngle = 2 * math.pi * progress.clamp(0.0, 1.0);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        false,
        progressPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CalorieRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}
