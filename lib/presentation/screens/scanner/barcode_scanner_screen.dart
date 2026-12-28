import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';

/// Fullscreen barcode scanner using `mobile_scanner` with clean reticle overlay,
/// flashlight toggle, local SQLite cache check, Open Food Facts v2 API lookup,
/// and manual barcode input fallback (great for damaged labels & Windows/Linux desktop).
class BarcodeScannerScreen extends ConsumerStatefulWidget {
  const BarcodeScannerScreen({super.key});

  static Future<FoodItem?> open(BuildContext context) {
    return Navigator.of(context).push<FoodItem>(
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
  }

  @override
  ConsumerState<BarcodeScannerScreen> createState() =>
      _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends ConsumerState<BarcodeScannerScreen> {
  MobileScannerController? _controller;
  bool _isLookingUp = false;
  bool _torchOn = false;
  String? _lastScannedCode;

  bool get _isCameraSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    if (_isCameraSupported) {
      _controller = MobileScannerController(
        detectionSpeed: DetectionSpeed.normal,
        formats: const [
          BarcodeFormat.ean13,
          BarcodeFormat.ean8,
          BarcodeFormat.upcA,
          BarcodeFormat.upcE,
          BarcodeFormat.code128,
        ],
      );
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _handleBarcode(String code) async {
    final cleaned = code.trim();
    if (cleaned.isEmpty || _isLookingUp || cleaned == _lastScannedCode) return;

    setState(() {
      _isLookingUp = true;
      _lastScannedCode = cleaned;
    });
    await AppHaptics.confirm();

    try {
      // 1. Check local SQLite first (instant, works 100% offline!)
      final local =
          await ref.read(foodRepositoryProvider).findByBarcode(cleaned);
      if (local != null) {
        if (mounted) Navigator.of(context).pop(local);
        return;
      }

      // 2. Layer 2: Query Open Food Facts API v2
      final fetched = await ref
          .read(openFoodFactsServiceProvider)
          .fetchProductByBarcode(cleaned);
      if (mounted) {
        Navigator.of(context).pop(fetched);
      }
    } on AppException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLookingUp = false;
        _lastScannedCode = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e.details != null ? '${e.message} ${e.details}' : e.message,
          ),
          backgroundColor: AppTheme.amber,
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLookingUp = false;
        _lastScannedCode = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erro ao buscar código $cleaned: $e'),
          backgroundColor: AppTheme.coral,
        ),
      );
    }
  }

  Future<void> _openManualEntryDialog() async {
    final ctrl = TextEditingController();
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Digitar Código de Barras'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Código EAN-13 / UPC',
            hintText: 'Ex: 7891000100103',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('Buscar'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (entered != null && entered.trim().isNotEmpty) {
      await _handleBarcode(entered);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.72),
        foregroundColor: Colors.white,
        title: const Text(
          'Código de Barras',
          style: TextStyle(color: Colors.white),
        ),
        actions: [
          if (_controller != null)
            IconButton(
              tooltip: _torchOn ? 'Desligar lanterna' : 'Ligar lanterna',
              icon: Icon(
                _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                color: _torchOn ? AppTheme.amber : Colors.white,
              ),
              onPressed: () async {
                await AppHaptics.light();
                await _controller?.toggleTorch();
                if (mounted) setState(() => _torchOn = !_torchOn);
              },
            ),
          IconButton(
            tooltip: 'Digitar código manualmente',
            icon: const Icon(Icons.keyboard_outlined, color: Colors.white),
            onPressed: _isLookingUp ? null : _openManualEntryDialog,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_controller != null)
            MobileScanner(
              controller: _controller!,
              onDetect: (capture) {
                for (final barcode in capture.barcodes) {
                  final raw = barcode.rawValue;
                  if (raw != null && raw.isNotEmpty) {
                    _handleBarcode(raw);
                    break;
                  }
                }
              },
            )
          else
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.qr_code_scanner_rounded,
                      size: 64,
                      color: scheme.primary,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Scanner de câmera disponível em dispositivos móveis.\nDigite o código de barras EAN para consultar o Open Food Facts.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 14),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _isLookingUp ? null : _openManualEntryDialog,
                      icon: const Icon(Icons.keyboard_rounded),
                      label: const Text('Digitar código de barras'),
                    ),
                  ],
                ),
              ),
            ),

          // Clean scanning reticle overlay
          if (_controller != null)
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 280,
                  height: 170,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: _isLookingUp ? AppTheme.amber : AppTheme.emerald,
                      width: 2.5,
                    ),
                    color: Colors.transparent,
                  ),
                ),
              ),
            ),

          // Bottom hint pill
          Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                ),
                child: _isLookingUp
                    ? const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: AppTheme.emerald,
                            ),
                          ),
                          SizedBox(width: 12),
                          Text(
                            'Consultando Open Food Facts...',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      )
                    : const Text(
                        'Aponte para o código de barras da embalagem ou toque no teclado acima para digitar.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
