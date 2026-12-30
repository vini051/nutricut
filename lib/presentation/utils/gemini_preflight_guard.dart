import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/settings/settings_screen.dart';

/// Centralized preflight guard for every AI-powered trigger in NutriCut
/// (voice meal/recipe dictation, dish photo, nutrition label OCR, free-text AI).
///
/// Reads `GEMINI_API_KEY` from [secureStorageProvider] (`flutter_secure_storage`)
/// and validates `key != null && key.trim().isNotEmpty`.
///
/// When missing/empty, displays a modal-safe notification on the root [Overlay]
/// (guaranteed to appear above any open `showModalBottomSheet` or `Dialog`) with
/// a 1-tap **"Configurar"** action that pushes [SettingsScreen], and returns
/// `false` so callers abort before requesting mic/camera permissions or network.
Future<bool> ensureGeminiApiKeyConfigured(
  BuildContext context,
  WidgetRef ref, {
  String? featureLabel,
}) async {
  final key = await ref.read(secureStorageProvider).getGeminiApiKey();
  if (key != null && key.trim().isNotEmpty) {
    return true;
  }

  if (!context.mounted) return false;

  final navigator = Navigator.maybeOf(context, rootNavigator: true);
  final suffix = (featureLabel != null && featureLabel.trim().isNotEmpty)
      ? ' para ${featureLabel.trim()}'
      : ' para usar recursos de IA';

  AppSnackBar.showAboveModals(
    context,
    'Configure sua GEMINI_API_KEY nas Configurações$suffix.',
    bannerKey: const Key('gemini_missing_key_banner'),
    actionKey: const Key('gemini_missing_key_configure_button'),
    actionLabel: 'Configurar',
    onAction: () {
      if (context.mounted) {
        SettingsScreen.open(context);
      } else if (navigator != null && navigator.mounted) {
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const SettingsScreen()),
        );
      }
    },
  );
  return false;
}
