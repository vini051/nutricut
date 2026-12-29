import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/core/utils/permission_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/scanner/barcode_scanner_screen.dart';

class CustomFoodSaveResult {
  final FoodItem food;
  final bool logImmediately;

  const CustomFoodSaveResult({
    required this.food,
    required this.logImmediately,
  });
}

typedef ScanBarcodeShortcutFn = Future<BarcodeScanOutcome?> Function(
  BuildContext context,
);

typedef ReadLabelWithAiShortcutFn = Future<NutritionLabelOcrResult?> Function(
  BuildContext context, {
  String? currentBarcode,
});

/// Editable nutrition facts modal (per 100g) populated manually via "+ Novo",
/// via assisted "Escanear código" / "Ler rótulo (IA)" shortcuts, or when
/// editing an existing custom food. Saves directly to local SQLite & GitHub
/// sync without writing to `meal_logs` unless requested.
class NutritionLabelEditorSheet extends ConsumerStatefulWidget {
  final NutritionLabelOcrResult? prefilled;
  final FoodItem? existingFood;
  final String? initialBarcode;
  final String title;
  final ScanBarcodeShortcutFn? onScanBarcodeOverride;
  final ReadLabelWithAiShortcutFn? onReadLabelWithAiOverride;

  const NutritionLabelEditorSheet({
    super.key,
    this.prefilled,
    this.existingFood,
    this.initialBarcode,
    this.title = 'Cadastrar Alimento (por 100g)',
    this.onScanBarcodeOverride,
    this.onReadLabelWithAiOverride,
  });

  static Future<CustomFoodSaveResult?> show(
    BuildContext context, {
    NutritionLabelOcrResult? prefilled,
    FoodItem? existingFood,
    String? initialBarcode,
    String? title,
    ScanBarcodeShortcutFn? onScanBarcodeOverride,
    ReadLabelWithAiShortcutFn? onReadLabelWithAiOverride,
  }) {
    return showModalBottomSheet<CustomFoodSaveResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => NutritionLabelEditorSheet(
        prefilled: prefilled,
        existingFood: existingFood,
        initialBarcode: initialBarcode,
        title: title ??
            (existingFood != null
                ? 'Editar Alimento Personalizado'
                : (prefilled != null
                    ? 'Revisar Rótulo Escaneado'
                    : 'Novo Alimento (por 100g)')),
        onScanBarcodeOverride: onScanBarcodeOverride,
        onReadLabelWithAiOverride: onReadLabelWithAiOverride,
      ),
    );
  }

  @override
  ConsumerState<NutritionLabelEditorSheet> createState() =>
      _NutritionLabelEditorSheetState();
}

