import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';

/// Ergonomic Multimodal Action Dock pinned at the bottom of the Home Dashboard:
/// - Central prominent Voice Capture CTA (tap OR press-and-hold to record)
/// - 1-tap shortcuts for Camera (Dish/Label), Barcode Scanner, Search, and Recipes
class MultimodalBottomBar extends StatelessWidget {
  final VoidCallback onVoiceTap;
  final VoidCallback onCameraTap;
  final VoidCallback onBarcodeTap;
  final VoidCallback onSearchTap;
  final VoidCallback onRecipesTap;
  final bool enabled;

  const MultimodalBottomBar({
    super.key,
    required this.onVoiceTap,
    required this.onCameraTap,
    required this.onBarcodeTap,
    required this.onSearchTap,
    required this.onRecipesTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return SafeArea(
      top: false,
      child: AbsorbPointer(
        absorbing: !enabled,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: enabled ? 1.0 : 0.65,
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1A1E24) : Colors.white,
              borderRadius: BorderRadius.circular(26),
              border: Border.all(
                color: scheme.outline.withValues(alpha: 0.9),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.10),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: _DockShortcut(
                    icon: Icons.camera_alt_outlined,
                    label: 'Câmera',
                    onTap: () {
                      AppHaptics.selection();
                      onCameraTap();
                    },
                  ),
                ),
                Expanded(
                  child: _DockShortcut(
                    icon: Icons.qr_code_scanner_rounded,
                    label: 'Código',
                    onTap: () {
                      AppHaptics.selection();
                      onBarcodeTap();
                    },
                  ),
                ),
                const SizedBox(width: 4),
                // Prominent central voice button (supports tap & long-press)
                GestureDetector(
                  onLongPressStart: (_) {
                    if (!enabled) return;
                    AppHaptics.medium();
                    onVoiceTap();
                  },
                  onTap: () {
                    if (!enabled) return;
                    AppHaptics.medium();
                    onVoiceTap();
                  },
                  child: Container(
                    height: 50,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppTheme.emerald, Color(0xFF059669)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.emerald.withValues(alpha: 0.38),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.mic_rounded, color: Colors.white, size: 22),
                        SizedBox(width: 5),
                        Text(
                          'Falar',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _DockShortcut(
                    icon: Icons.search_rounded,
                    label: 'Buscar',
                    onTap: () {
                      AppHaptics.selection();
                      onSearchTap();
                    },
                  ),
                ),
                Expanded(
                  child: _DockShortcut(
                    icon: Icons.menu_book_rounded,
                    label: 'Receitas',
                    onTap: () {
                      AppHaptics.selection();
                      onRecipesTap();
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DockShortcut extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _DockShortcut({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: scheme.onSurface),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
