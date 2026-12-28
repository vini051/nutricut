import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';

/// Smooth pulsing skeleton loader modal displayed while Gemini analyzes
/// audio, dish photography, or nutrition label OCR.
class AiProcessingDialog extends StatefulWidget {
  final String title;
  final String subtitle;

  const AiProcessingDialog({
    super.key,
    required this.title,
    required this.subtitle,
  });

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String subtitle,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AiProcessingDialog(title: title, subtitle: subtitle),
    );
  }

  @override
  State<AiProcessingDialog> createState() => _AiProcessingDialogState();
}

class _AiProcessingDialogState extends State<AiProcessingDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: scheme.outline),
        ),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _controller,
                builder: (_, _) {
                  final glow = 0.14 + (_controller.value * 0.22);
                  return Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: AppTheme.emerald.withValues(alpha: glow),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.8,
                          color: AppTheme.emerald,
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 16),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              // Subtle skeleton item preview lines
              AnimatedBuilder(
                animation: _controller,
                builder: (_, _) {
                  final opacity = 0.25 + (_controller.value * 0.35);
                  return Column(
                    children: [
                      _SkeletonLine(widthFactor: 0.92, opacity: opacity),
                      const SizedBox(height: 8),
                      _SkeletonLine(widthFactor: 0.72, opacity: opacity),
                      const SizedBox(height: 8),
                      _SkeletonLine(widthFactor: 0.84, opacity: opacity),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkeletonLine extends StatelessWidget {
  final double widthFactor;
  final double opacity;

  const _SkeletonLine({required this.widthFactor, required this.opacity});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: Container(
          height: 10,
          decoration: BoxDecoration(
            color: scheme.onSurfaceVariant.withValues(alpha: opacity * 0.4),
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }
}
