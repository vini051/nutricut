import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';

class RecordedAudioPayload {
  final Uint8List bytes;
  final String mimeType;
  final Duration duration;
  final PendingAiTargetMode targetMode;

  const RecordedAudioPayload({
    required this.bytes,
    required this.mimeType,
    required this.duration,
    this.targetMode = PendingAiTargetMode.meal,
  });
}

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
  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Amplitude>? _ampSub;
  Timer? _timer;

  late PendingAiTargetMode _mode;
  bool _isRecording = false;
  bool _isFinalizing = false;
  String? _error;
  String? _filePath;
  Duration _elapsed = Duration.zero;
  final List<double> _waveform = List<double>.filled(28, 0.12, growable: true);

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _startRecording();
  }

  Future<void> _startRecording() async {
    try {
      final hasPermission = await _recorder.hasPermission();
      if (!mounted) return;
      if (!hasPermission) {
        setState(() {
          _error = 'Permissão de microfone negada.';
        });
        return;
      }

      final tempDir = await getTemporaryDirectory();
      if (!mounted) return;
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final path = p.join(tempDir.path, 'nutricut_voice_$timestamp.m4a');

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 96000,
          sampleRate: 24000,
          numChannels: 1,
        ),
        path: path,
      );

      if (!mounted) {
        try {
          await _recorder.stop();
          final f = File(path);
          if (await f.exists()) await f.delete();
        } catch (_) {}
        return;
      }

      _filePath = path;
      await AppHaptics.medium();
      if (!mounted) return;

      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 80))
          .listen((amp) {
        if (!mounted) return;
        // Convert dBFS (-55..0) into normalized bar height (0.12..1.0)
        final current = amp.current.isFinite ? amp.current : -55.0;
        final normalized = ((current + 55) / 55).clamp(0.12, 1.0);
        setState(() {
          _waveform.removeAt(0);
          _waveform.add(normalized);
        });
      });

      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          _elapsed += const Duration(seconds: 1);
        });
        // Guard against overly long recordings (> 90s)
        if (_elapsed.inSeconds >= 90) {
          _finishAndReturn();
        }
      });

      if (mounted) {
        setState(() => _isRecording = true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Não foi possível iniciar o gravador de áudio: $e';
        });
      }
    }
  }

  Future<void> _cancelRecording() async {
    _timer?.cancel();
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      if (_isRecording) {
        await _recorder.stop();
      }
      if (_filePath != null) {
        final f = File(_filePath!);
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
    _isRecording = false;
    await AppHaptics.light();
    if (mounted) Navigator.of(context).pop(null);
  }

  Future<void> _finishAndReturn() async {
    if (_isFinalizing || !_isRecording) return;
    setState(() => _isFinalizing = true);
    _timer?.cancel();
    await _ampSub?.cancel();
    _ampSub = null;

    try {
      final path = await _recorder.stop();
      _isRecording = false;
      await AppHaptics.confirm();
      final effectivePath = path ?? _filePath;
      if (effectivePath == null) {
        if (mounted) Navigator.of(context).pop(null);
        return;
      }

      final file = File(effectivePath);
      if (!await file.exists()) {
        if (mounted) Navigator.of(context).pop(null);
        return;
      }

      final bytes = await file.readAsBytes();
      // Clean temporary recording right after reading into memory
      try {
        await file.delete();
      } catch (_) {}

      if (mounted) {
        Navigator.of(context).pop(
          RecordedAudioPayload(
            bytes: bytes,
            mimeType: 'audio/mp4',
            duration: _elapsed,
            targetMode: _mode,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isFinalizing = false;
          _error = 'Erro ao finalizar áudio: $e';
        });
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    _ampSub = null;
    if (_isRecording) {
      unawaited(_recorder.stop().catchError((_) => null));
    }
    _recorder.dispose();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isRecipe = _mode == PendingAiTargetMode.recipe;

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
                onSelectionChanged: _isFinalizing
                    ? null
                    : (sel) {
                        AppHaptics.selection();
                        setState(() => _mode = sel.first);
                      },
              ),
              const SizedBox(height: 16),
            ] else
              const SizedBox(height: 4),
            if (_error != null) ...[
              const Icon(Icons.mic_off_rounded, color: AppTheme.coral, size: 42),
              const SizedBox(height: 12),
              Text(
                _error!,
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
                  children: _waveform.map((amp) {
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
                _formatDuration(_elapsed),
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
                      onPressed: _isFinalizing ? null : _cancelRecording,
                      icon: const Icon(Icons.close_rounded),
                      label: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: (_isFinalizing || !_isRecording)
                          ? null
                          : _finishAndReturn,
                      icon: _isFinalizing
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
                        _isFinalizing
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
