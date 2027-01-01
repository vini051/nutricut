import 'dart:async';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/core/utils/permission_service.dart';
import 'package:nutricut/presentation/utils/voice_recorder_controller.dart';

/// Payload returned by [PlatePhotoContextSheet] combining the captured dish
/// photo with optional user-supplied text and/or voice context.
class PlatePhotoContextPayload {
  final Uint8List imageBytes;
  final String imageMimeType;
  final String? textContext;
  final Uint8List? audioBytes;
  final String? audioMimeType;
  final Duration? audioDuration;

  const PlatePhotoContextPayload({
    required this.imageBytes,
    this.imageMimeType = 'image/jpeg',
    this.textContext,
    this.audioBytes,
    this.audioMimeType,
    this.audioDuration,
  });

  bool get hasTextContext =>
      textContext != null && textContext!.trim().isNotEmpty;

  bool get hasAudioContext => audioBytes != null && audioBytes!.isNotEmpty;
}

/// Optional callback hook used in tests to inject a custom audio note flow
/// without invoking native microphone platform channels.
typedef VoiceContextRecorderCallback = Future<RecordedAudioPayload?> Function(
  BuildContext context,
);

/// Compact pre-send multimodal context bottom sheet displayed after capturing
/// or selecting a dish photo (Visão IA).
///
/// Designed for Samsung Galaxy S23 base (`360 × 780 dp`, `DPR 3.0`) with
/// shrinkable thumbnail when keyboard opens, optional 1–3 line text note,
/// integrated optional voice note reusing [VoiceRecorderController], and an
/// always-ready 1-tap `Analisar foto` button.
class PlatePhotoContextSheet extends StatefulWidget {
  final Uint8List imageBytes;
  final String imageMimeType;
  final VoiceRecorderController? recorderController;
  final Future<bool> Function(BuildContext context)? ensureMicPermission;

  const PlatePhotoContextSheet({
    super.key,
    required this.imageBytes,
    this.imageMimeType = 'image/jpeg',
    this.recorderController,
    this.ensureMicPermission,
  });

  static Future<PlatePhotoContextPayload?> show(
    BuildContext context, {
    required Uint8List imageBytes,
    String imageMimeType = 'image/jpeg',
    VoiceRecorderController? recorderController,
    Future<bool> Function(BuildContext context)? ensureMicPermission,
  }) {
    return showModalBottomSheet<PlatePhotoContextPayload>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PlatePhotoContextSheet(
        imageBytes: imageBytes,
        imageMimeType: imageMimeType,
        recorderController: recorderController,
        ensureMicPermission: ensureMicPermission,
      ),
    );
  }

  @override
  State<PlatePhotoContextSheet> createState() => _PlatePhotoContextSheetState();
}

class _PlatePhotoContextSheetState extends State<PlatePhotoContextSheet> {
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocusNode = FocusNode();

  late final VoiceRecorderController _recorder;
  late final bool _ownsRecorder;

  RecordedAudioPayload? _recordedAudio;
  bool _isSubmitting = false;
  bool _isStartingMic = false;

  @override
  void initState() {
    super.initState();
    _ownsRecorder = widget.recorderController == null;
    _recorder = widget.recorderController ??
        VoiceRecorderController(
          maxDurationSeconds: 60,
          filePrefix: 'nutricut_photo_ctx',
          onMaxDurationReached: _stopVoiceNote,
        );
    _recorder.addListener(_onRecorderChanged);
  }

