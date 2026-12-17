// lib/design/tokens.dart
//
// 设计令牌系统：全应用统一的视觉基础。
// 语义化命名，与具体 UI 解耦。暗/亮模式各一套完整定义，经 ThemeExtension
// 挂到 ThemeData 上，组件内统一用 `AppColors.of(context)` 取色，禁止散落硬编码。

import 'package:flutter/material.dart';

// ====== 颜色 ======

@immutable
class AppColors extends ThemeExtension<AppColors> {
  /// 页面底色（聊天区背景）。
  final Color background;

  /// 一级容器（顶栏、输入栏、卡片、抽屉）。
  final Color surface;

  /// 次级容器（输入框底、分组卡片内的块、chip）。
  final Color surfaceMuted;

  /// 品牌主色。
  final Color primary;
  final Color onPrimary;

  /// 主色的柔和底（选中态、tonal 按钮、图标底块）。
  final Color primarySoft;

  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  /// 我方气泡渐变（左上 → 右下）。
  final List<Color> bubbleMineGradient;
  final Color bubbleMineText;
  final Color bubbleOther;
  final Color bubbleOtherBorder;
  final Color bubbleOtherText;

  final Color error;
  final Color success;
  final Color warning;

  /// 工具调用提示色。
  final Color tool;

  final Color border;
  final Color divider;

  /// 代码块底色（对方气泡内）。
  final Color codeBg;

  /// 链接色（对方气泡内）。
  final Color link;

  const AppColors({
    required this.background,
    required this.surface,
    required this.surfaceMuted,
    required this.primary,
    required this.onPrimary,
    required this.primarySoft,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.bubbleMineGradient,
    required this.bubbleMineText,
    required this.bubbleOther,
    required this.bubbleOtherBorder,
    required this.bubbleOtherText,
    required this.error,
    required this.success,
    required this.warning,
    required this.tool,
    required this.border,
    required this.divider,
    required this.codeBg,
    required this.link,
  });

  static const light = AppColors(
    background: Color(0xFFF3F7F7),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFEAF1F1),
    primary: Color(0xFF006963),
    onPrimary: Colors.white,
    primarySoft: Color(0xFFDDF3EF),
    textPrimary: Color(0xFF142B31),
    textSecondary: Color(0xFF465D64),
    textTertiary: Color(0xFF586E74),
    bubbleMineGradient: [Color(0xFF10776F), Color(0xFF08645F)],
    bubbleMineText: Colors.white,
    bubbleOther: Color(0xFFFFFFFF),
    bubbleOtherBorder: Color(0xFFDFE9E8),
    bubbleOtherText: Color(0xFF142B31),
    error: Color(0xFFB4233B),
    success: Color(0xFF137347),
    warning: Color(0xFF955000),
    tool: Color(0xFF375B9A),
    border: Color(0xFFD4E0DF),
    divider: Color(0xFFE2EBEA),
    codeBg: Color(0xFFF0F5F6),
    link: Color(0xFF005FA3),
  );

  static const dark = AppColors(
    background: Color(0xFF0F171D),
    surface: Color(0xFF182329),
    surfaceMuted: Color(0xFF223239),
    primary: Color(0xFF80DFCF),
    onPrimary: Color(0xFF0B302E),
    primarySoft: Color(0xFF193F40),
    textPrimary: Color(0xFFE3EFF0),
    textSecondary: Color(0xFFB2C6C9),
    textTertiary: Color(0xFF9BAFB5),
    bubbleMineGradient: [Color(0xFF116E6B), Color(0xFF08645F)],
    bubbleMineText: Colors.white,
    bubbleOther: Color(0xFF19262D),
    bubbleOtherBorder: Color(0xFF2B3C43),
    bubbleOtherText: Color(0xFFE3EFF0),
    error: Color(0xFFFF9A9F),
    success: Color(0xFF74DFAD),
    warning: Color(0xFFFFC276),
    tool: Color(0xFFA3C5FF),
    border: Color(0xFF35474E),
    divider: Color(0xFF29393F),
    codeBg: Color(0xFF101B21),
    link: Color(0xFF96CFFF),
  );

  /// 从当前主题获取颜色集（主题未挂扩展时按亮度回退）。
  static AppColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  /// 按亮度直接取（无 BuildContext 的纯函数场景）。
  static AppColors forDark(bool isDark) => isDark ? dark : light;

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      background: l(background, other.background),
      surface: l(surface, other.surface),
      surfaceMuted: l(surfaceMuted, other.surfaceMuted),
      primary: l(primary, other.primary),
      onPrimary: l(onPrimary, other.onPrimary),
      primarySoft: l(primarySoft, other.primarySoft),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textTertiary: l(textTertiary, other.textTertiary),
      bubbleMineGradient: [
        l(bubbleMineGradient[0], other.bubbleMineGradient[0]),
        l(bubbleMineGradient[1], other.bubbleMineGradient[1]),
      ],
      bubbleMineText: l(bubbleMineText, other.bubbleMineText),
      bubbleOther: l(bubbleOther, other.bubbleOther),
      bubbleOtherBorder: l(bubbleOtherBorder, other.bubbleOtherBorder),
      bubbleOtherText: l(bubbleOtherText, other.bubbleOtherText),
      error: l(error, other.error),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      tool: l(tool, other.tool),
      border: l(border, other.border),
      divider: l(divider, other.divider),
      codeBg: l(codeBg, other.codeBg),
      link: l(link, other.link),
    );
  }
}

