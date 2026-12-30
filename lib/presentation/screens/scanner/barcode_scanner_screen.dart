import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/utils/gemini_preflight_guard.dart';
import 'package:nutricut/presentation/widgets/nutrition_label_editor_sheet.dart';

/// Deterministic finite state machine for [BarcodeScannerScreen] eliminating
/// rapid `onDetect` callback loops and SnackBar flickering.
enum BarcodeScannerStatus { scanning, loading, notFound, error }

enum BarcodeScanAction {
  foundFood,
  scanLabelWithAi,
  manualFoodCreated,
  notFoundBarcode,
}

/// Structured outcome returned by [BarcodeScannerScreen.open] and
/// [BarcodeScannerScreen.openForPicker].
class BarcodeScanOutcome {
  final BarcodeScanAction action;
  final FoodItem? food;
  final String? barcode;
  final String? message;
  final bool logImmediately;

  const BarcodeScanOutcome.found(FoodItem this.food)
      : action = BarcodeScanAction.foundFood,
        barcode = null,
        message = null,
        logImmediately = true;

  const BarcodeScanOutcome.scanLabelWithAi({this.barcode})
      : action = BarcodeScanAction.scanLabelWithAi,
        food = null,
        message = null,
        logImmediately = false;

  const BarcodeScanOutcome.manualCreated(
    FoodItem this.food, {
    this.logImmediately = true,
  })  : action = BarcodeScanAction.manualFoodCreated,
        barcode = null,
        message = null;

  const BarcodeScanOutcome.notFound(
    String this.barcode, {
    this.message,
  })  : action = BarcodeScanAction.notFoundBarcode,
        food = null,
        logImmediately = false;
}

typedef ScannerViewBuilder = Widget Function(
  BuildContext context,
  void Function(String rawBarcode) onBarcodeDetected,
);

/// Fullscreen barcode scanner using `mobile_scanner` with an explicit finite
/// state machine (`scanning -> loading -> notFound / error`), immediate pause
/// on detection, stable 3-action recovery panel, 3s rescan cooldown for the
/// same unrecognized EAN, and clean controller disposal.
class BarcodeScannerScreen extends ConsumerStatefulWidget {
  final DateTime Function()? clock;
  final Duration rescanCooldown;
  final ScannerViewBuilder? scannerViewBuilder;
  final Future<void> Function()? onPauseScanner;
  final Future<void> Function()? onResumeScanner;

  /// When `true` (used by "+ Novo" / [NutritionLabelEditorSheet]), unrecognized
  /// barcodes return directly via [BarcodeScanOutcome.notFound] instead of
  /// launching the standalone 3-action recovery panel.
  final bool pickerMode;

  const BarcodeScannerScreen({
    super.key,
    this.clock,
    this.rescanCooldown = const Duration(seconds: 3),
    this.scannerViewBuilder,
    this.onPauseScanner,
    this.onResumeScanner,
    this.pickerMode = false,
  });

  static Future<BarcodeScanOutcome?> open(BuildContext context) {
    return Navigator.of(context).push<BarcodeScanOutcome>(
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
  }

  static Future<BarcodeScanOutcome?> openForPicker(BuildContext context) {
    return Navigator.of(context).push<BarcodeScanOutcome>(
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(pickerMode: true),
      ),
    );
  }

