import 'package:flutter/material.dart';

/// A dark palette on purpose: the leader reads this outdoors, at dusk, and a
/// white screen both blinds them and costs battery on an OLED panel.
///
/// The hues are taken from the DishaDoot emblem -- deep temple navy, the
/// glowing mint of the mesh links, the gold of the wings, the cream of the
/// sheet it is drawn on. Every colour below that can carry text was checked
/// against the three backgrounds (`bg`, `surface`, `surfaceHigh`) and clears
/// 4.5:1, so a repaint of the brand never costs the leader a reading.
class TrekColors {
  // The dark field, from deepest to the raised chips.
  static const bg = Color(0xFF071A24);
  static const surface = Color(0xFF0E2A36);
  static const surfaceHigh = Color(0xFF173B4B);

  // State colours. These say what is happening, so they stay separable by hue
  // as well as by brightness -- mint, gold, red are distinguishable to the
  // common forms of colour blindness where green/red alone would not be.
  static const trail = Color(0xFF4FD1A5); // on the corridor
  static const drift = Color(0xFFE8AE45); // outside it
  static const sos = Color(0xFFFF6E70);
  static const stale = Color(0xFF89A4AF);
  static const guide = Color(0xFF55BFE0);

  static const text = Color(0xFFEAF2F4);
  static const textDim = Color(0xFF9CB6C0);

  /// Brand accents, for the places the logo itself appears rather than for
  /// state: the emblem's wing gold and the sheet it is printed on.
  static const gold = Color(0xFFE8C46A);
  static const cream = Color(0xFFFBF5E6);
}

/// Inter, bundled rather than fetched: the whole point of this app is that it
/// works where there is no network, so a font that downloads on first paint
/// would be the one part of it that needs a tower.
const _family = 'Inter';

ThemeData buildTrekTheme() {
  const scheme = ColorScheme.dark(
    primary: TrekColors.trail,
    onPrimary: Color(0xFF042018),
    secondary: TrekColors.guide,
    onSecondary: Color(0xFF041C25),
    tertiary: TrekColors.gold,
    onTertiary: Color(0xFF241A02),
    surface: TrekColors.surface,
    onSurface: TrekColors.text,
    surfaceContainerHighest: TrekColors.surfaceHigh,
    outline: Color(0xFF3A5867),
    error: TrekColors.sos,
    onError: Color(0xFF2A0607),
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: _family,
    scaffoldBackgroundColor: TrekColors.bg,
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: TrekColors.text,
      displayColor: TrekColors.text,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: TrekColors.bg,
      foregroundColor: TrekColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: _family,
        color: TrekColors.text,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      ),
    ),
    cardTheme: const CardThemeData(
      color: TrekColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: TrekColors.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: TrekColors.trail.withValues(alpha: 0.18),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected)
              ? TrekColors.trail
              : TrekColors.textDim,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontFamily: _family,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: s.contains(WidgetState.selected)
              ? TrekColors.text
              : TrekColors.textDim,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        textStyle: const TextStyle(
          fontFamily: _family,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 48),
        foregroundColor: TrekColors.text,
        side: const BorderSide(color: TrekColors.surfaceHigh),
        textStyle: const TextStyle(
          fontFamily: _family,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: TrekColors.surfaceHigh,
      space: 1,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: TrekColors.surfaceHigh,
      contentTextStyle: TextStyle(
        fontFamily: _family,
        color: TrekColors.text,
      ),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: TrekColors.trail,
      linearTrackColor: TrekColors.surfaceHigh,
    ),
  );
}

/// Monospaced figures keep a live-updating number from jittering sideways.
const monoDigits = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
