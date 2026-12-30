import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// The "Voice Temple" look: gold and ivory on a dark teal night.
abstract final class AppColors {
  static const background = Color(0xFF08262B);
  static const card = Color(0xFF0E343A);
  static const cardRaised = Color(0xFF17454C);

  /// Gold: the temple of sound bars, names, switches and links.
  static const accent = Color(0xFFF2B84B);

  /// Ivory: main text and the microphone button.
  static const text = Color(0xFFF3EFE2);
  static const listening = Color(0xFFF2765F);
  static const speech = accent;
  static const warning = accent;
  static const warningBackground = Color(0xFF3A3018);
  static const secondaryText = Color(0xFF8FB0AE);
  static const tertiaryText = Color(0xFF6F9391);
}

/// Bundled font families (assets/fonts).
abstract final class AppFonts {
  /// Everything in Latin letters; Khmer letters fall back to [khmer].
  static const body = 'Outfit';
  static const khmer = 'Kantumruy Pro';

  /// The newest line in English, very large.
  static const display = 'Bodoni Moda';

  /// Traditional Khmer headline letters: only for the app's name.
  static const khmerTitle = 'Moul';
}

/// Eight speaker colours, all readable on the dark background (SpeakerPalette).
abstract final class SpeakerPalette {
  static const colors = <Color>[
    Color.fromRGBO(102, 184, 255, 1), // sky blue
    Color.fromRGBO(255, 184, 77, 1), // amber
    Color.fromRGBO(97, 219, 158, 1), // mint
    Color.fromRGBO(255, 128, 168, 1), // pink
    Color.fromRGBO(184, 153, 255, 1), // violet
    Color.fromRGBO(242, 230, 107, 1), // lemon
    Color.fromRGBO(82, 219, 230, 1), // cyan
    Color.fromRGBO(255, 143, 107, 1), // coral
  ];

  static Color color(int index) {
    final n = colors.length;
    return colors[((index % n) + n) % n];
  }
}

/// Maximum width of the main column on wide (desktop / tablet) windows.
const double kMaxContentWidth = 760;

/// True on Windows / macOS / Linux.
bool get isDesktopPlatform =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.linux;

/// "Tap" on touch devices, "Click" on desktop.
String get tapVerb => isDesktopPlatform ? 'Click' : 'Tap';

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: Brightness.dark,
  ).copyWith(
    primary: AppColors.accent,
    onPrimary: AppColors.background,
    secondary: AppColors.speech,
    error: AppColors.listening,
    surface: AppColors.background,
    onSurface: AppColors.text,
    surfaceContainerLowest: AppColors.background,
    surfaceContainerLow: AppColors.card,
    surfaceContainer: AppColors.card,
    surfaceContainerHigh: AppColors.cardRaised,
    surfaceContainerHighest: AppColors.cardRaised,
  );
  final base = ThemeData(
    colorScheme: scheme,
    brightness: Brightness.dark,
    useMaterial3: true,
    fontFamily: AppFonts.body,
    fontFamilyFallback: const [AppFonts.khmer],
  );
  return base.copyWith(
    scaffoldBackgroundColor: AppColors.background,
    canvasColor: AppColors.background,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      foregroundColor: AppColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
    ),
    dividerTheme: const DividerThemeData(color: Color(0x1FFFFFFF), space: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.cardRaised,
      hintStyle: const TextStyle(color: AppColors.tertiaryText),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.cardRaised,
      contentTextStyle: TextStyle(
        color: AppColors.text,
        fontFamily: AppFonts.body,
        fontFamilyFallback: [AppFonts.khmer],
        fontSize: 16,
      ),
      actionTextColor: AppColors.accent,
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return AppColors.tertiaryText;
        return states.contains(WidgetState.selected) ? AppColors.background : AppColors.secondaryText;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return states.contains(WidgetState.disabled)
              ? AppColors.speech.withValues(alpha: 0.35)
              : AppColors.speech;
        }
        return AppColors.cardRaised;
      }),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: AppColors.accent,
      thumbColor: AppColors.accent,
      inactiveTrackColor: AppColors.cardRaised,
    ),
  );
}
