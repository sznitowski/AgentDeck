import 'package:flutter/material.dart';

/// AgentDeck's dark "forge" palette: warm charcoal surfaces, an ember orange
/// primary, gold secondary and a teal accent for connection and success.
abstract final class AgentDeckColors {
  static const primary = Color(0xFFFF9E40);
  static const onPrimary = Color(0xFF2B1400);
  static const primaryContainer = Color(0xFF5C2E06);
  static const onPrimaryContainer = Color(0xFFFFDCC2);
  static const secondary = Color(0xFFF5C46B);
  static const onSecondary = Color(0xFF2E2000);
  static const secondaryContainer = Color(0xFF4A3A14);
  static const onSecondaryContainer = Color(0xFFFCE7B5);
  static const tertiary = Color(0xFF7DD3C0);
  static const onTertiary = Color(0xFF00382F);
  static const tertiaryContainer = Color(0xFF0E4D42);
  static const onTertiaryContainer = Color(0xFFB8F2E4);
  static const error = Color(0xFFFF8A80);
  static const onError = Color(0xFF3D0000);
  static const errorContainer = Color(0xFF5C1414);
  static const onErrorContainer = Color(0xFFFFDAD5);
  static const surface = Color(0xFF141110);
  static const onSurface = Color(0xFFEDE6E1);
  static const onSurfaceVariant = Color(0xFFB7ADA5);
  static const surfaceContainerLowest = Color(0xFF0E0C0B);
  static const surfaceContainerLow = Color(0xFF191615);
  static const surfaceContainer = Color(0xFF1F1B19);
  static const surfaceContainerHigh = Color(0xFF29241F);
  static const surfaceContainerHighest = Color(0xFF332D28);
  static const outline = Color(0xFF6E645C);
  static const outlineVariant = Color(0xFF3D3631);
  static const inverseSurface = Color(0xFFEDE6E1);
  static const onInverseSurface = Color(0xFF1F1B19);
  static const inversePrimary = Color(0xFF9A4A00);
}

const agentDeckColorScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: AgentDeckColors.primary,
  onPrimary: AgentDeckColors.onPrimary,
  primaryContainer: AgentDeckColors.primaryContainer,
  onPrimaryContainer: AgentDeckColors.onPrimaryContainer,
  secondary: AgentDeckColors.secondary,
  onSecondary: AgentDeckColors.onSecondary,
  secondaryContainer: AgentDeckColors.secondaryContainer,
  onSecondaryContainer: AgentDeckColors.onSecondaryContainer,
  tertiary: AgentDeckColors.tertiary,
  onTertiary: AgentDeckColors.onTertiary,
  tertiaryContainer: AgentDeckColors.tertiaryContainer,
  onTertiaryContainer: AgentDeckColors.onTertiaryContainer,
  error: AgentDeckColors.error,
  onError: AgentDeckColors.onError,
  errorContainer: AgentDeckColors.errorContainer,
  onErrorContainer: AgentDeckColors.onErrorContainer,
  surface: AgentDeckColors.surface,
  onSurface: AgentDeckColors.onSurface,
  onSurfaceVariant: AgentDeckColors.onSurfaceVariant,
  surfaceDim: AgentDeckColors.surface,
  surfaceBright: AgentDeckColors.surfaceContainerHighest,
  surfaceContainerLowest: AgentDeckColors.surfaceContainerLowest,
  surfaceContainerLow: AgentDeckColors.surfaceContainerLow,
  surfaceContainer: AgentDeckColors.surfaceContainer,
  surfaceContainerHigh: AgentDeckColors.surfaceContainerHigh,
  surfaceContainerHighest: AgentDeckColors.surfaceContainerHighest,
  outline: AgentDeckColors.outline,
  outlineVariant: AgentDeckColors.outlineVariant,
  shadow: Colors.black,
  scrim: Colors.black,
  inverseSurface: AgentDeckColors.inverseSurface,
  onInverseSurface: AgentDeckColors.onInverseSurface,
  inversePrimary: AgentDeckColors.inversePrimary,
  surfaceTint: AgentDeckColors.primary,
);

/// The app's only theme: dark, with rounded cards, buttons and dialogs.
ThemeData agentDeckTheme() {
  const scheme = agentDeckColorScheme;
  final rounded12 = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: const AppBarTheme(
      backgroundColor: AgentDeckColors.surface,
      foregroundColor: AgentDeckColors.onSurface,
      elevation: 0,
      scrolledUnderElevation: 2,
      surfaceTintColor: AgentDeckColors.primary,
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AgentDeckColors.outlineVariant),
      ),
    ),
    filledButtonTheme:
        FilledButtonThemeData(style: FilledButton.styleFrom(shape: rounded12)),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: rounded12,
        side: const BorderSide(color: AgentDeckColors.outline),
      ),
    ),
    textButtonTheme:
        TextButtonThemeData(style: TextButton.styleFrom(shape: rounded12)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide:
            const BorderSide(color: AgentDeckColors.primary, width: 1.5),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle:
          const TextStyle(color: AgentDeckColors.onInverseSurface),
      shape: rounded12,
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: AgentDeckColors.surfaceContainerLow,
      indicatorColor: AgentDeckColors.primaryContainer,
    ),
    dividerTheme: const DividerThemeData(color: AgentDeckColors.outlineVariant),
    progressIndicatorTheme:
        const ProgressIndicatorThemeData(color: AgentDeckColors.primary),
  );
}
