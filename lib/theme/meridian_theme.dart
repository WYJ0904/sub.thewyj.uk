import 'package:material_ui/material_ui.dart';

import '../models/ui_preferences.dart' show MotionPreference;

part 'meridian_motion.dart';

/// TheWYJ 「经纬 · Meridian」设计系统令牌（浅色 / 深色双主题）。
/// 严格克制：无装饰性渐变、无霓虹发光、无胶囊按钮，圆角上限 10px。
@immutable
class MeridianColors extends ThemeExtension<MeridianColors> {
  const MeridianColors({
    required this.brightness,
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.surfaceSubtle,
    required this.surfaceRaised,
    required this.hairline,
    required this.hairlineStrong,
    required this.ink,
    required this.inkBody,
    required this.inkMuted,
    required this.inkDisabled,
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
    required this.ok,
    required this.okSoft,
    required this.warn,
    required this.warnSoft,
    required this.danger,
    required this.dangerSoft,
    required this.offline,
    required this.uploadLine,
    required this.globeShadow,
  });

  final Brightness brightness;
  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color surfaceSubtle;
  final Color surfaceRaised;
  final Color hairline;
  final Color hairlineStrong;
  final Color ink;
  final Color inkBody;
  final Color inkMuted;
  final Color inkDisabled;
  final Color accent;
  final Color accentSoft;
  final Color onAccent;
  final Color ok;
  final Color okSoft;
  final Color warn;
  final Color warnSoft;
  final Color danger;
  final Color dangerSoft;
  final Color offline;
  final Color uploadLine;
  final Color globeShadow;

  bool get isDark => brightness == Brightness.dark;

  static const light = MeridianColors(
    brightness: Brightness.light,
    canvas: Color(0xFFFFFFFF),
    sidebar: Color(0xFFF5F5F7),
    surface: Color(0xFFFFFFFF),
    surfaceSubtle: Color(0xFFF5F5F7),
    surfaceRaised: Color(0xFFE7E7EB),
    hairline: Color(0xFFE6E6E8),
    hairlineStrong: Color(0xFFC7CDD8),
    ink: Color(0xFF1D1D1F),
    inkBody: Color(0xFF343437),
    inkMuted: Color(0xFF65656D),
    inkDisabled: Color(0xFF9CA3AF),
    accent: Color(0xFF0F5CD6),
    accentSoft: Color(0xFFE8F0FC),
    onAccent: Color(0xFFFFFFFF),
    ok: Color(0xFF157A4B),
    okSoft: Color(0xFFE6F5EE),
    warn: Color(0xFF945700),
    warnSoft: Color(0xFFFDF3E3),
    danger: Color(0xFFC2352B),
    dangerSoft: Color(0xFFFBEAE9),
    offline: Color(0xFF5E6470),
    uploadLine: Color(0xFF64748B),
    globeShadow: Color(0x28111827),
  );

  static const dark = MeridianColors(
    brightness: Brightness.dark,
    canvas: Color(0xFF010102),
    sidebar: Color(0xFF0F1011),
    surface: Color(0xFF141516),
    surfaceSubtle: Color(0xFF18191A),
    surfaceRaised: Color(0xFF26272A),
    hairline: Color(0xFF23252A),
    hairlineStrong: Color(0xFF34343A),
    ink: Color(0xFFF7F8F8),
    inkBody: Color(0xFFD0D6E0),
    inkMuted: Color(0xFF9EA1A9),
    inkDisabled: Color(0xFF505766),
    accent: Color(0xFF4B91FF),
    accentSoft: Color(0xFF162640),
    onAccent: Color(0xFF08111F),
    ok: Color(0xFF38C182),
    okSoft: Color(0xFF11281E),
    warn: Color(0xFFE5A93C),
    warnSoft: Color(0xFF2B2110),
    danger: Color(0xFFEE6055),
    dangerSoft: Color(0xFF2E1615),
    offline: Color(0xFF8C94A3),
    uploadLine: Color(0xFF94A3B8),
    globeShadow: Color(0x66000000),
  );

  static MeridianColors of(BuildContext context) {
    return Theme.of(context).extension<MeridianColors>() ??
        (Theme.of(context).brightness == Brightness.dark ? dark : light);
  }

