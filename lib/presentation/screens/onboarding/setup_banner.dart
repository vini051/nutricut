import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';

/// Friendly setup guidance banner shown on Home when Gemini AI or GitHub Sync
/// has not yet been configured. Never blocks offline TACO logging.
class SetupOnboardingBanner extends StatelessWidget {
  final bool hasGeminiKey;
  final bool hasGithubSync;
  final VoidCallback onOpenSettings;
  final VoidCallback onDismiss;

  const SetupOnboardingBanner({
    super.key,
    required this.hasGeminiKey,
    required this.hasGithubSync,
    required this.onOpenSettings,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    if (hasGeminiKey && hasGithubSync) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    final missingParts = <String>[
      if (!hasGeminiKey) 'Gemini AI (voz e fotos)',
      if (!hasGithubSync) 'GitHub Sync',
    ].join(' e ');

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.amber.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.amber.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.amber.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(
              Icons.tune_rounded,
              size: 18,
              color: AppTheme.amber,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Complete o Setup Inicial',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Você já pode usar a Tabela TACO 100% offline. Configure $missingParts para liberar todo o poder do NutriCut.',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                      ),
                      onPressed: onOpenSettings,
                      child: const Text('Configurar agora'),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: onDismiss,
                      child: const Text('Depois'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
