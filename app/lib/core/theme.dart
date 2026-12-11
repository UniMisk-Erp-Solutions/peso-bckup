import 'package:flutter/material.dart';

import 'prefs.dart';

/// Colours taken from the website's src/index.css.
class AppColors {
  /// Old Money re-colours the whole app, as index.css does on the website.
  static bool get _om => dashboardTheme.value == 'old-money';

  static Color get background => _om ? const Color(0xFFF3F0E9) : const Color(0xFFFFFFFF);
  // The website's phone shell (.mobile-app-shell) is plain white.
  static Color get page => _om ? const Color(0xFFF3F0E9) : const Color(0xFFFFFFFF);
  static Color get foreground => _om ? const Color(0xFF1C1A16) : const Color(0xFF0F1729);
  static Color get primary => _om ? const Color(0xFF1C4A3A) : const Color(0xFF3C83F6);
  static Color get secondary => _om ? const Color(0xFFECE9DF) : const Color(0xFFE1E7EF);
  static Color get muted => _om ? const Color(0xFFEEEBE2) : const Color(0xFFF1F5F9);
  static Color get mutedForeground => _om ? const Color(0xFF79726A) : const Color(0xFF65758B);
  static Color get border => _om ? const Color(0xFFE6E1D6) : const Color(0xFFE1E7EF);
  static const success = Color(0xFF16A249);
  static const warning = Color(0xFFF59F0A);
  static Color get destructive => _om ? const Color(0xFF9C4A4A) : const Color(0xFFEF4343);
  static const info = Color(0xFF0DA2E7);
  static Color get sidebar => _om ? const Color(0xFF163C2F) : const Color(0xFF0F1729);
  static List<Color> get chart => _om
      ? const [Color(0xFF1C4A3A), Color(0xFF2C6D53), Color(0xFFB08D4F), Color(0xFFDACBA9), Color(0xFF9C4A4A)]
      : [primary, success, warning, const Color(0xFFB347EB), const Color(0xFFE33670)];
}

/// Shapes and sizes of the website's shadcn components (--radius 0.5rem).
ThemeData buildTheme() {
  // Every role is set so Material adds no tints of its own.
  final scheme = ColorScheme.light(
    primary: AppColors.primary,
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFDBEAFE),
    onPrimaryContainer: AppColors.foreground,
    secondary: AppColors.secondary,
    onSecondary: AppColors.foreground,
    secondaryContainer: AppColors.muted,
    onSecondaryContainer: AppColors.foreground,
    tertiary: AppColors.info,
    error: AppColors.destructive,
    onError: Colors.white,
    surface: AppColors.background,
    onSurface: AppColors.foreground,
    onSurfaceVariant: AppColors.mutedForeground,
    surfaceTint: Colors.transparent,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Colors.white,
    surfaceContainer: Colors.white,
    surfaceContainerHigh: Colors.white,
    surfaceContainerHighest: AppColors.muted,
    outline: AppColors.border,
    outlineVariant: AppColors.border,
  );
  final md = BorderRadius.circular(6); // rounded-md
  final lg = BorderRadius.circular(8); // rounded-lg
  const label = TextStyle(fontSize: 14, fontWeight: FontWeight.w500);
  OutlineInputBorder border(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: md, borderSide: BorderSide(color: c, width: w));
  ButtonStyle shape(ButtonStyle base) => base.copyWith(
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: md)),
        textStyle: const WidgetStatePropertyAll(label),
        minimumSize: const WidgetStatePropertyAll(Size(40, 40)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.page,
    dividerTheme: DividerThemeData(color: AppColors.border, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      foregroundColor: AppColors.foreground,
      elevation: 0,
      scrolledUnderElevation: 1,
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      shadowColor: const Color(0x33000000),
      elevation: 1, // shadow-sm
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: lg, side: BorderSide(color: AppColors.border)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      hintStyle: TextStyle(color: AppColors.mutedForeground),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: border(AppColors.border),
      enabledBorder: border(AppColors.border),
      focusedBorder: border(AppColors.primary, 2),
    ),
    filledButtonTheme: FilledButtonThemeData(style: shape(FilledButton.styleFrom())),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: shape(OutlinedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.foreground,
        side: BorderSide(color: AppColors.border),
      )),
    ),
    textButtonTheme: TextButtonThemeData(style: shape(TextButton.styleFrom())),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.white,
      side: BorderSide(color: AppColors.border),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.foreground),
    ),
    checkboxTheme: CheckboxThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? AppColors.primary : AppColors.border),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: lg),
      titleTextStyle: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.foreground),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: Colors.white, surfaceTintColor: Colors.transparent),
  );
}
