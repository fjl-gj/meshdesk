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

  bool get isDark => bg.computeLuminance() < .4;
  Color get canvas => isDark ? bg : surface;
  Color get blue => isDark ? const Color(0xff99baff) : const Color(0xff356bd4);
  Color get amber => isDark ? const Color(0xffffbb7c) : const Color(0xffac580f);
  Color get lavender => isDark ? const Color(0xff30284b) : const Color(0xffefeaff);
  Color get mint => isDark ? const Color(0xff173d36) : const Color(0xffd7f8ee);
  Color get solid => isDark ? brandEnd : brandStart;
  LinearGradient get panelWash => LinearGradient(
    colors: [surface, lavender],
    begin: Alignment.centerLeft,
    end: Alignment.bottomRight,
  );

  static const dark = AppPalette(
    bg: Color(0xff111115),
    surface: Color(0xff1c1c24),
    surfaceElevated: Color(0xff25252f),
    border: Color(0xff30303b),
    textPrimary: Color(0xfff6f5fa),
    textSecondary: Color(0xffa9a9ba),
    brandStart: Color(0xffbbabff),
    brandEnd: Color(0xff6746de),
    directAccent: Color(0xff60d5bb),
    onlineGreen: Color(0xff6be3ba),
    danger: Color(0xffff808e),
  );

  static const light = AppPalette(
    bg: Color(0xfff6f7fb),
    surface: Color(0xffffffff),
    surfaceElevated: Color(0xfff1f2f6),
    border: Color(0xffe5e5ef),
    textPrimary: Color(0xff181821),
    textSecondary: Color(0xff656574),
    brandStart: Color(0xff6545d9),
    brandEnd: Color(0xff5033c5),
    directAccent: Color(0xff087868),
    onlineGreen: Color(0xff09765a),
    danger: Color(0xffc53346),
  );

  LinearGradient get brandGradient => LinearGradient(
    colors: [isDark ? const Color(0xff7957ee) : brandStart, brandEnd],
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
  AppPalette get palette => Theme.of(this).extension<AppPalette>() ?? AppPalette.dark;

  // The shell lays out its navigation bar separately. Only reserve list breathing room.
  double get dockInset => MediaQuery.paddingOf(this).bottom + 12;
}

abstract final class AppLayout {
  static const double page = 16, group = 16, inline = 8, tileGap = 12;
  static const double panelRadius = 20, inputRadius = 14, sheetRadius = 26;
  static const double target = 48;
  static const title = TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.w600);
  static const item = TextStyle(fontSize: 15, height: 1.45, fontWeight: FontWeight.w500);
  static const detail = TextStyle(fontSize: 13, height: 1.45);
  static const section = TextStyle(fontSize: 13, height: 1.45, fontWeight: FontWeight.w600);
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

  static ShadThemeData shadDark() => _shad(AppPalette.dark);
  static ShadThemeData shadLight() => _shad(AppPalette.light);

  static ShadThemeData _shad(AppPalette p) {
    final base = p.isDark ? const ShadZincColorScheme.dark() : const ShadZincColorScheme.light();
    return ShadThemeData(
      brightness: p.isDark ? Brightness.dark : Brightness.light,
      radius: BorderRadius.circular(AppLayout.inputRadius),
      colorScheme: base.copyWith(
        background: p.bg,
        foreground: p.textPrimary,
        card: p.surface,
        cardForeground: p.textPrimary,
        popover: p.surface,
        popoverForeground: p.textPrimary,
        primary: p.solid,
        primaryForeground: Colors.white,
        secondary: p.surfaceElevated,
        secondaryForeground: p.textPrimary,
        muted: p.surfaceElevated,
        mutedForeground: p.textSecondary,
        accent: p.lavender,
        accentForeground: p.textPrimary,
        border: p.border,
        input: p.border,
        ring: p.brandStart,
      ),
      textTheme: _shadTextTheme(),
    );
  }

  static ThemeData _build(AppPalette p, Brightness brightness) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: p.brandStart,
      onPrimary: p.isDark ? p.bg : Colors.white,
      secondary: p.directAccent,
      onSecondary: p.isDark ? p.bg : Colors.white,
      error: p.danger,
      onError: p.isDark ? p.bg : Colors.white,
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
      dividerColor: p.border,
      dividerTheme: DividerThemeData(color: p.border, thickness: .8),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppLayout.sheetRadius)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppLayout.panelRadius)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.border),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: p.textSecondary,
        textColor: p.textPrimary,
        selectedColor: p.brandStart,
        selectedTileColor: p.lavender,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: p.brandStart,
        selectionColor: p.brandStart.withValues(alpha: .22),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: p.textPrimary,
        elevation: 0,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontFamily: 'Inter',
          fontFamilyFallback: fontFallback,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: brightness == Brightness.dark ? p.brandEnd : p.brandStart,
          foregroundColor: Colors.white,
          minimumSize: const Size(AppLayout.target, AppLayout.target),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppLayout.inputRadius)),
          textStyle: AppLayout.item.copyWith(fontFamily: 'Inter', fontFamilyFallback: fontFallback),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceElevated,
        labelStyle: TextStyle(color: p.textSecondary, fontSize: 14),
        hintStyle: TextStyle(color: p.textSecondary),
        errorMaxLines: 4,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppLayout.inputRadius),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppLayout.inputRadius),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppLayout.inputRadius),
          borderSide: BorderSide(color: p.brandStart, width: 1.5),
        ),
      ),
    );
  }
}
