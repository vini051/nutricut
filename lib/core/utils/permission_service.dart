import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

/// Explicit runtime permission helper with graceful denial recovery UI.
class PermissionService {
  PermissionService._();

  static bool get _supportsRuntimePermissions =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<bool> ensureMicrophonePermission(BuildContext context) async {
    if (!_supportsRuntimePermissions) return true;
    final status = await Permission.microphone.request();
    if (status.isGranted || status.isLimited) return true;

    final blocked = status.isPermanentlyDenied || status.isRestricted;
    if (context.mounted) {
      await _showPermissionDialog(
        context,
        title: 'Permissão de Microfone',
        body: blocked
            ? 'O acesso ao microfone foi bloqueado permanentemente. Habilite-o nas configurações do sistema para registrar refeições por voz.'
            : 'Precisamos do microfone para ouvir sua refeição e calcular os macros automaticamente com IA.',
        permanentlyDenied: blocked,
      );
    }
    return false;
  }

  static Future<bool> ensureCameraPermission(BuildContext context) async {
    if (!_supportsRuntimePermissions) return true;
    final status = await Permission.camera.request();
    if (status.isGranted || status.isLimited) return true;

    final blocked = status.isPermanentlyDenied || status.isRestricted;
    if (context.mounted) {
      await _showPermissionDialog(
        context,
        title: 'Permissão de Câmera',
        body: blocked
            ? 'O acesso à câmera foi bloqueado permanentemente. Habilite-o nas configurações do sistema para fotografar pratos, rótulos ou códigos de barras.'
            : 'Precisamos da câmera para fotografar pratos, ler tabelas nutricionais e escanear códigos de barras.',
        permanentlyDenied: blocked,
      );
    }
    return false;
  }

  static Future<void> _showPermissionDialog(
    BuildContext context, {
    required String title,
    required String body,
    required bool permanentlyDenied,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Agora não'),
          ),
          if (permanentlyDenied)
            FilledButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                openAppSettings();
              },
              child: const Text('Abrir Configurações'),
            ),
        ],
      ),
    );
  }
}