class _NutritionLabelEditorSheetState
    extends ConsumerState<NutritionLabelEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  final ImagePicker _imagePicker = ImagePicker();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _brandCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _barcodeCtrl;
  late final TextEditingController _kcalCtrl;
  late final TextEditingController _proteinCtrl;
  late final TextEditingController _carbsCtrl;
  late final TextEditingController _fatCtrl;
  late final TextEditingController _fiberCtrl;
  late final TextEditingController _servingGCtrl;
  late final TextEditingController _servingLabelCtrl;

  bool _isAssistBusy = false;
  String? _assistLoadingMessage;
  String? _assistNotice;
  bool _assistNoticeIsWarning = false;

  bool get _isEditing => widget.existingFood != null;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  @override
  void initState() {
    super.initState();
    final e = widget.existingFood;
    final p = widget.prefilled;
    _nameCtrl = TextEditingController(text: e?.name ?? p?.name ?? '');
    _brandCtrl = TextEditingController(text: e?.brand ?? p?.brand ?? '');
    _categoryCtrl = TextEditingController(
      text: e?.category ?? p?.category ?? 'Embalados',
    );
    _barcodeCtrl = TextEditingController(
      text: e?.barcode ?? widget.initialBarcode ?? p?.barcode ?? '',
    );
    _kcalCtrl = TextEditingController(
      text: e != null
          ? e.kcalPer100g.toStringAsFixed(1)
          : (p != null ? p.kcalPer100g.toStringAsFixed(1) : ''),
    );
    _proteinCtrl = TextEditingController(
      text: e != null
          ? e.proteinPer100g.toStringAsFixed(1)
          : (p != null ? p.proteinPer100g.toStringAsFixed(1) : ''),
    );
    _carbsCtrl = TextEditingController(
      text: e != null
          ? e.carbsPer100g.toStringAsFixed(1)
          : (p != null ? p.carbsPer100g.toStringAsFixed(1) : ''),
    );
    _fatCtrl = TextEditingController(
      text: e != null
          ? e.fatPer100g.toStringAsFixed(1)
          : (p != null ? p.fatPer100g.toStringAsFixed(1) : ''),
    );
    _fiberCtrl = TextEditingController(
      text: e != null
          ? e.fiberPer100g.toStringAsFixed(1)
          : (p != null ? p.fiberPer100g.toStringAsFixed(1) : '0'),
    );
    _servingGCtrl = TextEditingController(
      text: e != null
          ? e.defaultServingG.round().toString()
          : (p != null ? p.servingG.round().toString() : '100'),
    );
    _servingLabelCtrl = TextEditingController(
      text: e?.defaultServingLabel ?? p?.servingLabel ?? '',
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _brandCtrl.dispose();
    _categoryCtrl.dispose();
    _barcodeCtrl.dispose();
    _kcalCtrl.dispose();
    _proteinCtrl.dispose();
    _carbsCtrl.dispose();
    _fatCtrl.dispose();
    _fiberCtrl.dispose();
    _servingGCtrl.dispose();
    _servingLabelCtrl.dispose();
    super.dispose();
  }

  void _applyScannedFood(FoodItem food) {
    _nameCtrl.text = food.name;
    if (food.brand != null && food.brand!.trim().isNotEmpty) {
      _brandCtrl.text = food.brand!.trim();
    }
    if (food.category.trim().isNotEmpty) {
      _categoryCtrl.text = food.category.trim();
    }
    if (food.barcode != null && food.barcode!.trim().isNotEmpty) {
      _barcodeCtrl.text = food.barcode!.trim();
    }
    _kcalCtrl.text = food.kcalPer100g.toStringAsFixed(1);
    _proteinCtrl.text = food.proteinPer100g.toStringAsFixed(1);
    _carbsCtrl.text = food.carbsPer100g.toStringAsFixed(1);
    _fatCtrl.text = food.fatPer100g.toStringAsFixed(1);
    _fiberCtrl.text = food.fiberPer100g.toStringAsFixed(1);
    final safeServing =
        (food.defaultServingG.isFinite && food.defaultServingG > 0)
            ? food.defaultServingG.round()
            : 100;
    _servingGCtrl.text = safeServing.toString();
    if (food.defaultServingLabel != null &&
        food.defaultServingLabel!.trim().isNotEmpty) {
      _servingLabelCtrl.text = food.defaultServingLabel!.trim();
    }
  }

  void _applyOcrResult(
    NutritionLabelOcrResult ocr, {
    required String preservedBarcode,
  }) {
    if (ocr.name.trim().isNotEmpty) {
      _nameCtrl.text = ocr.name.trim();
    }
    if (ocr.brand != null && ocr.brand!.trim().isNotEmpty) {
      _brandCtrl.text = ocr.brand!.trim();
    }
    if (ocr.category.trim().isNotEmpty) {
      _categoryCtrl.text = ocr.category.trim();
    }
    // Preserve any barcode already present in the form; otherwise adopt OCR's.
    if (preservedBarcode.isNotEmpty) {
      _barcodeCtrl.text = preservedBarcode;
    } else if (ocr.barcode != null && ocr.barcode!.trim().isNotEmpty) {
      _barcodeCtrl.text = ocr.barcode!.trim();
    }
    _kcalCtrl.text = ocr.kcalPer100g.toStringAsFixed(1);
    _proteinCtrl.text = ocr.proteinPer100g.toStringAsFixed(1);
    _carbsCtrl.text = ocr.carbsPer100g.toStringAsFixed(1);
    _fatCtrl.text = ocr.fatPer100g.toStringAsFixed(1);
    _fiberCtrl.text = ocr.fiberPer100g.toStringAsFixed(1);
    final safeServing = (ocr.servingG.isFinite && ocr.servingG > 0)
        ? ocr.servingG.round()
        : 100;
    _servingGCtrl.text = safeServing.toString();
    if (ocr.servingLabel != null && ocr.servingLabel!.trim().isNotEmpty) {
      _servingLabelCtrl.text = ocr.servingLabel!.trim();
    }
  }

  Future<void> _runScanBarcodeShortcut() async {
    if (_isAssistBusy) return;
    await AppHaptics.selection();
    if (!mounted) return;

    setState(() {
      _isAssistBusy = true;
      _assistLoadingMessage = 'Abrindo leitor de código de barras...';
      _assistNotice = null;
      _assistNoticeIsWarning = false;
    });

    try {
      final BarcodeScanOutcome? outcome;
      if (widget.onScanBarcodeOverride != null) {
        outcome = await widget.onScanBarcodeOverride!(context);
      } else {
        if (!_isDesktop) {
          final granted =
              await PermissionService.ensureCameraPermission(context);
          if (!granted || !mounted) return;
        }
        outcome = await BarcodeScannerScreen.openForPicker(context);
      }

      if (!mounted || outcome == null) return;

      final scannedFood = outcome.food;
      if (outcome.action == BarcodeScanAction.foundFood &&
          scannedFood != null) {
        _applyScannedFood(scannedFood);
        setState(() {
          _assistNotice =
              'Produto preenchido via ${scannedFood.source.label}. Revise os dados antes de salvar.';
          _assistNoticeIsWarning = false;
        });
      } else if (outcome.action == BarcodeScanAction.notFoundBarcode &&
          (outcome.barcode?.trim().isNotEmpty ?? false)) {
        final code = outcome.barcode!.trim();
        _barcodeCtrl.text = code;
        setState(() {
          _assistNotice =
              'Código $code não encontrado. Toque em "Ler rótulo (IA)" ou preencha os macros manualmente.';
          _assistNoticeIsWarning = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _assistNotice = 'Falha ao consultar código de barras: $e';
          _assistNoticeIsWarning = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAssistBusy = false;
          _assistLoadingMessage = null;
        });
      } else {
        _isAssistBusy = false;
      }
    }
  }

  Future<ImageSource?> _pickLabelImageSource() async {
    if (_isDesktop) return ImageSource.gallery;
    return showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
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
                const SizedBox(height: 12),
                Text(
                  'Ler tabela nutricional (IA)',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                ListTile(
                  leading: const Icon(
                    Icons.photo_camera_outlined,
                    color: AppTheme.emerald,
                  ),
                  title: const Text(
                    'Fotografar rótulo (Câmera)',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
                ),
                ListTile(
                  leading: const Icon(
                    Icons.photo_library_outlined,
                    color: AppTheme.skyCarbs,
                  ),
                  title: const Text(
                    'Escolher foto da Galeria',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _runReadLabelWithAiShortcut() async {
    if (_isAssistBusy) return;
    await AppHaptics.selection();
    if (!mounted) return;

    final preservedBarcode = _barcodeCtrl.text.trim();
    setState(() {
      _isAssistBusy = true;
      _assistLoadingMessage = 'Preparando leitura do rótulo...';
      _assistNotice = null;
      _assistNoticeIsWarning = false;
    });

    try {
      final NutritionLabelOcrResult? ocr;
      if (widget.onReadLabelWithAiOverride != null) {
        setState(() {
          _assistLoadingMessage = 'Lendo tabela nutricional com IA...';
        });
        ocr = await widget.onReadLabelWithAiOverride!(
          context,
          currentBarcode: preservedBarcode.isEmpty ? null : preservedBarcode,
        );
      } else {
        final hasKey =
            await ref.read(secureStorageProvider).hasGeminiApiKey();
        if (!mounted) return;
        if (!hasKey) {
          setState(() {
            _assistNotice =
                'Configure sua GEMINI_API_KEY nas Configurações para usar a leitura de rótulo por IA.';
            _assistNoticeIsWarning = true;
          });
          return;
        }

        final source = await _pickLabelImageSource();
        if (!mounted || source == null) return;

        if (source == ImageSource.camera) {
          final granted =
              await PermissionService.ensureCameraPermission(context);
          if (!granted || !mounted) return;
        }

        final file = await _imagePicker.pickImage(
          source: source,
          imageQuality: 82,
          maxWidth: 1600,
        );
        if (!mounted || file == null) return;

        final bytes = await file.readAsBytes();
        if (!mounted) return;

        final settings = await ref.read(settingsProvider.future);
        if (!mounted) return;

        setState(() {
          _assistLoadingMessage =
              'Lendo tabela nutricional via ${settings.geminiModel}...';
        });

        ocr = await ref.read(geminiServiceProvider).parseNutritionLabelPhoto(
              imageBytes: bytes,
              mimeType: 'image/jpeg',
              model: settings.geminiModel,
              barcode: preservedBarcode.isEmpty ? null : preservedBarcode,
            );
      }

      if (!mounted || ocr == null) return;

      _applyOcrResult(ocr, preservedBarcode: preservedBarcode);
      setState(() {
        _assistNotice =
            'Tabela nutricional preenchida por IA. Revise os valores por 100g antes de salvar.';
        _assistNoticeIsWarning = false;
      });
    } on AppException catch (e) {
      if (mounted) {
        setState(() {
          _assistNotice =
              e.details != null ? '${e.message} ${e.details}' : e.message;
          _assistNoticeIsWarning = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _assistNotice = 'Não foi possível ler o rótulo: $e';
          _assistNoticeIsWarning = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAssistBusy = false;
          _assistLoadingMessage = null;
        });
      } else {
        _isAssistBusy = false;
      }
    }
  }

  double _parseNum(TextEditingController ctrl, {double fallback = 0}) {
    final parsed = double.tryParse(ctrl.text.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed < 0) return fallback;
    return parsed;
  }

  void _submit({required bool logImmediately}) {
    if (_isAssistBusy) return;
    if (!_formKey.currentState!.validate()) return;
    AppHaptics.confirm();
    final existing = widget.existingFood;
    final servingG = _parseNum(_servingGCtrl, fallback: 100).clamp(1.0, 2000.0);
    final rawBarcode = _barcodeCtrl.text.trim();
    final food = FoodItem(
      id: existing?.id ?? 'custom_${const Uuid().v4()}',
      name: _nameCtrl.text.trim(),
      brand: _brandCtrl.text.trim().isEmpty ? null : _brandCtrl.text.trim(),
      category: _categoryCtrl.text.trim().isEmpty
          ? 'Meus Alimentos'
          : _categoryCtrl.text.trim(),
      barcode: rawBarcode.isEmpty ? null : rawBarcode,
      source: FoodSource.custom,
      kcalPer100g: _parseNum(_kcalCtrl),
      proteinPer100g: _parseNum(_proteinCtrl),
      carbsPer100g: _parseNum(_carbsCtrl),
      fatPer100g: _parseNum(_fatCtrl),
      fiberPer100g: _parseNum(_fiberCtrl),
      defaultServingG: servingG,
      defaultServingLabel: _servingLabelCtrl.text.trim().isEmpty
          ? '1 porção (${servingG.round()}g)'
          : _servingLabelCtrl.text.trim(),
      aliases: existing?.aliases,
      updatedAt: DateTime.now().toUtc(),
      deletedAt: null,
      syncedAt: existing?.syncedAt,
    );
    Navigator.of(context).pop(
      CustomFoodSaveResult(food: food, logImmediately: logImmediately),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.55,
        maxChildSize: 0.96,
        builder: (context, scrollController) {
          return Form(
            key: _formKey,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outline,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.title,
                              style: TextStyle(
                                fontSize: 17.5,
                                fontWeight: FontWeight.w800,
                                color: scheme.onSurface,
                              ),
                            ),
                            Text(
                              'Todos os valores nutricionais são armazenados por 100g/100ml.',
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(context).pop(null),
                      ),
                    ],
                  ),
                ),
                // Assisted fill shortcuts: "Escanear código" & "Ler rótulo (IA)"
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const Key('label_editor_scan_barcode_button'),
                              onPressed:
                                  _isAssistBusy ? null : _runScanBarcodeShortcut,
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 9,
                                ),
                              ),
                              icon: const Icon(
                                Icons.qr_code_scanner_rounded,
                                size: 17,
                              ),
                              label: const Text(
                                'Escanear código',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const Key('label_editor_ocr_label_button'),
                              onPressed: _isAssistBusy
                                  ? null
                                  : _runReadLabelWithAiShortcut,
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                foregroundColor: AppTheme.emerald,
                                side: BorderSide(
                                  color: AppTheme.emerald.withValues(alpha: 0.45),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 9,
                                ),
                              ),
                              icon: const Icon(
                                Icons.document_scanner_outlined,
                                size: 17,
                              ),
                              label: const Text(
                                'Ler rótulo (IA)',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_isAssistBusy && _assistLoadingMessage != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          key: const Key('label_editor_assist_loading'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.emerald.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: AppTheme.emerald.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppTheme.emerald,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _assistLoadingMessage!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (!_isAssistBusy && _assistNotice != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          key: const Key('label_editor_assist_notice'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: (_assistNoticeIsWarning
                                    ? AppTheme.amber
                                    : AppTheme.emerald)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: (_assistNoticeIsWarning
                                      ? AppTheme.amber
                                      : AppTheme.emerald)
                                  .withValues(alpha: 0.38),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                _assistNoticeIsWarning
                                    ? Icons.info_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                size: 16,
                                color: _assistNoticeIsWarning
                                    ? AppTheme.amber
                                    : AppTheme.emerald,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _assistNotice!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurface,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 20),
                    children: [
                      TextFormField(
                        key: const Key('label_editor_name_field'),
                        controller: _nameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nome do Alimento *',
                          hintText: 'Ex: Iogurte YoPRO Morango',
                        ),
                        validator: (v) =>
                            (v == null || v.trim().isEmpty) ? 'Obrigatório' : null,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _brandCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Marca (opcional)',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: _categoryCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Categoria',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        key: const Key('label_editor_barcode_field'),
                        controller: _barcodeCtrl,
                        keyboardType: TextInputType.number,
                        style: AppTheme.tabular(const TextStyle()),
                        decoration: const InputDecoration(
                          labelText: 'Código de barras EAN (opcional)',
                          hintText: 'Ex: 7891000100103',
                          prefixIcon: Icon(Icons.qr_code_2_rounded, size: 19),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Valores Nutricionais por 100g / 100ml',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.emerald,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _NumField(
                              fieldKey: const Key('label_editor_kcal_field'),
                              controller: _kcalCtrl,
                              label: 'Calorias (kcal) *',
                              required: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _NumField(
                              fieldKey: const Key('label_editor_protein_field'),
                              controller: _proteinCtrl,
                              label: 'Proteínas (g) *',
                              required: true,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _NumField(
                              fieldKey: const Key('label_editor_carbs_field'),
                              controller: _carbsCtrl,
                              label: 'Carboidratos (g) *',
                              required: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _NumField(
                              fieldKey: const Key('label_editor_fat_field'),
                              controller: _fatCtrl,
                              label: 'Gorduras (g) *',
                              required: true,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _NumField(
                              controller: _fiberCtrl,
                              label: 'Fibras (g)',
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _NumField(
                              controller: _servingGCtrl,
                              label: 'Porção padrão (g)',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        controller: _servingLabelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Descrição da porção (opcional)',
                          hintText: 'Ex: 1 pote (160g) ou 1 scoop (30g)',
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    border: Border(top: BorderSide(color: scheme.outline)),
                  ),
                  child: _isEditing
                      ? SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _isAssistBusy
                                ? null
                                : () => _submit(logImmediately: false),
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('Salvar Alterações'),
                          ),
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: _isAssistBusy
                                    ? null
                                    : () => _submit(logImmediately: false),
                                child: const Text('Apenas Salvar'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: FilledButton.icon(
                                onPressed: _isAssistBusy
                                    ? null
                                    : () => _submit(logImmediately: true),
                                icon: const Icon(Icons.add_task_rounded),
                                label: const Text('Salvar e Registrar'),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _NumField extends StatelessWidget {
  final Key? fieldKey;
  final TextEditingController controller;
  final String label;
  final bool required;

  const _NumField({
    this.fieldKey,
    required this.controller,
    required this.label,
    this.required = false,
  });

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: fieldKey,
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      style: AppTheme.tabular(const TextStyle(fontWeight: FontWeight.w600)),
      decoration: InputDecoration(labelText: label),
      validator: (v) {
        final txt = (v ?? '').trim().replaceAll(',', '.');
        if (txt.isEmpty) return required ? 'Obrigatório' : null;
        final parsed = double.tryParse(txt);
        if (parsed == null || parsed < 0) return 'Inválido';
        return null;
      },
    );
  }
}
