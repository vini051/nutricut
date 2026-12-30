import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/widgets/ai_debug_logs_sheet.dart';

/// Complete Settings & Initial Setup screen:
/// 1. Theme selector (Dark default / Light / System)
/// 2. Nutritional Goals (kcal default 2180, P 30% / C 45% / G 25% with live gram math)
/// 3. Gemini AI Credentials (FlutterSecureStorage + editable 3.5 model chips + "Testar Conexão" + local debug log inspector)
/// 4. Decentralized GitHub Sync (Owner, Repo, Branch in SQLite + PAT in FlutterSecureStorage + "Testar e Sincronizar Agora")
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _kcalCtrl = TextEditingController();
  final _geminiKeyCtrl = TextEditingController();
  final _geminiModelCtrl = TextEditingController();
  final _ghOwnerCtrl = TextEditingController();
  final _ghRepoCtrl = TextEditingController();
  final _ghBranchCtrl = TextEditingController();
  final _ghPatCtrl = TextEditingController();

  int _proteinPct = AppConstants.defaultProteinPct;
  int _carbsPct = AppConstants.defaultCarbsPct;
  int _fatPct = AppConstants.defaultFatPct;
  ThemeMode _themeMode = ThemeMode.dark;

  bool _obscureGeminiKey = true;
  bool _obscureGithubPat = true;
  bool _loaded = false;
  bool _testingGemini = false;
  bool _testingGithub = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  Future<void> _loadInitial() async {
    // Always read directly from authoritative SQLite persistence so owner, repo,
    // branch, and geminiModel are guaranteed to restore accurately on reopen.
    final settings = await ref.read(settingsRepositoryProvider).loadSettings();
    final storage = ref.read(secureStorageProvider);
    final geminiKey = await storage.getGeminiApiKey();
    final githubPat = await storage.getGithubPat();

    if (!mounted) return;
    setState(() {
      _kcalCtrl.text = settings.dailyKcalGoal.toString();
      _proteinPct = settings.proteinPct;
      _carbsPct = settings.carbsPct;
      _fatPct = settings.fatPct;
      _themeMode = settings.themeMode;
      _geminiModelCtrl.text = settings.geminiModel.trim().isEmpty
          ? AppConstants.defaultGeminiModel
          : settings.geminiModel;
      _geminiKeyCtrl.text = geminiKey ?? '';
      _ghOwnerCtrl.text = settings.githubOwner;
      _ghRepoCtrl.text = settings.githubRepo;
      _ghBranchCtrl.text = settings.githubBranch.trim().isEmpty
          ? AppConstants.defaultGithubBranch
          : settings.githubBranch;
      _ghPatCtrl.text = githubPat ?? '';
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _kcalCtrl.dispose();
    _geminiKeyCtrl.dispose();
    _geminiModelCtrl.dispose();
    _ghOwnerCtrl.dispose();
    _ghRepoCtrl.dispose();
    _ghBranchCtrl.dispose();
    _ghPatCtrl.dispose();
    super.dispose();
  }

  int get _parsedKcal =>
      int.tryParse(_kcalCtrl.text.trim())?.clamp(800, 10000) ??
      AppConstants.defaultDailyKcal;

  int get _macroSum => _proteinPct + _carbsPct + _fatPct;

  double get _proteinGrams => (_parsedKcal * (_proteinPct / 100.0)) / 4.0;
  double get _carbsGrams => (_parsedKcal * (_carbsPct / 100.0)) / 4.0;
  double get _fatGrams => (_parsedKcal * (_fatPct / 100.0)) / 9.0;

  String get _effectiveGeminiModel => _geminiModelCtrl.text.trim().isEmpty
      ? AppConstants.defaultGeminiModel
      : _geminiModelCtrl.text.trim();

  String get _effectiveBranch => _ghBranchCtrl.text.trim().isEmpty
      ? AppConstants.defaultGithubBranch
      : _ghBranchCtrl.text.trim();

  void _updateMacroPct({int? protein, int? carbs, int? fat}) {
    setState(() {
      if (protein != null) {
        _proteinPct = protein.clamp(10, 60);
        final remaining = 100 - _proteinPct;
        if (_carbsPct + _fatPct != remaining) {
          _carbsPct = (remaining - _fatPct).clamp(5, remaining - 5);
          _fatPct = remaining - _carbsPct;
        }
      } else if (carbs != null) {
        _carbsPct = carbs.clamp(5, 75);
        final remaining = 100 - _carbsPct;
        _fatPct = (remaining - _proteinPct).clamp(10, 60);
        _proteinPct = 100 - _carbsPct - _fatPct;
      } else if (fat != null) {
        _fatPct = fat.clamp(10, 60);
        final remaining = 100 - _fatPct;
        _carbsPct = (remaining - _proteinPct).clamp(5, 75);
        _proteinPct = 100 - _fatPct - _carbsPct;
      }
    });
  }

  Future<bool> _persistAll({
    bool showFeedback = true,
    bool triggerBackgroundSync = true,
  }) async {
    if (_macroSum != 100) {
      AppSnackBar.showError(
        context,
        'A soma dos macronutrientes deve ser exatamente 100%.',
      );
      return false;
    }

    setState(() => _saving = true);
    try {
      // 1. Always persist non-secret fields (owner, repo, branch, geminiModel,
      // goals, theme) into local SQLite FIRST so they are never lost even if
      // secure storage or network fails afterwards.
      final current =
          ref.read(settingsProvider).value ??
          await ref.read(settingsRepositoryProvider).loadSettings();
      final updated = current.copyWith(
        dailyKcalGoal: _parsedKcal,
        proteinPct: _proteinPct,
        carbsPct: _carbsPct,
        fatPct: _fatPct,
        themeMode: _themeMode,
        geminiModel: _effectiveGeminiModel,
        githubOwner: _ghOwnerCtrl.text.trim(),
        githubRepo: _ghRepoCtrl.text.trim(),
        githubBranch: _effectiveBranch,
        onboardingDismissed: true,
      );

      await ref
          .read(settingsProvider.notifier)
          .updateSettings(updated, triggerSync: false);

      // 2. Persist sensitive credentials into hardware-backed FlutterSecureStorage.
      final storage = ref.read(secureStorageProvider);
      await storage.saveGeminiApiKey(_geminiKeyCtrl.text);
      await storage.saveGithubPat(_ghPatCtrl.text);
      await ref.read(credentialsPresenceProvider.notifier).refresh();

      // 3. Trigger async GitHub push only when requested (avoid racing with
      // explicit "Testar e Sincronizar Agora").
      if (triggerBackgroundSync) {
        await ref.read(syncControllerProvider.notifier).triggerBackgroundPush();
      }

      await AppHaptics.confirm();

      if (mounted && showFeedback) {
        AppSnackBar.show(context, 'Configurações salvas');
      }
      return true;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testGeminiConnection() async {
    final key = _geminiKeyCtrl.text.trim();
    if (key.isEmpty) {
      AppSnackBar.showWarning(
        context,
        'Informe sua GEMINI_API_KEY primeiro.',
      );
      return;
    }
    setState(() => _testingGemini = true);
    try {
      // Persist current model & credentials before testing so user selections survive
      await _persistAll(showFeedback: false, triggerBackgroundSync: false);
      final msg = await ref.read(geminiServiceProvider).testConnection(
            apiKeyOverride: key,
            model: _effectiveGeminiModel,
          );
      await AppHaptics.confirm();
      if (mounted) {
        AppSnackBar.showSuccess(context, msg);
      }
    } catch (e) {
      if (mounted) {
        AppSnackBar.showError(context, e.toString());
      }
    } finally {
      if (mounted) setState(() => _testingGemini = false);
    }
  }

  Future<void> _testAndSyncGithub() async {
    // Persist owner, repo, branch, geminiModel & PAT locally BEFORE syncing,
    // without launching a competing background push.
    final saved = await _persistAll(
      showFeedback: false,
      triggerBackgroundSync: false,
    );
    if (!saved || !mounted) return;

    setState(() => _testingGithub = true);
    try {
      final report =
          await ref.read(syncControllerProvider.notifier).testAndSyncNow(
                owner: _ghOwnerCtrl.text.trim(),
                repo: _ghRepoCtrl.text.trim(),
                branch: _effectiveBranch,
                patOverride: _ghPatCtrl.text.trim(),
              );
      await AppHaptics.confirm();
      if (mounted) {
        AppSnackBar.showSuccess(context, 'GitHub OK! ${report.summary}');
      }
    } catch (e) {
      if (mounted) {
        AppSnackBar.showError(context, e.toString());
      }
    } finally {
      if (mounted) setState(() => _testingGithub = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final syncState = ref.watch(syncControllerProvider);
    final debugLogStore = ref.watch(geminiDebugLogStoreProvider);
    final appVersion = ref.watch(appVersionProvider).value;

    if (!_loaded) {
      return Scaffold(
        appBar: AppBar(title: const Text('Configurações')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Configurações & Setup'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: FilledButton(
              onPressed: _saving ? null : () => _persistAll(),
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Salvar'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
        children: [
          // 1. APPEARANCE
          const _SectionTitle(
            icon: Icons.palette_outlined,
            title: 'Aparência',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: Icon(Icons.dark_mode_outlined),
                    label: Text('Escuro'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: Icon(Icons.light_mode_outlined),
                    label: Text('Claro'),
                  ),
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: Icon(Icons.brightness_auto_outlined),
                    label: Text('Sistema'),
                  ),
                ],
                selected: {_themeMode},
                onSelectionChanged: (sel) {
                  setState(() => _themeMode = sel.first);
                  ref.read(settingsProvider.notifier).setThemeMode(sel.first);
                },
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 2. NUTRITIONAL GOALS
          const _SectionTitle(
            icon: Icons.track_changes_rounded,
            title: 'Metas Nutricionais (Cutting)',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _kcalCtrl,
                    keyboardType: TextInputType.number,
                    style: AppTheme.tabular(
                      const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Meta Calórica Diária',
                      suffixText: 'kcal',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 16),

                  // Macro summary pills
                  Row(
                    children: [
                      Expanded(
                        child: _GoalSummaryChip(
                          label: 'Proteína',
                          pct: '$_proteinPct%',
                          grams: '${_proteinGrams.round()}g',
                          color: AppTheme.emerald,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _GoalSummaryChip(
                          label: 'Carbos',
                          pct: '$_carbsPct%',
                          grams: '${_carbsGrams.round()}g',
                          color: AppTheme.skyCarbs,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _GoalSummaryChip(
                          label: 'Gorduras',
                          pct: '$_fatPct%',
                          grams: '${_fatGrams.round()}g',
                          color: AppTheme.amber,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  _MacroSliderRow(
                    label: 'Proteína',
                    pct: _proteinPct,
                    grams: _proteinGrams,
                    min: 15,
                    max: 50,
                    color: AppTheme.emerald,
                    onChanged: (v) => _updateMacroPct(protein: v.round()),
                  ),
                  _MacroSliderRow(
                    label: 'Carboidratos',
                    pct: _carbsPct,
                    grams: _carbsGrams,
                    min: 10,
                    max: 65,
                    color: AppTheme.skyCarbs,
                    onChanged: (v) => _updateMacroPct(carbs: v.round()),
                  ),
                  _MacroSliderRow(
                    label: 'Gorduras',
                    pct: _fatPct,
                    grams: _fatGrams,
                    min: 15,
                    max: 45,
                    color: AppTheme.amber,
                    onChanged: (v) => _updateMacroPct(fat: v.round()),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {
                        setState(() {
                          _kcalCtrl.text =
                              AppConstants.defaultDailyKcal.toString();
                          _proteinPct = AppConstants.defaultProteinPct;
                          _carbsPct = AppConstants.defaultCarbsPct;
                          _fatPct = AppConstants.defaultFatPct;
                        });
                      },
                      child: const Text('Restaurar padrão cutting (2180 kcal • 30/45/25%)'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 3. GEMINI AI CREDENTIALS
          const _SectionTitle(
            icon: Icons.auto_awesome_rounded,
            title: 'Inteligência Artificial (Google Gemini)',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_user_outlined,
                        size: 15,
                        color: AppTheme.emerald,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Chave criptografada no Android Keystore (AES-GCM/RSA).',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('settings_gemini_key_field'),
                    controller: _geminiKeyCtrl,
                    obscureText: _obscureGeminiKey,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'GEMINI_API_KEY',
                      hintText: 'AIza...',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureGeminiKey
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        onPressed: () => setState(
                          () => _obscureGeminiKey = !_obscureGeminiKey,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('settings_gemini_model_field'),
                    controller: _geminiModelCtrl,
                    autocorrect: false,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Modelo Gemini (editável)',
                      hintText: AppConstants.defaultGeminiModel,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: AppConstants.suggestedGeminiModels.map((m) {
                      final selected = _geminiModelCtrl.text.trim() == m;
                      return ChoiceChip(
                        selected: selected,
                        label: Text(m, style: const TextStyle(fontSize: 12)),
                        onSelected: (_) {
                          AppHaptics.selection();
                          setState(() => _geminiModelCtrl.text = m);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _testingGemini ? null : _testGeminiConnection,
                      icon: _testingGemini
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bolt_rounded),
                      label: Text(
                        _testingGemini ? 'Testando conexão...' : 'Testar Conexão',
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  ListenableBuilder(
                    listenable: debugLogStore,
                    builder: (context, _) {
                      final count = debugLogStore.length;
                      return Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: scheme.onSurfaceVariant,
                          ),
                          onPressed: () => AiDebugLogsSheet.show(
                            context,
                            store: debugLogStore,
                          ),
                          icon: const Icon(Icons.terminal_rounded, size: 15),
                          label: Text(
                            count > 0
                                ? 'Ver últimos logs da IA ($count)'
                                : 'Ver últimos logs da IA',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 4. DECENTRALIZED GITHUB SYNC
          const _SectionTitle(
            icon: Icons.hub_outlined,
            title: 'Sincronização Descentralizada (GitHub)',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Estrutura particionada estilo Obsidian:\n• /logs/YYYY-MM.json  • /data/custom_foods.json  • /data/settings.json',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('settings_gh_owner_field'),
                          controller: _ghOwnerCtrl,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Owner / Usuário',
                            hintText: 'seu-usuario',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          key: const Key('settings_gh_repo_field'),
                          controller: _ghRepoCtrl,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Repositório Privado',
                            hintText: 'nutricut-data',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('settings_gh_branch_field'),
                    controller: _ghBranchCtrl,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Branch',
                      hintText: 'main',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('settings_gh_pat_field'),
                    controller: _ghPatCtrl,
                    obscureText: _obscureGithubPat,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'Personal Access Token (GITHUB_PAT)',
                      hintText: 'github_pat_... (Contents: Read & Write)',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureGithubPat
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        onPressed: () => setState(
                          () => _obscureGithubPat = !_obscureGithubPat,
                        ),
                      ),
                    ),
                  ),
                  if (syncState.lastSyncedAt != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Última sincronização: ${DateFormat("dd/MM/yyyy 'às' HH:mm").format(syncState.lastSyncedAt!.toLocal())}',
                      style: AppTheme.tabular(
                        TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.emerald,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: _testingGithub ? null : _testAndSyncGithub,
                      icon: _testingGithub
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cloud_sync_rounded),
                      label: Text(
                        _testingGithub
                            ? 'Sincronizando repositório...'
                            : 'Testar e Sincronizar Agora',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // 5. APP VERSION FOOTER (Single source of truth via PackageInfo)
          if (appVersion != null && appVersion.isNotEmpty) ...[
            const SizedBox(height: 24),
            Center(
              child: Text(
                '${AppConstants.appName} $appVersion',
                key: const Key('settings_app_version_text'),
                style: AppTheme.tabular(
                  TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;

  const _SectionTitle({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Row(
        children: [
          Icon(icon, size: 17, color: AppTheme.emerald),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.1,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _GoalSummaryChip extends StatelessWidget {
  final String label;
  final String pct;
  final String grams;
  final Color color;

  const _GoalSummaryChip({
    required this.label,
    required this.pct,
    required this.grams,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            grams,
            style: AppTheme.tabular(
              TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          Text(
            pct,
            style: AppTheme.tabular(
              TextStyle(
                fontSize: 11,
                color: color.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MacroSliderRow extends StatelessWidget {
  final String label;
  final int pct;
  final double grams;
  final double min;
  final double max;
  final Color color;
  final ValueChanged<double> onChanged;

  const _MacroSliderRow({
    required this.label,
    required this.pct,
    required this.grams,
    required this.min,
    required this.max,
    required this.color,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Row(
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const Spacer(),
            Text(
              '$pct% (${grams.round()}g)',
              style: AppTheme.tabular(
                TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: color,
            thumbColor: color,
            overlayColor: color.withValues(alpha: 0.16),
          ),
          child: Slider(
            value: pct.toDouble().clamp(min, max),
            min: min,
            max: max,
            divisions: (max - min).round(),
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