  @override
  ConsumerState<BarcodeScannerScreen> createState() =>
      _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends ConsumerState<BarcodeScannerScreen> {
  MobileScannerController? _controller;
  BarcodeScannerStatus _status = BarcodeScannerStatus.scanning;
  String? _activeBarcode;
  String? _statusMessage;
  String? _cooldownBarcode;
  DateTime? _cooldownUntil;
  bool _torchOn = false;

  bool get _isCameraSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    if (widget.scannerViewBuilder == null && _isCameraSupported) {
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
    final ctrl = _controller;
    _controller = null;
    if (ctrl != null) {
      unawaited(_safeDisposeController(ctrl));
    }
    super.dispose();
  }

  Future<void> _safeDisposeController(MobileScannerController ctrl) async {
    try {
      await ctrl.stop();
    } catch (_) {}
    try {
      await ctrl.dispose();
    } catch (_) {}
  }

  Future<void> _pauseScanner() async {
    if (widget.onPauseScanner != null) {
      try {
        await widget.onPauseScanner!.call();
      } catch (_) {}
      return;
    }
    try {
      await _controller?.stop();
    } catch (_) {}
  }

  Future<void> _resumeScanner() async {
    if (widget.onResumeScanner != null) {
      try {
        await widget.onResumeScanner!.call();
      } catch (_) {}
      return;
    }
    try {
      await _controller?.start();
    } catch (_) {}
  }

  Future<void> _handleBarcode(
    String rawCode, {
    bool bypassCooldown = false,
  }) async {
    final cleaned = rawCode.trim();
    if (cleaned.isEmpty) return;

    // Strict finite-state guard: ignore all callbacks unless actively scanning.
    if (_status != BarcodeScannerStatus.scanning) return;

    // Respect 3-second cooldown for the same EAN that just failed/was not found.
    if (!bypassCooldown &&
        _cooldownBarcode != null &&
        _cooldownBarcode == cleaned &&
        _cooldownUntil != null &&
        _now().isBefore(_cooldownUntil!)) {
      return;
    }

    // Transition synchronously BEFORE any await to block rapid duplicate frames.
    setState(() {
      _status = BarcodeScannerStatus.loading;
      _activeBarcode = cleaned;
      _statusMessage = null;
    });
    unawaited(_pauseScanner());
    await AppHaptics.confirm();

    try {
      // 1. Check local SQLite first (instant, works 100% offline!)
      final local =
          await ref.read(foodRepositoryProvider).findByBarcode(cleaned);
      if (local != null) {
        if (mounted) {
          Navigator.of(context).pop(BarcodeScanOutcome.found(local));
        }
        return;
      }

      // 2. Layer 2: Query Open Food Facts API v2 (validated via OffNutritionValidator)
      final fetched = await ref
          .read(openFoodFactsServiceProvider)
          .fetchProductByBarcode(cleaned);
      if (mounted) {
        Navigator.of(context).pop(BarcodeScanOutcome.found(fetched));
      }
    } on AppException catch (e) {
      if (!mounted) return;
      if (widget.pickerMode) {
        Navigator.of(context).pop(
          BarcodeScanOutcome.notFound(cleaned, message: e.message),
        );
        return;
      }
      final isNotFound =
          e.type == AppErrorType.notFound || e.type == AppErrorType.validation;
      setState(() {
        _status = isNotFound
            ? BarcodeScannerStatus.notFound
            : BarcodeScannerStatus.error;
        _activeBarcode = cleaned;
        _statusMessage = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      final fallbackMsg =
          'Não foi possível consultar o código $cleaned no momento.';
      if (widget.pickerMode) {
        Navigator.of(context).pop(
          BarcodeScanOutcome.notFound(cleaned, message: fallbackMsg),
        );
        return;
      }
      setState(() {
        _status = BarcodeScannerStatus.error;
        _activeBarcode = cleaned;
        _statusMessage = fallbackMsg;
      });
    }
  }

  Future<void> _rescanAnotherBarcode() async {
    await AppHaptics.light();
    if (!mounted) return;
    final failedCode = _activeBarcode;
    setState(() {
      if (failedCode != null && failedCode.isNotEmpty) {
        _cooldownBarcode = failedCode;
        _cooldownUntil = _now().add(widget.rescanCooldown);
      }
      _status = BarcodeScannerStatus.scanning;
      _activeBarcode = null;
      _statusMessage = null;
    });
    unawaited(_resumeScanner());
  }

  bool _isCheckingAiKey = false;

  Future<void> _requestLabelOcrWithAi() async {
    if (_isCheckingAiKey) return;
    _isCheckingAiKey = true;
    try {
      await AppHaptics.selection();
      if (!mounted) return;
      final hasKey = await ensureGeminiApiKeyConfigured(
        context,
        ref,
        featureLabel: 'ler rótulos com IA',
      );
      if (!hasKey || !mounted) return;
      Navigator.of(context).pop(
        BarcodeScanOutcome.scanLabelWithAi(barcode: _activeBarcode),
      );
    } finally {
      _isCheckingAiKey = false;
    }
  }

  Future<void> _createManualFoodForBarcode() async {
    final code = _activeBarcode;
    await AppHaptics.selection();
    if (!mounted) return;

    final savedResult = await NutritionLabelEditorSheet.show(
      context,
      initialBarcode: code,
      title: 'Cadastrar Produto (EAN)',
    );
    if (savedResult == null || !mounted) return;

    await ref.read(foodRepositoryProvider).saveFood(savedResult.food);
    unawaited(
      ref.read(syncControllerProvider.notifier).triggerBackgroundPush(),
    );
    if (!mounted) return;

    Navigator.of(context).pop(
      BarcodeScanOutcome.manualCreated(
        savedResult.food,
        logImmediately: savedResult.logImmediately,
      ),
    );
  }

  Future<void> _openManualEntryDialog() async {
    if (_status == BarcodeScannerStatus.loading) return;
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
    WidgetsBinding.instance.addPostFrameCallback((_) => ctrl.dispose());
    if (mounted && entered != null && entered.trim().isNotEmpty) {
      if (_status != BarcodeScannerStatus.scanning) {
        setState(() {
          _status = BarcodeScannerStatus.scanning;
          _activeBarcode = null;
          _statusMessage = null;
        });
      }
      await _handleBarcode(entered, bypassCooldown: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLoading = _status == BarcodeScannerStatus.loading;
    final isPausedFeedback =
        _status == BarcodeScannerStatus.notFound ||
        _status == BarcodeScannerStatus.error;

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
              onPressed: isPausedFeedback
                  ? null
                  : () async {
                      await AppHaptics.light();
                      await _controller?.toggleTorch();
                      if (mounted) setState(() => _torchOn = !_torchOn);
                    },
            ),
          IconButton(
            tooltip: 'Digitar código manualmente',
            icon: const Icon(Icons.keyboard_outlined, color: Colors.white),
            onPressed: isLoading ? null : _openManualEntryDialog,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.scannerViewBuilder != null)
            widget.scannerViewBuilder!(
              context,
              (raw) => _handleBarcode(raw),
            )
          else if (_controller != null)
            MobileScanner(
              controller: _controller!,
              onDetect: (capture) {
                if (_status != BarcodeScannerStatus.scanning) return;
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
                      'Scanner de câmera disponível em dispositivos móveis.\nDigite o código de barras EAN para consultar a base local e o Open Food Facts.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 14),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: isLoading ? null : _openManualEntryDialog,
                      icon: const Icon(Icons.keyboard_rounded),
                      label: const Text('Digitar código de barras'),
                    ),
                  ],
                ),
              ),
            ),

          // Clean scanning reticle overlay while scanning/loading
          if ((_controller != null || widget.scannerViewBuilder != null) &&
              !isPausedFeedback)
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 280,
                  height: 170,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isLoading ? AppTheme.amber : AppTheme.emerald,
                      width: 2.5,
                    ),
                    color: Colors.transparent,
                  ),
                ),
              ),
            ),

          // Stable bottom state panel (replaces rapid flickering SnackBars!)
          Positioned(
            left: 16,
            right: 16,
            bottom: 24,
            child: SafeArea(
              child: isPausedFeedback
                  ? _BarcodeNotFoundPanel(
                      isError: _status == BarcodeScannerStatus.error,
                      barcode: _activeBarcode ?? '',
                      message: _statusMessage ??
                          'Código não encontrado na base local nem no Open Food Facts.',
                      onScanLabelWithAi: _requestLabelOcrWithAi,
                      onCreateManually: _createManualFoodForBarcode,
                      onRescanAnother: _rescanAnotherBarcode,
                    )
                  : Container(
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
                      child: isLoading
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: AppTheme.emerald,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    'Consultando ${_activeBarcode ?? "código"}...',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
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

class _BarcodeNotFoundPanel extends StatelessWidget {
  final bool isError;
  final String barcode;
  final String message;
  final VoidCallback onScanLabelWithAi;
  final VoidCallback onCreateManually;
  final VoidCallback onRescanAnother;

  const _BarcodeNotFoundPanel({
    required this.isError,
    required this.barcode,
    required this.message,
    required this.onScanLabelWithAi,
    required this.onCreateManually,
    required this.onRescanAnother,
  });

  @override
  Widget build(BuildContext context) {
    final accent = isError ? AppTheme.coral : AppTheme.amber;
    return Container(
      key: Key(isError ? 'barcode_error_panel' : 'barcode_not_found_panel'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1D24),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.4),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isError
                      ? Icons.wifi_off_rounded
                      : Icons.qr_code_2_rounded,
                  color: accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isError
                          ? 'Falha ao consultar código'
                          : 'Código não encontrado',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (barcode.isNotEmpty)
                      Text(
                        'EAN: $barcode',
                        key: const Key('barcode_panel_ean_text'),
                        style: AppTheme.tabular(
                          TextStyle(
                            color: accent,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: const TextStyle(
              color: Color(0xFFD1D5DB),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const Key('barcode_action_scan_label'),
            onPressed: onScanLabelWithAi,
            icon: const Icon(Icons.document_scanner_outlined, size: 18),
            label: const Text('Ler rótulo com IA'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('barcode_action_manual_create'),
            onPressed: onCreateManually,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Color(0xFF4B5563)),
            ),
            icon: const Icon(Icons.edit_note_rounded, size: 18),
            label: const Text('Cadastrar manualmente'),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            key: const Key('barcode_action_rescan'),
            onPressed: onRescanAnother,
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.emerald,
            ),
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
            label: const Text(
              'Escanear outro código',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
