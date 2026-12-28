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
  final String? initialBarcode;
  final String title;

  const NutritionLabelEditorSheet({
    super.key,
    this.prefilled,
    this.initialBarcode,
    this.title = 'Cadastrar Alimento (por 100g)',
  });

  static Future<CustomFoodSaveResult?> show(
    BuildContext context, {
    NutritionLabelOcrResult? prefilled,
    String? initialBarcode,
    String? title,
  }) {
    return showModalBottomSheet<CustomFoodSaveResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => NutritionLabelEditorSheet(
        prefilled: prefilled,
        initialBarcode: initialBarcode,
        title: title ??
            (prefilled != null
                ? 'Revisar Rótulo Escaneado'
                : 'Novo Alimento (por 100g)'),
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
  late final TextEditingController _kcalCtrl;
  late final TextEditingController _proteinCtrl;
  late final TextEditingController _carbsCtrl;
  late final TextEditingController _fatCtrl;
  late final TextEditingController _fiberCtrl;
  late final TextEditingController _servingGCtrl;
  late final TextEditingController _servingLabelCtrl;

  @override
  void initState() {
    super.initState();
    final p = widget.prefilled;
    _nameCtrl = TextEditingController(text: p?.name ?? '');
    _brandCtrl = TextEditingController(text: p?.brand ?? '');
    _categoryCtrl = TextEditingController(text: p?.category ?? 'Embalados');
    _kcalCtrl = TextEditingController(
      text: p != null ? p.kcalPer100g.toStringAsFixed(1) : '',
    );
    _proteinCtrl = TextEditingController(
      text: p != null ? p.proteinPer100g.toStringAsFixed(1) : '',
    );
    _carbsCtrl = TextEditingController(
      text: p != null ? p.carbsPer100g.toStringAsFixed(1) : '',
    );
    _fatCtrl = TextEditingController(
      text: p != null ? p.fatPer100g.toStringAsFixed(1) : '',
    );
    _fiberCtrl = TextEditingController(
      text: p != null ? p.fiberPer100g.toStringAsFixed(1) : '0',
    );
    _servingGCtrl = TextEditingController(
      text: p != null ? p.servingG.round().toString() : '100',
    );
    _servingLabelCtrl = TextEditingController(text: p?.servingLabel ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _brandCtrl.dispose();
    _categoryCtrl.dispose();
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
    return double.tryParse(ctrl.text.trim().replaceAll(',', '.')) ?? fallback;
  }

  void _submit({required bool logImmediately}) {
    if (!_formKey.currentState!.validate()) return;
    AppHaptics.confirm();
    final servingG = _parseNum(_servingGCtrl, fallback: 100).clamp(1.0, 2000.0);
    final food = FoodItem(
      id: 'custom_${const Uuid().v4()}',
      name: _nameCtrl.text.trim(),
      brand: _brandCtrl.text.trim().isEmpty ? null : _brandCtrl.text.trim(),
      category: _categoryCtrl.text.trim().isEmpty
          ? 'Meus Alimentos'
          : _categoryCtrl.text.trim(),
      barcode: widget.initialBarcode,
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
      updatedAt: DateTime.now().toUtc(),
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
                  child: Row(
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