/// 头像配色：按名称哈希稳定取色，账户多时一眼可分。
const List<List<Color>> kAvatarGradients = [
  [Color(0xFF10776F), Color(0xFF08645F)],
  [Color(0xFF446398), Color(0xFF354E80)],
  [Color(0xFF25746C), Color(0xFF165F5A)],
  [Color(0xFFA25831), Color(0xFF884021)],
  [Color(0xFFA24E6C), Color(0xFF85395A)],
  [Color(0xFF765CA2), Color(0xFF57417D)],
];

List<Color> avatarGradientFor(String seed) {
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return kAvatarGradients[h % kAvatarGradients.length];
}

// ====== 间距 (4px 网格) ======

class AppSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xl2 = 24;
  static const double xl3 = 32;
}

// ====== 圆角 ======

class AppRadius {
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double bubble = 22;
  static const double bubbleTail = 8;
  static const double full = 999;
}

// ====== 阴影 ======

class AppShadows {
  static List<BoxShadow> card(bool isDark) => [
        BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, 4)),
      ];

  static List<BoxShadow> bubble(bool isDark) => isDark
      ? const []
      : [
          BoxShadow(
              color: const Color(0xFF142B31).withValues(alpha: 0.04),
              blurRadius: 6,
              offset: const Offset(0, 1)),
        ];

  static List<BoxShadow> mine(Color c) => [
        BoxShadow(
            color: c.withValues(alpha: 0.12),
            blurRadius: 10,
            offset: const Offset(0, 3)),
      ];

  static List<BoxShadow> fab(bool isDark) => [
        BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
            blurRadius: 14,
            offset: const Offset(0, 4)),
      ];
}

// ====== 字体 ======

class AppText {
  static const body = TextStyle(fontSize: 16, height: 1.6);
  static const caption = TextStyle(fontSize: 12, height: 1.3);
  static const captionMono =
      TextStyle(fontSize: 12, height: 1.45, fontFamily: 'monospace');
  static const title = TextStyle(fontSize: 16, fontWeight: FontWeight.w600);
  static TextStyle time(TextStyle base) =>
      base.copyWith(fontSize: 12, height: 1.3);
}

// ====== 动效 ======

class AppMotion {
  static const fast = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 220);
  static const curve = Curves.easeOutCubic;
}
