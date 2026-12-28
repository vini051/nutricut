import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Platform-safe subtle haptic feedback for tactile mobile ergonomics.
class AppHaptics {
  AppHaptics._();

  static bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<void> light() async {
    if (!_isMobile) return;
    await HapticFeedback.lightImpact();
  }

  static Future<void> medium() async {
    if (!_isMobile) return;
    await HapticFeedback.mediumImpact();
  }

  static Future<void> selection() async {
    if (!_isMobile) return;
    await HapticFeedback.selectionClick();
  }

  static Future<void> confirm() async {
    if (!_isMobile) return;
    await HapticFeedback.heavyImpact();
  }
}
