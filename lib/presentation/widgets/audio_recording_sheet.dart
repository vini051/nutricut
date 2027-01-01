import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/presentation/utils/voice_recorder_controller.dart';

export 'package:nutricut/presentation/utils/voice_recorder_controller.dart'
    show RecordedAudioPayload;

/// Interactive audio recording bottom sheet with real-time microphone waveform,
/// tabular elapsed timer, haptic cues, optional `Refeição | Receita` mode
/// selector (defaulting to `Refeição`), and instant send to Gemini.
class AudioRecordingSheet extends StatefulWidget {
  final PendingAiTargetMode initialMode;
  final bool showModeSelector;

  const AudioRecordingSheet({
    super.key,
    this.initialMode = PendingAiTargetMode.meal,
    this.showModeSelector = true,
  });

  static Future<RecordedAudioPayload?> show(
    BuildContext context, {
    PendingAiTargetMode initialMode = PendingAiTargetMode.meal,
    bool showModeSelector = true,
  }) {
    return showModalBottomSheet<RecordedAudioPayload>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (_) => AudioRecordingSheet(
        initialMode: initialMode,
        showModeSelector: showModeSelector,
      ),
    );
  }

  @override
  State<AudioRecordingSheet> createState() => _AudioRecordingSheetState();
}

class _AudioRecordingSheetState extends State<AudioRecordingSheet> {
  late final VoiceRecorderController _controller;
  late PendingAiTargetMode _mode;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _controller = VoiceRecorderController(
      onMaxDurationReached: _finishAndReturn,
    )..addListener(_onRecorderUpdate);
    _controller.start();
  }

  void _onRecorderUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _cancelRecording() async {
    await _controller.cancel();
    if (mounted) Navigator.of(context).pop(null);
  }

  Future<void> _finishAndReturn() async {
    final payload = await _controller.stopAndReadPayload(targetMode: _mode);
    if (mounted) Navigator.of(context).pop(payload);
  }

  @override
  void dispose() {
    _controller.removeListener(_onRecorderUpdate);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isRecipe = _mode == PendingAiTargetMode.recipe;
    final isRecording = _controller.isRecording;
    final isFinalizing = _controller.isFinalizing;
    final error = _controller.error;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outline,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            const SizedBox(height: 14),
            if (widget.showModeSelector) ...[
              SegmentedButton<PendingAiTargetMode>(
                key: const Key('audio_mode_segmented_selector'),
                segments: const [
                  ButtonSegment(
                    value: PendingAiTargetMode.meal,
                    icon: Icon(Icons.restaurant_rounded, size: 17),
                    label: Text('Refeição'),
                  ),
                  ButtonSegment(
                    value: PendingAiTargetMode.recipe,
                    icon: Icon(Icons.menu_book_rounded, size: 17),
                    label: Text('Receita'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: isFinalizing
                    ? null
                    : (sel) {
                        AppHaptics.selection();
                        setState(() => _mode = sel.first);
                      },
              ),
              const SizedBox(height: 16),
            ] else
              const SizedBox(height: 4),
            if (error != null) ...[
              const Icon(Icons.mic_off_rounded, color: AppTheme.coral, size: 42),
              const SizedBox(height: 12),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurface, fontSize: 14),
              ),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(null),
                child: const Text('Fechar'),
              ),
            ] else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: isRecipe ? AppTheme.violetFiber : AppTheme.coral,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isRecipe
                        ? 'Ouvindo sua receita...'
                        : 'Ouvindo sua refeição...',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                isRecipe
                    ? 'Dite o nome da receita, os ingredientes totais da panela e o preparo'
                    : 'Dite os alimentos e porções consumidas na refeição',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),

              // Real-time audio waveform visualizer
              SizedBox(
                height: 68,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: _controller.waveform.map((amp) {
                    final barColor =
                        isRecipe ? AppTheme.violetFiber : AppTheme.emerald;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 75),
                      width: 5,
                      height: (amp * 60).clamp(8.0, 62.0),
                      margin: const EdgeInsets.symmetric(horizontal: 2.2),
                      decoration: BoxDecoration(
                        color: barColor.withValues(
                          alpha: 0.45 + (amp * 0.55),
                        ),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    );
                  }).toList(),
                ),
              ),

              const SizedBox(height: 14),
              Text(
                VoiceRecorderController.formatDuration(_controller.elapsed),
                style: AppTheme.tabular(
                  TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 24),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: isFinalizing ? null : _cancelRecording,
                      icon: const Icon(Icons.close_rounded),
                      label: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: (isFinalizing || !isRecording)
                          ? null
                          : _finishAndReturn,
                      icon: isFinalizing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.auto_awesome_rounded),
                      label: Text(
                        isFinalizing
                            ? 'Preparando...'
                            : (isRecipe
                                ? 'Montar Receita com IA'
                                : 'Enviar para IA'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
