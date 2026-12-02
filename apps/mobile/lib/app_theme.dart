import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.bg,
    required this.surface,
    required this.surfaceElevated,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.brandStart,
    required this.brandEnd,
    required this.directAccent,
    required this.onlineGreen,
    required this.danger,
  });

  final Color bg;
  final Color surface;
  final Color surfaceElevated;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color brandStart;
  final Color brandEnd;
  final Color directAccent;
  final Color onlineGreen;
  final Color danger;

  static const dark = AppPalette(
    bg: Color(0xFF09090B),
    surface: Color(0xFF121215),
    surfaceElevated: Color(0xFF18181B),
    border: Color(0xFF27272A),
    textPrimary: Color(0xFFFAFAFA),
    textSecondary: Color(0xFFA1A1AA),
    brandStart: Color(0xFF3B82F6),
    brandEnd: Color(0xFF2563EB),
    directAccent: Color(0xFF10B981),
    onlineGreen: Color(0xFF22C55E),
    danger: Color(0xFFEF4444),
  );

  static const light = AppPalette(
    bg: Color(0xFFF8F8FA),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF4F4F5),
    border: Color(0xFFE4E4E7),
    textPrimary: Color(0xFF09090B),
    textSecondary: Color(0xFF71717A),
    brandStart: Color(0xFF2563EB),
    brandEnd: Color(0xFF1D4ED8),
    directAccent: Color(0xFF059669),
    onlineGreen: Color(0xFF16A34A),
    danger: Color(0xFFDC2626),
  );

  LinearGradient get brandGradient => LinearGradient(
        colors: [brandStart, brandEnd],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  @override
  AppPalette copyWith() => this;

  @override
  AppPalette lerp(AppPalette? other, double t) {
    if (other == null) return this;
    return AppPalette(
      bg: Color.lerp(bg, other.bg, t) ?? bg,
      surface: Color.lerp(surface, other.surface, t) ?? surface,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t) ?? surfaceElevated,
      border: Color.lerp(border, other.border, t) ?? border,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      brandStart: Color.lerp(brandStart, other.brandStart, t) ?? brandStart,
      brandEnd: Color.lerp(brandEnd, other.brandEnd, t) ?? brandEnd,
      directAccent: Color.lerp(directAccent, other.directAccent, t) ?? directAccent,
      onlineGreen: Color.lerp(onlineGreen, other.onlineGreen, t) ?? onlineGreen,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
    );
  }
}

extension AppPaletteX on BuildContext {
  AppPalette get palette =>
      Theme.of(this).extension<AppPalette>() ?? AppPalette.dark;
}

class AppTheme {
  static const monoFamily = 'JetBrainsMono';
  static const fontFallback = ['MiSans', 'sans-serif'];

  static ThemeData dark() => _build(AppPalette.dark, Brightness.dark);
  static ThemeData light() => _build(AppPalette.light, Brightness.light);

  static ShadTextTheme _shadTextTheme() => ShadTextTheme(
        family: 'Inter',
        p: const TextStyle(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
        small: const TextStyle(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
        muted: const TextStyle(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
        large: const TextStyle(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
        h4: const TextStyle(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
      );

  static ShadThemeData shadDark() => ShadThemeData(
        brightness: Brightness.dark,
        colorScheme: const ShadZincColorScheme.dark(),
        textTheme: _shadTextTheme(),
      );

  static ShadThemeData shadLight() => ShadThemeData(
        brightness: Brightness.light,
        colorScheme: const ShadZincColorScheme.light(),
        textTheme: _shadTextTheme(),
      );

  static ThemeData _build(AppPalette p, Brightness brightness) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: p.brandStart,
      onPrimary: Colors.white,
      secondary: p.directAccent,
      onSecondary: Colors.white,
      error: p.danger,
      onError: Colors.white,
      surface: p.surface,
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textSecondary,
      outline: p.border,
      outlineVariant: p.border,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: 'Inter',
      fontFamilyFallback: fontFallback,
      colorScheme: scheme,
      scaffoldBackgroundColor: p.bg,
      extensions: [p],
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: p.textPrimary,
        elevation: 0,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontFamily: 'Inter',
          fontFamilyFallback: fontFallback,
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceElevated,
        labelStyle: TextStyle(color: p.textSecondary, fontSize: 14),
        hintStyle: TextStyle(color: p.textSecondary.withValues(alpha: 0.65)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.brandStart, width: 1.5),
        ),
      ),
    );
  }
}
