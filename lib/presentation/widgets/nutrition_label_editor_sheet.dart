import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';

class CustomFoodSaveResult {
  final FoodItem food;
  final bool logImmediately;

  const CustomFoodSaveResult({
    required this.food,
    required this.logImmediately,
  });
}

/// Editable nutrition facts modal (per 100g) populated either via Gemini Label
/// OCR or manually via "+ Novo Alimento". Saves to local SQLite & GitHub sync.
class NutritionLabelEditorSheet extends StatefulWidget {
  final NutritionLabelOcrResult? prefilled;
  final FoodItem? existingFood;
  final String? initialBarcode;
  final String title;

  const NutritionLabelEditorSheet({
    super.key,
    this.prefilled,
    this.existingFood,
    this.initialBarcode,
    this.title = 'Cadastrar Alimento (por 100g)',
  });

  static Future<CustomFoodSaveResult?> show(
    BuildContext context, {
    NutritionLabelOcrResult? prefilled,
    FoodItem? existingFood,
    String? initialBarcode,
    String? title,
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
      ),
    );
  }

  @override
  State<NutritionLabelEditorSheet> createState() =>
      _NutritionLabelEditorSheetState();
}

class _NutritionLabelEditorSheetState extends State<NutritionLabelEditorSheet> {
  final _formKey = GlobalKey<FormState>();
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

  bool get _isEditing => widget.existingFood != null;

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
      text: e?.barcode ?? widget.initialBarcode ?? '',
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

  double _parseNum(TextEditingController ctrl, {double fallback = 0}) {
    final parsed = double.tryParse(ctrl.text.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed < 0) return fallback;
    return parsed;
  }

  void _submit({required bool logImmediately}) {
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
        initialChildSize: 0.86,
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
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
                    children: [
                      TextFormField(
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
                              controller: _kcalCtrl,
                              label: 'Calorias (kcal) *',
                              required: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _NumField(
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
                              controller: _carbsCtrl,
                              label: 'Carboidratos (g) *',
                              required: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _NumField(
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
                            onPressed: () => _submit(logImmediately: false),
                            icon: const Icon(Icons.check_rounded),
                            label: const Text('Salvar Alterações'),
                          ),
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => _submit(logImmediately: false),
                                child: const Text('Apenas Salvar'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: FilledButton.icon(
                                onPressed: () => _submit(logImmediately: true),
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
  final TextEditingController controller;
  final String label;
  final bool required;

  const _NumField({
    required this.controller,
    required this.label,
    this.required = false,
  });

  @override
  Widget build(BuildContext context) {
    return TextFormField(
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