  @override
  MeridianColors copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? sidebar,
    Color? surface,
    Color? surfaceSubtle,
    Color? surfaceRaised,
    Color? hairline,
    Color? hairlineStrong,
    Color? ink,
    Color? inkBody,
    Color? inkMuted,
    Color? inkDisabled,
    Color? accent,
    Color? accentSoft,
    Color? onAccent,
    Color? ok,
    Color? okSoft,
    Color? warn,
    Color? warnSoft,
    Color? danger,
    Color? dangerSoft,
    Color? offline,
    Color? uploadLine,
    Color? globeShadow,
  }) {
    return MeridianColors(
      brightness: brightness ?? this.brightness,
      canvas: canvas ?? this.canvas,
      sidebar: sidebar ?? this.sidebar,
      surface: surface ?? this.surface,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      hairline: hairline ?? this.hairline,
      hairlineStrong: hairlineStrong ?? this.hairlineStrong,
      ink: ink ?? this.ink,
      inkBody: inkBody ?? this.inkBody,
      inkMuted: inkMuted ?? this.inkMuted,
      inkDisabled: inkDisabled ?? this.inkDisabled,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      ok: ok ?? this.ok,
      okSoft: okSoft ?? this.okSoft,
      warn: warn ?? this.warn,
      warnSoft: warnSoft ?? this.warnSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      offline: offline ?? this.offline,
      uploadLine: uploadLine ?? this.uploadLine,
      globeShadow: globeShadow ?? this.globeShadow,
    );
  }

  @override
  MeridianColors lerp(ThemeExtension<MeridianColors>? other, double t) {
    if (other is! MeridianColors) return this;
    return MeridianColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceSubtle: Color.lerp(surfaceSubtle, other.surfaceSubtle, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      hairlineStrong: Color.lerp(hairlineStrong, other.hairlineStrong, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkBody: Color.lerp(inkBody, other.inkBody, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      inkDisabled: Color.lerp(inkDisabled, other.inkDisabled, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      okSoft: Color.lerp(okSoft, other.okSoft, t)!,
      warn: Color.lerp(warn, other.warn, t)!,
      warnSoft: Color.lerp(warnSoft, other.warnSoft, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      offline: Color.lerp(offline, other.offline, t)!,
      uploadLine: Color.lerp(uploadLine, other.uploadLine, t)!,
      globeShadow: Color.lerp(globeShadow, other.globeShadow, t)!,
    );
  }
}

/// 统一克制圆角常量（禁止 16px+ 及胶囊按钮）。
class MeridianRadii {
  const MeridianRadii._();

  static const double xs = 4;
  static const double sm = 6;
  static const double md = 8;
  static const double lg = 10;
}

/// 等宽遥测数值样式（开启 tabular-nums 防止跳动）。
TextStyle monoStyle(
  BuildContext context, {
  double size = 13,
  FontWeight weight = FontWeight.w400,
  Color? color,
  double? height,
  double letterSpacing = 0,
}) {
  final c = MeridianColors.of(context);
  return TextStyle(
    fontFamily: 'JetBrainsMono',
    fontSize: size,
    fontWeight: weight,
    color: color ?? c.ink,
    height: height,
    letterSpacing: letterSpacing,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

ThemeData buildMeridianTheme(MeridianColors colors) {
  final scheme = ColorScheme(
    brightness: colors.brightness,
    primary: colors.accent,
    onPrimary: colors.onAccent,
    secondary: colors.inkBody,
    onSecondary: colors.surface,
    error: colors.danger,
    onError: colors.isDark ? colors.onAccent : Colors.white,
    surface: colors.surface,
    onSurface: colors.ink,
  );

  return ThemeData(
    useMaterial3: true,
    fontFamilyFallback: const [
      'Segoe UI',
      'Microsoft YaHei UI',
      'Roboto',
      'Noto Sans CJK SC',
    ],
    brightness: colors.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: colors.canvas,
    canvasColor: colors.canvas,
    dividerColor: colors.hairline,
    splashFactory: const _MeridianPressFactory(),
    splashColor: colors.ink.withValues(alpha: .09),
    highlightColor: colors.surfaceRaised.withValues(alpha: 0.45),
    hoverColor: colors.surfaceSubtle,
    extensions: [colors],
    textTheme: TextTheme(
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: colors.ink,
        height: 1.33,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        color: colors.ink,
        height: 1.35,
      ),
      titleSmall: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        color: colors.ink,
        height: 1.38,
      ),
      bodyMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        color: colors.inkBody,
        height: 1.42,
      ),
      bodySmall: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w400,
        color: colors.inkMuted,
        height: 1.38,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: colors.inkMuted,
        height: 1.33,
      ),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        color: colors.inkMuted,
        letterSpacing: 0.1,
        height: 1.28,
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(3),
      thumbColor: WidgetStatePropertyAll(
        colors.hairlineStrong.withValues(alpha: 0.7),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return colors.inkDisabled;
        if (states.contains(WidgetState.selected)) return colors.onAccent;
        return colors.inkMuted;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return colors.surfaceSubtle;
        if (states.contains(WidgetState.selected)) return colors.accent;
        return colors.surfaceRaised;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.transparent;
        return colors.hairlineStrong;
      }),
      trackOutlineWidth: const WidgetStatePropertyAll(1),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: colors.accent,
      inactiveTrackColor: colors.hairlineStrong,
      thumbColor: colors.accent,
      overlayColor: colors.accent.withValues(alpha: 0.14),
      trackHeight: 3,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(MeridianRadii.lg),
        side: BorderSide(color: colors.hairlineStrong, width: 1),
      ),
      titleTextStyle: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: colors.ink,
      ),
      contentTextStyle: TextStyle(
        fontSize: 13,
        color: colors.inkBody,
        height: 1.4,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: Colors.black.withValues(
        alpha: colors.isDark ? 0.56 : 0.34,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: colors.ink,
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
      ),
      textStyle: TextStyle(fontSize: 11.5, color: colors.canvas),
      waitDuration: const Duration(milliseconds: 350),
    ),
    dividerTheme: DividerThemeData(
      color: colors.hairline,
      thickness: 1,
      space: 1,
    ),
  );
}

abstract final class MeridianMotion {
  static const reducedFeedback = Duration(milliseconds: 120);
  static Duration themeDuration(MotionPreference level) => switch (level) {
    MotionPreference.full => kThemeAnimationDuration,
    MotionPreference.reduced => reducedFeedback,
    MotionPreference.off => Duration.zero,
  };
  static const feedback = Duration(milliseconds: 140);
  static const modal = Duration(milliseconds: 150);
  static const layout = Duration(milliseconds: 180);
  static const curve = Curves.easeOutCubic;
  static Duration duration(BuildContext context, [Duration base = feedback]) =>
      switch (MeridianMotionScope.of(context)) {
        MotionPreference.off => Duration.zero,
        MotionPreference.reduced => reducedFeedback < base ? reducedFeedback : base,
        MotionPreference.full => base,
      };
}
