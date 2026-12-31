import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';

/// Immutable audio payload captured by [VoiceRecorderController].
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

/// Shared AAC-LC voice recording controller reused across [AudioRecordingSheet]
/// and [PlatePhotoContextSheet] (single source of truth for recorder config,
/// permission check, elapsed timer, amplitude waveform, temp file cleanup, and
/// safe lifecycle disposal).
class VoiceRecorderController extends ChangeNotifier {
  static const int defaultMaxDurationSeconds = 90;

  final AudioRecorder _recorder;
  final int maxDurationSeconds;
  final String filePrefix;
  final VoidCallback? onMaxDurationReached;

  StreamSubscription<Amplitude>? _ampSub;
  Timer? _timer;
  bool _disposed = false;

  bool _isRecording = false;
  bool _isFinalizing = false;
  String? _error;
  String? _filePath;
  Duration _elapsed = Duration.zero;
  final List<double> _waveform = List<double>.filled(28, 0.12, growable: true);

  VoiceRecorderController({
    AudioRecorder? recorder,
    this.maxDurationSeconds = defaultMaxDurationSeconds,
    this.filePrefix = 'nutricut_voice',
    this.onMaxDurationReached,
  }) : _recorder = recorder ?? AudioRecorder();

  bool get isRecording => _isRecording;
  bool get isFinalizing => _isFinalizing;
  String? get error => _error;
  Duration get elapsed => _elapsed;
  List<double> get waveform => List.unmodifiable(_waveform);

  static String formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<bool> start() async {
    if (_disposed || _isRecording || _isFinalizing) return false;
    _error = null;
    _elapsed = Duration.zero;
    _safeNotify();

    try {
      final hasPermission = await _recorder.hasPermission();
      if (_disposed) return false;
      if (!hasPermission) {
        _error = 'Permissão de microfone negada.';
        _safeNotify();
        return false;
      }

      final tempDir = await getTemporaryDirectory();
      if (_disposed) return false;
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final path = p.join(tempDir.path, '${filePrefix}_$timestamp.m4a');

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 96000,
          sampleRate: 24000,
          numChannels: 1,
        ),
        path: path,
      );

      if (_disposed) {
        await _cleanupAbandonedRecording(path);
        return false;
      }

      _filePath = path;
      await AppHaptics.medium();
      if (_disposed) {
        await _cleanupAbandonedRecording(path);
        return false;
      }

      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 80))
          .listen((amp) {
        if (_disposed) return;
        final current = amp.current.isFinite ? amp.current : -55.0;
        final normalized = ((current + 55) / 55).clamp(0.12, 1.0);
        _waveform.removeAt(0);
        _waveform.add(normalized);
        _safeNotify();
      });

      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_disposed) return;
        _elapsed += const Duration(seconds: 1);
        _safeNotify();
        if (_elapsed.inSeconds >= maxDurationSeconds) {
          onMaxDurationReached?.call();
        }
      });

      _isRecording = true;
      _safeNotify();
      return true;
    } catch (e) {
      if (!_disposed) {
        _error = 'Não foi possível iniciar o gravador de áudio: $e';
        _safeNotify();
      }
      return false;
    }
  }

  Future<void> cancel() async {
    _timer?.cancel();
    _timer = null;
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
    _filePath = null;
    _isRecording = false;
    _isFinalizing = false;
    _elapsed = Duration.zero;
    await AppHaptics.light();
    _safeNotify();
  }

  Future<RecordedAudioPayload?> stopAndReadPayload({
    PendingAiTargetMode targetMode = PendingAiTargetMode.meal,
  }) async {
    if (_disposed || _isFinalizing || !_isRecording) return null;
    _isFinalizing = true;
    _safeNotify();

    _timer?.cancel();
    _timer = null;
    await _ampSub?.cancel();
    _ampSub = null;

    try {
      final path = await _recorder.stop();
      _isRecording = false;
      await AppHaptics.confirm();
      final effectivePath = path ?? _filePath;
      _filePath = null;
      if (effectivePath == null) {
        _isFinalizing = false;
        _safeNotify();
        return null;
      }

      final file = File(effectivePath);
      if (!await file.exists()) {
        _isFinalizing = false;
        _safeNotify();
        return null;
      }

      final bytes = await file.readAsBytes();
      try {
        await file.delete();
      } catch (_) {}

      final recordedDuration = _elapsed;
      _isFinalizing = false;
      _safeNotify();
      if (bytes.isEmpty) return null;

      return RecordedAudioPayload(
        bytes: bytes,
        mimeType: 'audio/mp4',
        duration: recordedDuration,
        targetMode: targetMode,
      );
    } catch (e) {
      _isRecording = false;
      _isFinalizing = false;
      if (!_disposed) {
        _error = 'Erro ao finalizar áudio: $e';
        _safeNotify();
      }
      return null;
    }
  }

  Future<void> _cleanupAbandonedRecording(String path) async {
    try {
      await _recorder.stop();
    } catch (_) {}
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _ampSub?.cancel();
    _ampSub = null;
    if (_isRecording) {
      unawaited(_recorder.stop().catchError((_) => null));
    }
    _recorder.dispose();
    super.dispose();
  }
}