  void _onRecorderChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _recorder.removeListener(_onRecorderChanged);
    if (_ownsRecorder) {
      _recorder.dispose();
    }
    _textController.dispose();
    _textFocusNode.dispose();
    super.dispose();
  }

  Future<void> _startVoiceNote() async {
    if (_isStartingMic || _isSubmitting || _recorder.isRecording) return;
    setState(() => _isStartingMic = true);
    try {
      final permCheck =
          widget.ensureMicPermission ?? PermissionService.ensureMicrophonePermission;
      final granted = await permCheck(context);
      if (!granted || !mounted) return;
      _textFocusNode.unfocus();
      await _recorder.start();
    } finally {
      if (mounted) {
        setState(() => _isStartingMic = false);
      } else {
        _isStartingMic = false;
      }
    }
  }

  Future<void> _cancelVoiceNote() async {
    await _recorder.cancel();
  }

  Future<void> _stopVoiceNote() async {
    final payload = await _recorder.stopAndReadPayload();
    if (!mounted) return;
    if (payload != null) {
      setState(() => _recordedAudio = payload);
    }
  }

  void _removeRecordedAudio() {
    AppHaptics.light();
    setState(() => _recordedAudio = null);
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      // If user taps "Analisar foto" while still recording voice context,
      // finalize and attach the audio note seamlessly.
      if (_recorder.isRecording) {
        final stopped = await _recorder.stopAndReadPayload();
        if (!mounted) return;
        if (stopped != null) {
          _recordedAudio = stopped;
        }
      }

      await AppHaptics.confirm();
      if (!mounted) return;

      final cleanText = _textController.text.trim();
      Navigator.of(context).pop(
        PlatePhotoContextPayload(
          imageBytes: widget.imageBytes,
          imageMimeType: widget.imageMimeType,
          textContext: cleanText.isNotEmpty ? cleanText : null,
          audioBytes: _recordedAudio?.bytes,
          audioMimeType: _recordedAudio?.mimeType,
          audioDuration: _recordedAudio?.duration,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      } else {
        _isSubmitting = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final viewInsetsBottom = media.viewInsets.bottom;
    final isKeyboardOpen = viewInsetsBottom > 80;
    final maxSheetHeight = (media.size.height - media.padding.top) * 0.92;
    final thumbnailHeight = isKeyboardOpen ? 80.0 : 144.0;
    final isRecording = _recorder.isRecording;
    final isFinalizingMic = _recorder.isFinalizing;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsetsBottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.outline,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
                child: Row(
                  children: [
                    const Icon(
                      Icons.photo_camera_outlined,
                      size: 18,
                      color: AppTheme.emerald,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Analisar foto do prato',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Cancelar',
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: _isSubmitting
                          ? null
                          : () async {
                              if (_recorder.isRecording) {
                                await _recorder.cancel();
                              }
                              if (context.mounted) {
                                Navigator.of(context).pop(null);
                              }
                            },
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Compact adaptive photo preview thumbnail
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        height: thumbnailHeight,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: scheme.outline),
                        ),
                        child: Image.memory(
                          widget.imageBytes,
                          fit: BoxFit.cover,
                          width: double.infinity,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => Center(
                            child: Icon(
                              Icons.restaurant_rounded,
                              size: 32,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Optional complementary text note (1–3 lines)
                      TextField(
                        key: const Key('plate_context_text_field'),
                        controller: _textController,
                        focusNode: _textFocusNode,
                        minLines: 1,
                        maxLines: 3,
                        textInputAction: TextInputAction.done,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          hintText:
                              'Contexto opcional (ex.: preparo, proteína, sobras...)',
                          hintStyle: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                          suffixIcon: _textController.text.isNotEmpty
                              ? IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(
                                    Icons.clear_rounded,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    _textController.clear();
                                    setState(() {});
                                  },
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Compact integrated optional voice note control
                      _buildAudioControl(
                        scheme: scheme,
                        isRecording: isRecording,
                        isFinalizingMic: isFinalizingMic,
                      ),
                      if (_recorder.error != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          _recorder.error!,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.coral,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Sticky 1-tap primary action bar
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  border: Border(top: BorderSide(color: scheme.outline)),
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('plate_context_analyze_button'),
                    onPressed: (_isSubmitting || isFinalizingMic) ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.emerald,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.auto_awesome_rounded, size: 18),
                    label: Text(
                      _isSubmitting ? 'Enviando...' : 'Analisar foto',
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAudioControl({
    required ColorScheme scheme,
    required bool isRecording,
    required bool isFinalizingMic,
  }) {
    if (isRecording) {
      return Container(
        key: const Key('plate_context_audio_recording_bar'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.coral.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.coral.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: AppTheme.coral,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Gravando nota • ${VoiceRecorderController.formatDuration(_recorder.elapsed)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.tabular(
                  TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('plate_context_audio_cancel_button'),
              visualDensity: VisualDensity.compact,
              tooltip: 'Cancelar gravação',
              icon: const Icon(Icons.delete_outline_rounded, size: 19),
              color: AppTheme.coral,
              onPressed: isFinalizingMic ? null : _cancelVoiceNote,
            ),
            IconButton(
              key: const Key('plate_context_audio_stop_button'),
              visualDensity: VisualDensity.compact,
              tooltip: 'Concluir nota de voz',
              icon: const Icon(Icons.check_circle_rounded, size: 22),
              color: AppTheme.emerald,
              onPressed: isFinalizingMic ? null : _stopVoiceNote,
            ),
          ],
        ),
      );
    }

    if (_recordedAudio != null) {
      return Container(
        key: const Key('plate_context_audio_attached_chip'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.emerald.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.emerald.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.graphic_eq_rounded,
              size: 18,
              color: AppTheme.emerald,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Nota de voz (${VoiceRecorderController.formatDuration(_recordedAudio!.duration)})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.tabular(
                  TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('plate_context_audio_remove_button'),
              visualDensity: VisualDensity.compact,
              tooltip: 'Remover áudio',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: _isSubmitting ? null : _removeRecordedAudio,
            ),
          ],
        ),
      );
    }

    return OutlinedButton.icon(
      key: const Key('plate_context_record_audio_button'),
      onPressed: (_isSubmitting || _isStartingMic) ? null : _startVoiceNote,
      style: OutlinedButton.styleFrom(
        foregroundColor: scheme.onSurface,
        side: BorderSide(color: scheme.outline),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: _isStartingMic
          ? const SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.mic_none_rounded, size: 18, color: AppTheme.emerald),
      label: const Text(
        'Gravar nota de voz (opcional)',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}
