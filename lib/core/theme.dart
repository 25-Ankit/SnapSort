// Material 3 app theming with user-selectable accent colors and an AMOLED
// pure-black dark mode. Both light and dark themes are generated from the same
// seed so the Settings swatches update every surface live.

import 'package:flutter/material.dart';

/// A curated Material 3 accent preset shown in Settings.
class ThemeAccent {
  const ThemeAccent({
    required this.key,
    required this.label,
    required this.seedColor,
    this.variant = DynamicSchemeVariant.tonalSpot,
  });

  /// Stable identifier persisted in SharedPreferences.
  final String key;

  /// Human-readable label used by the Settings swatch tooltip.
  final String label;

  /// Seed color used by `ColorScheme.fromSeed`.
  final Color seedColor;

  /// Dynamic scheme variant that keeps the preset at the intended vibrancy.
  final DynamicSchemeVariant variant;

  /// Color shown in the circular swatch row.
  Color get swatchColor => seedColor;
}

class AppTheme {
  AppTheme._();

  static const String defaultThemeColorKey = 'default_indigo';

  /// Sixteen curated Material 3 accents. Vivid presets use fidelity so they do
  /// not flatten into pastel tones; Monochrome Slate intentionally removes all
  /// chroma. Bronze/Gold is a warm metallic accent.
  static const List<ThemeAccent> accents = [
    ThemeAccent(
      key: defaultThemeColorKey,
      label: 'Default Indigo',
      seedColor: Color(0xFF4F46E5),
    ),
    ThemeAccent(
      key: 'ocean_blue',
      label: 'Ocean Blue',
      seedColor: Color(0xFF0277BD),
    ),
    ThemeAccent(
      key: 'cyan',
      label: 'Cyan',
      seedColor: Color(0xFF00ACC1),
    ),
    ThemeAccent(
      key: 'teal',
      label: 'Teal',
      seedColor: Color(0xFF00897B),
    ),
    ThemeAccent(
      key: 'emerald',
      label: 'Emerald',
      seedColor: Color(0xFF00A86B),
      variant: DynamicSchemeVariant.fidelity,
    ),
    ThemeAccent(
      key: 'lime',
      label: 'Lime',
      seedColor: Color(0xFFC0CA33),
      variant: DynamicSchemeVariant.fidelity,
    ),
    ThemeAccent(
      key: 'amber',
      label: 'Amber',
      seedColor: Color(0xFFFFB300),
      variant: DynamicSchemeVariant.fidelity,
    ),
    ThemeAccent(
      key: 'orange',
      label: 'Orange',
      seedColor: Color(0xFFFF6D00),
    ),
    ThemeAccent(
      key: 'coral',
      label: 'Coral',
      seedColor: Color(0xFFE53935),
    ),
    ThemeAccent(
      key: 'crimson',
      label: 'Crimson',
      seedColor: Color(0xFFD81B60),
    ),
    ThemeAccent(
      key: 'rose',
      label: 'Rose',
      seedColor: Color(0xFFE91E63),
      variant: DynamicSchemeVariant.fidelity,
    ),
    ThemeAccent(
      key: 'magenta',
      label: 'Magenta',
      seedColor: Color(0xFFAD1457),
    ),
    ThemeAccent(
      key: 'purple',
      label: 'Purple',
      seedColor: Color(0xFF7C4DFF),
    ),
    ThemeAccent(
      key: 'deep_violet',
      label: 'Deep Violet',
      seedColor: Color(0xFF651FFF),
    ),
    ThemeAccent(
      key: 'monochrome_slate',
      label: 'Monochrome Slate',
      seedColor: Color(0xFF455A64),
      variant: DynamicSchemeVariant.monochrome,
    ),
    ThemeAccent(
      key: 'bronze_gold',
      label: 'Bronze/Gold',
      seedColor: Color(0xFFBF360C),
    ),
  ];

  /// Resolves a persisted key, falling back to Default Indigo.
  static ThemeAccent accentForKey(String? key) {
    for (final accent in accents) {
      if (accent.key == key) return accent;
    }
    return accents.first;
  }

  /// Returns true when [key] matches a known preset.
  static bool isKnownAccentKey(String? key) {
    return accents.any((accent) => accent.key == key);
  }

  /// Builds a complete Material 3 theme for [brightness].
  ///
  /// When [amoledDark] is true in dark mode, `surface` and the scaffold
  /// background become pure black while the elevated `surfaceContainer*`
  /// roles keep a subtle dark ladder so cards remain distinguishable.
  static ThemeData buildTheme({
    required Brightness brightness,
    String? themeColorKey,
    bool amoledDark = false,
  }) {
    final accent = accentForKey(themeColorKey);
    var scheme = ColorScheme.fromSeed(
      seedColor: accent.seedColor,
      brightness: brightness,
      dynamicSchemeVariant: accent.variant,
    );

    final pureBlack = brightness == Brightness.dark && amoledDark;
    if (pureBlack) {
      scheme = scheme.copyWith(
        surface: Colors.black,
        surfaceDim: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: const Color(0xFF0A0A0A),
        surfaceContainer: const Color(0xFF121212),
        surfaceContainerHigh: const Color(0xFF1A1A1A),
        surfaceContainerHighest: const Color(0xFF242424),
      );
    }

    final scaffoldColor = pureBlack ? Colors.black : scheme.surface;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldColor,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 1,
        backgroundColor: scaffoldColor,
        foregroundColor: scheme.onSurface,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: scheme.secondaryContainer,
        surfaceTintColor: scheme.surfaceTint,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
      ),
      cardTheme: CardTheme(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: scheme.surfaceTint,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(Radius.circular(12)),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        linearTrackColor: Colors.transparent,
      ),
    );
  }

  /// Backwards-compatible default themes for callers that do not need a
  /// user-selected accent (tests, previews).
  static ThemeData get lightTheme => buildTheme(brightness: Brightness.light);

  static ThemeData get darkTheme => buildTheme(brightness: Brightness.dark);
}
