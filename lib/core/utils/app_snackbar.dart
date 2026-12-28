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
