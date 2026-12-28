import 'package:material_ui/material_ui.dart';

/// Gold-standard Material 3 theme inspired by MacroFactor & Apple Health.
/// Features deep graphite dark mode (#121417 / #1C1F24), Emerald primary accent
/// (#10B981), Amber limit warnings (#F59E0B), and tabular figure typography.
class AppTheme {
  AppTheme._();

  // Brand & Semantic Palette
  static const Color emerald = Color(0xFF10B981);
  static const Color emeraldDark = Color(0xFF059669);
  static const Color amber = Color(0xFFF59E0B);
  static const Color coral = Color(0xFFEF4444);
  static const Color skyCarbs = Color(0xFF38BDF8);
  static const Color skyCarbsLight = Color(0xFF0284C7);
  static const Color violetFiber = Color(0xFFA78BFA);

  // Dark Surfaces
  static const Color darkBg = Color(0xFF121417);
  static const Color darkCard = Color(0xFF1C1F24);
  static const Color darkCardElevated = Color(0xFF252A31);
  static const Color darkBorder = Color(0xFF2C313A);
  static const Color darkTextPrimary = Color(0xFFF3F4F6);
  static const Color darkTextSecondary = Color(0xFF9CA3AF);

  // Light Surfaces
  static const Color lightBg = Color(0xFFF4F6F9);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightCardElevated = Color(0xFFEEF2F6);
  static const Color lightBorder = Color(0xFFE2E8F0);
  static const Color lightTextPrimary = Color(0xFF0F172A);
  static const Color lightTextSecondary = Color(0xFF64748B);

  /// Standard font features ensuring calories & macros never jitter horizontally.
  static const List<FontFeature> tabularFeatures = [
    FontFeature.tabularFigures(),
  ];

  static TextStyle tabular(TextStyle base) =>
      base.copyWith(fontFeatures: tabularFeatures);

  static ThemeData darkTheme() {
    const colorScheme = ColorScheme.dark(
      primary: emerald,
      onPrimary: Color(0xFF042F22),
      primaryContainer: Color(0xFF064E3B),
      onPrimaryContainer: Color(0xFFA7F3D0),
      secondary: skyCarbs,
      onSecondary: Color(0xFF082F49),
      tertiary: amber,
      onTertiary: Color(0xFF451A03),
      error: coral,
      onError: Colors.white,
      surface: darkCard,
      onSurface: darkTextPrimary,
      onSurfaceVariant: darkTextSecondary,
      outline: darkBorder,
      outlineVariant: Color(0xFF23272F),
      surfaceContainerLowest: darkBg,
      surfaceContainerLow: Color(0xFF171A1F),
      surfaceContainer: darkCard,
      surfaceContainerHigh: darkCardElevated,
      surfaceContainerHighest: Color(0xFF2E343D),
    );

    return _buildTheme(
      colorScheme: colorScheme,
      scaffoldBg: darkBg,
      cardColor: darkCard,
      borderColor: darkBorder,
      textPrimary: darkTextPrimary,
      textSecondary: darkTextSecondary,
    );
  }

  static ThemeData lightTheme() {
    const colorScheme = ColorScheme.light(
      primary: emeraldDark,
      onPrimary: Colors.white,
      primaryContainer: Color(0xFFD1FAE5),
      onPrimaryContainer: Color(0xFF064E3B),
      secondary: skyCarbsLight,
      onSecondary: Colors.white,
      tertiary: Color(0xFFD97706),
      onTertiary: Colors.white,
      error: Color(0xFFDC2626),
      onError: Colors.white,
      surface: lightCard,
      onSurface: lightTextPrimary,
      onSurfaceVariant: lightTextSecondary,
      outline: lightBorder,
      outlineVariant: Color(0xFFEBF0F5),
      surfaceContainerLowest: lightCard,
      surfaceContainerLow: Color(0xFFF8FAFC),
      surfaceContainer: lightCardElevated,
      surfaceContainerHigh: Color(0xFFE7ECF2),
      surfaceContainerHighest: Color(0xFFDEE5ED),
    );

    return _buildTheme(
      colorScheme: colorScheme,
      scaffoldBg: lightBg,
      cardColor: lightCard,
      borderColor: lightBorder,
      textPrimary: lightTextPrimary,
      textSecondary: lightTextSecondary,
    );
  }

  static ThemeData _buildTheme({
    required ColorScheme colorScheme,
    required Color scaffoldBg,
    required Color cardColor,
    required Color borderColor,
    required Color textPrimary,
    required Color textSecondary,
  }) {
    final isDark = colorScheme.brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      brightness: colorScheme.brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBg,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        color: cardColor,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: borderColor, width: 1),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? darkCardElevated : lightCardElevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
        labelStyle: TextStyle(color: textSecondary, fontSize: 14),
        hintStyle: TextStyle(color: textSecondary.withValues(alpha: 0.7), fontSize: 14),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          side: BorderSide(color: borderColor),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        side: BorderSide(color: borderColor),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: cardColor,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 6,
        backgroundColor: isDark
            ? const Color(0xFF232730)
            : const Color(0xFF1E293B),
        contentTextStyle: TextStyle(
          color: isDark ? darkTextPrimary : const Color(0xFFF8FAFC),
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
        actionTextColor: emerald,
        disabledActionTextColor: darkTextSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: isDark
              ? const BorderSide(color: Color(0xFF323846), width: 1)
              : BorderSide.none,
        ),
      ),
    );
  }
}
