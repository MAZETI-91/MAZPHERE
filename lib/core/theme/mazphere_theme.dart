import 'package:flutter/material.dart';

/// MAZPHERE visual design system: Midnight Navy + Electric Cyan.
abstract final class MazphereColors {
  static const Color deepNavy = Color(0xFF060A14);
  static const Color midnightNavy = Color(0xFF0B1221);
  static const Color surfaceNavy = Color(0xFF121C32);
  static const Color elevatedNavy = Color(0xFF1A2744);
  static const Color borderNavy = Color(0xFF26385E);

  static const Color electricCyan = Color(0xFF00E5FF);
  static const Color electricCyanSoft = Color(0xFF33EEFF);
  static const Color electricCyanDim = Color(0xFF009FB8);

  static const Color textPrimary = Color(0xFFF1F5F9);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color textMuted = Color(0xFF64748B);

  static const Color success = Color(0xFF10B981);
  static const Color warning = Color(0xFFF59E0B);
  static const Color danger = Color(0xFFF43F5E);
}

abstract final class MazphereTheme {
  static ThemeData darkTheme() {
    const colorScheme = ColorScheme.dark(
      primary: MazphereColors.electricCyan,
      onPrimary: MazphereColors.deepNavy,
      secondary: MazphereColors.electricCyanSoft,
      onSecondary: MazphereColors.deepNavy,
      surface: MazphereColors.surfaceNavy,
      onSurface: MazphereColors.textPrimary,
      error: MazphereColors.danger,
      onError: Colors.white,
      outline: MazphereColors.borderNavy,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: MazphereColors.midnightNavy,
      appBarTheme: const AppBarTheme(
        backgroundColor: MazphereColors.midnightNavy,
        foregroundColor: MazphereColors.textPrimary,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: MazphereColors.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.8,
        ),
      ),
      cardTheme: CardThemeData(
        color: MazphereColors.surfaceNavy,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: MazphereColors.borderNavy, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: MazphereColors.electricCyan,
          foregroundColor: MazphereColors.deepNavy,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 15,
            letterSpacing: 0.3,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: MazphereColors.textPrimary,
          side: const BorderSide(color: MazphereColors.borderNavy, width: 1.2),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          color: MazphereColors.textPrimary,
          fontSize: 26,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
        titleLarge: TextStyle(
          color: MazphereColors.textPrimary,
          fontSize: 19,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: TextStyle(
          color: MazphereColors.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        bodyMedium: TextStyle(
          color: MazphereColors.textSecondary,
          fontSize: 14,
          height: 1.45,
        ),
        labelSmall: TextStyle(
          color: MazphereColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.7,
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: MazphereColors.borderNavy,
        thickness: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: MazphereColors.elevatedNavy,
        contentTextStyle: const TextStyle(color: MazphereColors.textPrimary),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: MazphereColors.borderNavy),
        ),
      ),
    );
  }
}
