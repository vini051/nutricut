import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';

/// Centralized SnackBar utility guaranteeing:
/// 1. Never stacks notifications (`clearSnackBars()` before showing).
/// 2. Consistent short 3-second duration by default.
/// 3. Guaranteed lifecycle-safe auto-dismiss via a widget-scoped fallback
///    `Timer` — prevents Material 3 on Android from keeping SnackBars with
///    `SnackBarAction` ("Desfazer") stuck indefinitely when system accessibility
///    services are enabled, and always cancels cleanly on widget disposal.
/// 4. Cohesive Dark/Light theme colors (emerald action button on `#232730`).
class AppSnackBar {
  AppSnackBar._();

  static const Duration defaultDuration = Duration(seconds: 3);

  static void show(
    BuildContext context,
    String message, {
    Duration duration = defaultDuration,
    Color? backgroundColor,
    SnackBarAction? action,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    messenger.clearSnackBars();

    final effectiveAction = action != null
        ? SnackBarAction(
            label: action.label,
            textColor: action.textColor ??
                (backgroundColor != null ? Colors.white : AppTheme.emerald),
            onPressed: action.onPressed,
          )
        : null;

    ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? controller;

    controller = messenger.showSnackBar(
      SnackBar(
        content: _AutoDismissSnackBarContent(
          duration: duration,
          onTimeout: () {
            try {
              controller?.close();
            } catch (_) {}
          },
          child: Text(
            message,
            style: backgroundColor != null
                ? const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  )
                : null,
          ),
        ),
        duration: duration,
        backgroundColor: backgroundColor,
        action: effectiveAction,
      ),
    );
  }

  static void showError(
    BuildContext context,
    String message, {
    SnackBarAction? action,
  }) {
    show(
      context,
      message,
      backgroundColor: AppTheme.coral,
      action: action,
    );
  }

  static void showWarning(
    BuildContext context,
    String message, {
    SnackBarAction? action,
  }) {
    show(
      context,
      message,
      backgroundColor: AppTheme.amber,
      action: action,
    );
  }

  static OverlayEntry? _activeOverlayEntry;

  static void dismissOverlay() {
    final entry = _activeOverlayEntry;
    _activeOverlayEntry = null;
    if (entry != null && entry.mounted) {
      try {
        entry.remove();
      } catch (_) {}
    }
  }

  /// Displays a floating notification on the root [Overlay], guaranteed to
  /// render **above** any open `showModalBottomSheet` or `Dialog` (unlike
  /// `ScaffoldMessenger.showSnackBar`, which renders behind modal sheets).
  static void showAboveModals(
    BuildContext context,
    String message, {
    Key? bannerKey,
    Key? actionKey,
    Duration duration = defaultDuration,
    String? actionLabel,
    VoidCallback? onAction,
    bool isWarning = true,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      showWarning(
        context,
        message,
        action: (actionLabel != null && onAction != null)
            ? SnackBarAction(label: actionLabel, onPressed: onAction)
            : null,
      );
      return;
    }

    dismissOverlay();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayCtx) => _OverlayToastBanner(
        bannerKey: bannerKey,
        actionKey: actionKey,
        message: message,
        duration: duration,
        actionLabel: actionLabel,
        isWarning: isWarning,
        onAction: () {
          if (_activeOverlayEntry == entry) {
            _activeOverlayEntry = null;
          }
          if (entry.mounted) entry.remove();
          onAction?.call();
        },
        onDismiss: () {
          if (_activeOverlayEntry == entry) {
            _activeOverlayEntry = null;
          }
          if (entry.mounted) entry.remove();
        },
      ),
    );

    _activeOverlayEntry = entry;
    overlay.insert(entry);
  }

  static void showSuccess(
    BuildContext context,
    String message, {
    SnackBarAction? action,
  }) {
    show(
      context,
      message,
      backgroundColor: AppTheme.emeraldDark,
      action: action,
    );
  }
}

class _OverlayToastBanner extends StatefulWidget {
  final Key? bannerKey;
  final Key? actionKey;
  final String message;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDismiss;
  final bool isWarning;

  const _OverlayToastBanner({
    this.bannerKey,
    this.actionKey,
    required this.message,
    required this.duration,
    this.actionLabel,
    this.onAction,
    required this.onDismiss,
    required this.isWarning,
  });

  @override
  State<_OverlayToastBanner> createState() => _OverlayToastBannerState();
}

class _OverlayToastBannerState extends State<_OverlayToastBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, () {
      if (mounted) {
        widget.onDismiss();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.viewPaddingOf(context).top;
    final accent = widget.isWarning ? AppTheme.amber : AppTheme.emerald;

    return Positioned(
      top: topInset + 12,
      left: 16,
      right: 16,
      child: Material(
        key: widget.bannerKey,
        color: Colors.transparent,
        elevation: 10,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFF232730),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.6)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 14,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              Icon(
                widget.isWarning
                    ? Icons.vpn_key_off_rounded
                    : Icons.info_outline_rounded,
                size: 19,
                color: accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.message,
                  style: const TextStyle(
                    color: Color(0xFFF3F4F6),
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                  ),
                ),
              ),
              if (widget.actionLabel != null && widget.onAction != null) ...[
                const SizedBox(width: 6),
                TextButton(
                  key: widget.actionKey,
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.emerald,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: widget.onAction,
                  child: Text(widget.actionLabel!),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Lifecycle-bound fallback auto-dismiss timer attached to the SnackBar content.
/// Cancels automatically if the SnackBar is dismissed early or unmounted.
class _AutoDismissSnackBarContent extends StatefulWidget {
  final Duration duration;
  final VoidCallback onTimeout;
  final Widget child;

  const _AutoDismissSnackBarContent({
    required this.duration,
    required this.onTimeout,
    required this.child,
  });

  @override
  State<_AutoDismissSnackBarContent> createState() =>
      _AutoDismissSnackBarContentState();
}

class _AutoDismissSnackBarContentState
    extends State<_AutoDismissSnackBarContent> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, () {
      if (mounted) {
        widget.onTimeout();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
