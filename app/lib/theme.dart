import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'capture_validation.dart';

/// Agni-Pulse design system: one warm "ember" seed colour, Material 3, light + dark.
/// Only long-stable theme APIs are used so the app builds across Flutter versions.
///
/// Tokens: use [Space] for gaps and padding, [Radii] for corner radii and [AppText] helpers for
/// numbers, so every screen shares one rhythm instead of ad-hoc values.
class Brand {
  static const ember = Color(0xFFE2570B);
}

/// 4-pt spacing scale.
class Space {
  static const double xxs = 2,
      xs = 4,
      sm = 8,
      md = 12,
      lg = 16,
      xl = 24,
      xxl = 32;

  /// Standard page padding for scrolling screens.
  static const page = EdgeInsets.fromLTRB(lg, xs, lg, xl);
}

/// Corner radii.
class Radii {
  static const double sm = 8, md = 12, lg = 16, xl = 22, pill = 999;
}

/// Motion: short, consistent durations. Callers should use [Motion.of] so animations are skipped
/// when the user has asked the OS to reduce motion.
class Motion {
  static const fast = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 250);
  static const slow = Duration(milliseconds: 400);

  static Duration of(BuildContext context, Duration d) =>
      MediaQuery.maybeDisableAnimationsOf(context) == true ? Duration.zero : d;
}

/// Text helpers that are not in the Material type scale.
class AppText {
  /// Tabular figures so live numbers (seconds, bpm) do not jitter as digits change.
  static const tabular = [FontFeature.tabularFigures()];
}

/// Light / dark / system, remembered on this phone. [MaterialApp] listens to [mode].
class Appearance {
  static const _key = 'themeMode';
  static final mode = ValueNotifier<ThemeMode>(ThemeMode.system);

  static Future<void> load() async {
    final v = (await SharedPreferences.getInstance()).getString(_key);
    mode.value = ThemeMode.values
        .firstWhere((m) => m.name == v, orElse: () => ThemeMode.system);
  }

  static Future<void> set(ThemeMode m) async {
    mode.value = m;
    await (await SharedPreferences.getInstance()).setString(_key, m.name);
  }
}

TextTheme _textTheme(TextTheme base, ColorScheme cs) {
  TextStyle? w(TextStyle? s, FontWeight fw, {double? ls, double? h}) =>
      s?.copyWith(fontWeight: fw, letterSpacing: ls, height: h);
  return base
      .copyWith(
        displaySmall: w(base.displaySmall, FontWeight.w800, ls: -0.5),
        headlineMedium: w(base.headlineMedium, FontWeight.w800, ls: -0.3),
        headlineSmall: w(base.headlineSmall, FontWeight.w800, ls: -0.2),
        titleLarge: w(base.titleLarge, FontWeight.w700),
        titleMedium: w(base.titleMedium, FontWeight.w700),
        titleSmall: w(base.titleSmall, FontWeight.w600),
        bodyLarge: w(base.bodyLarge, FontWeight.w400, h: 1.45),
        bodyMedium: w(base.bodyMedium, FontWeight.w400, h: 1.4),
        bodySmall:
            base.bodySmall?.copyWith(height: 1.35, color: cs.onSurfaceVariant),
        labelLarge: w(base.labelLarge, FontWeight.w600),
      )
      .apply(bodyColor: cs.onSurface, displayColor: cs.onSurface);
}

ThemeData buildTheme(Brightness brightness) {
  final scheme =
      ColorScheme.fromSeed(seedColor: Brand.ember, brightness: brightness);
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  final text = _textTheme(base.textTheme, scheme);
  final rLg =
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg));
  final rMd =
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md));
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    // Large enough targets for a wet / shaky fingertip (WCAG 2.5.8, Material 48 dp).
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
    splashFactory: InkSparkle.splashFactory,
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 1,
      surfaceTintColor: scheme.surfaceTint,
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      titleTextStyle: text.titleLarge?.copyWith(fontSize: 20),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: Space.md),
      color: scheme.surfaceContainerLow,
      shape: rLg,
      clipBehavior: Clip.antiAlias,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withAlpha(90),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.outlineVariant)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: rLg,
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(48), shape: rLg),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: const Size(48, 44)),
    ),
    chipTheme: ChipThemeData(
      shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
      side: BorderSide(color: scheme.outlineVariant),
      labelStyle: text.labelLarge,
    ),
    listTileTheme: ListTileThemeData(
      shape: rMd,
      iconColor: scheme.onSurfaceVariant,
      minVerticalPadding: Space.sm,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: rMd,
      showCloseIcon: true,
      insetPadding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      showDragHandle: true,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
    ),
    dialogTheme: DialogThemeData(
      shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
      circularTrackColor: scheme.surfaceContainerHighest,
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.primaryContainer,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ),
    tooltipTheme:
        const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
  );
}

/// Semantic colours for PASS / WARNING / FAIL (and "unknown"), readable in light and dark mode.
class StatusStyle {
  final Color bg, fg;
  final IconData icon;
  const StatusStyle(this.bg, this.fg, this.icon);

  static StatusStyle of(BuildContext context, CaptureStatus? s) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    switch (s) {
      case CaptureStatus.pass:
        return dark
            ? const StatusStyle(
                Color(0xFF1B3A1F), Color(0xFF9BE3A0), Icons.check_circle)
            : const StatusStyle(
                Color(0xFFE3F4E4), Color(0xFF1B5E20), Icons.check_circle);
      case CaptureStatus.warning:
        return dark
            ? const StatusStyle(Color(0xFF3D3214), Color(0xFFFFD36B),
                Icons.warning_amber_rounded)
            : const StatusStyle(Color(0xFFFFF3D6), Color(0xFF8A5A00),
                Icons.warning_amber_rounded);
      case CaptureStatus.fail:
        return dark
            ? const StatusStyle(
                Color(0xFF3F1A1A), Color(0xFFFFA8A8), Icons.cancel)
            : const StatusStyle(
                Color(0xFFFDE4E4), Color(0xFF9C1C1C), Icons.cancel);
      case null:
        return dark
            ? const StatusStyle(Color(0xFF2B2B2B), Color(0xFFCFCFCF),
                Icons.radio_button_unchecked)
            : const StatusStyle(Color(0xFFEDEDED), Color(0xFF555555),
                Icons.radio_button_unchecked);
    }
  }
}
