import 'package:flutter/material.dart';

import '../models/app_settings.dart';

/// 一套界面配色（亮/暗各一份）。
///
/// 色值证据（原版真机截图逐像素采样，不做主观估计）：
/// * 暗色：2026-10-16 主窗口 / 设置窗口采样（历史值，沿用）。
/// * 亮色：**2026-10-18 P9 原版真机亮色取证**
///   （`analysis/ui_orig_main_light.png`、`ui_orig_settings_light.png`）：
///   - 内容区 `#FFFFFF`；侧栏 `#F3F5F8`；侧栏选中块 `#E2ECFC`；
///     侧栏选中文字/图标 `#1A5CD3`；未选中文字 `#465368`（侧栏 vibrancy 的蓝灰）；
///   - tab 容器 `#F7F7F8`、选中 tab `#D8D8DC`、未选中文字 `#636363`；
///   - 设置窗口：窗口底 `#F5F5F7`、左导航 `#F2F2F4`、导航选中块 `#D8D8DC`、
///     导航文字 `#1D1D1F`、卡片 `#FFFFFF`、分段容器 `#FFFFFF`；
///   - 正文 `#1D1D1F`、次要文字 `#636366`、分隔线 `#E5E5E7`。
///
/// 播放器浮层不走这套配色：原版亮色主题下真机确认播放器仍是暗色渐变 + 白控件
/// （`analysis/ui_orig_player_light.png`），见 [LexinemaColors.overlayCard] 等常量。
class LexinemaPalette {
  const LexinemaPalette({
    required this.background,
    required this.sidebar,
    required this.selected,
    required this.selectedForeground,
    required this.tabSelected,
    required this.tabContainer,
    required this.tabUnselectedText,
    required this.card,
    required this.cardHover,
    required this.textPrimary,
    required this.textSecondary,
    required this.divider,
    required this.sidebarText,
    required this.settingsNav,
    required this.settingsSeparator,
    required this.settingsCard,
    required this.settingsRowTitle,
    required this.settingsRowHint,
    required this.settingsSegment,
    required this.settingsSegmentBorder,
    required this.settingsBackground,
    required this.settingsNavText,
    required this.settingsNavSelectedText,
  });

  final Color background;
  final Color sidebar;
  final Color selected;
  final Color selectedForeground;
  final Color tabSelected;
  final Color tabContainer;
  final Color tabUnselectedText;
  final Color card;
  final Color cardHover;
  final Color textPrimary;
  final Color textSecondary;
  final Color divider;
  final Color sidebarText;
  final Color settingsNav;
  final Color settingsSeparator;
  final Color settingsCard;
  final Color settingsRowTitle;
  final Color settingsRowHint;
  final Color settingsSegment;
  final Color settingsSegmentBorder;
  final Color settingsBackground;
  final Color settingsNavText;
  final Color settingsNavSelectedText;

  static const LexinemaPalette dark = LexinemaPalette(
    background: Color(0xFF1B1B1D),
    sidebar: Color(0xFF2A2928),
    selected: Color(0xFF494746),
    selectedForeground: Color(0xFFF2F2F2),
    tabSelected: Color(0xFF3A3A3E),
    tabContainer: Color(0xFF252528),
    tabUnselectedText: Color(0xFFBEBEBF),
    card: Color(0xFF232226),
    cardHover: Color(0xFF2C2B2F),
    textPrimary: Color(0xFFF2F2F2),
    textSecondary: Color(0xFF9A9A9E),
    divider: Color(0x14FFFFFF),
    sidebarText: Color(0xFF9A9A9E),
    settingsNav: Color(0xFF1E1E20),
    settingsSeparator: Color(0xFF373738),
    settingsCard: Color(0xFF252528),
    settingsRowTitle: Color(0xFFF5F5F7),
    settingsRowHint: Color(0xFF858587),
    settingsSegment: Color(0xFF2D2D2F),
    settingsSegmentBorder: Color(0x00000000),
    settingsBackground: Color(0xFF1B1B1D),
    settingsNavText: Color(0xFF858587),
    settingsNavSelectedText: Color(0xFFF5F5F7),
  );

  static const LexinemaPalette light = LexinemaPalette(
    background: Color(0xFFFFFFFF),
    sidebar: Color(0xFFF3F5F8),
    selected: Color(0xFFE2ECFC),
    selectedForeground: Color(0xFF1A5CD3),
    tabSelected: Color(0xFFD8D8DC),
    tabContainer: Color(0xFFF7F7F8),
    tabUnselectedText: Color(0xFF636363),
    card: Color(0xFFF2F2F7),
    cardHover: Color(0xFFE9E9EF),
    textPrimary: Color(0xFF1D1D1F),
    textSecondary: Color(0xFF636366),
    divider: Color(0xFFE5E5E7),
    sidebarText: Color(0xFF465368),
    settingsNav: Color(0xFFF2F2F4),
    settingsSeparator: Color(0xFFE1E1E3),
    settingsCard: Color(0xFFFFFFFF),
    settingsRowTitle: Color(0xFF1D1D1F),
    settingsRowHint: Color(0xFF8A8A8E),
    settingsSegment: Color(0xFFFFFFFF),
    // 原版亮色分段控件有 1px 描边（截图 #D7D8DA），暗色容器本身就是填充块。
    settingsSegmentBorder: Color(0xFFD7D8DA),
    settingsBackground: Color(0xFFF5F5F7),
    settingsNavText: Color(0xFF1D1D1F),
    settingsNavSelectedText: Color(0xFF1D1D1F),
  );

  static LexinemaPalette of(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;
}

/// 对齐原版 `theme/lexinema_colors.dart` 的命名位置。
///
/// 取值随 `settings.themeMode` / `settings.accentColor` 切换：主窗口与子窗口的
/// MaterialApp 在 build 首行调用 [configure]。用静态 getter 而不是
/// `ThemeExtension`，让既有 150+ 处 `LexinemaColors.xxx` 调用点零改动
/// （与 `S` 本地化门面同一策略）；重绘由 `AppState` 通知 + 内容页 key 保证。
class LexinemaColors {
  LexinemaColors._();

  static LexinemaPalette _palette = LexinemaPalette.dark;
  static Color _accent = accentFallback;
  static InterfaceStyle _interfaceStyle = InterfaceStyle.liquidGlass;

  /// 暗色下的强调色兜底（亮色由 `settings.accentColor` 提供）。
  static const Color accentFallback = Color(0xFF4C8DFF);

  /// 当前配色（测试可直接断言亮/暗两套）。
  static LexinemaPalette get palette => _palette;

  /// 当前是否亮色（内容页 key 用它强制 const 页面重建）。
  static bool get isLight => identical(_palette, LexinemaPalette.light);

  /// 当前界面风格（液态玻璃 / 毛玻璃 / 经典简约）。
  static InterfaceStyle get interfaceStyle => _interfaceStyle;

  static bool get isLiquidGlass =>
      _interfaceStyle == InterfaceStyle.liquidGlass;
  static bool get isFrostedGlass =>
      _interfaceStyle == InterfaceStyle.frostedGlass;
  static bool get isClassic => _interfaceStyle == InterfaceStyle.classic;

  /// 浮层与胶囊模糊强度（Classic=0，Frosted=14，LiquidGlass=24）。
  static double get glassBlurSigma => switch (_interfaceStyle) {
        InterfaceStyle.liquidGlass => 24.0,
        InterfaceStyle.frostedGlass => 14.0,
        InterfaceStyle.classic => 0.0,
      };

  /// 通用面板圆角（侧边栏岛 / 设置分组卡 / 展开面板 / 弹窗）。
  static double get panelRadius => switch (_interfaceStyle) {
        InterfaceStyle.liquidGlass => 18.0,
        InterfaceStyle.frostedGlass => 13.0,
        InterfaceStyle.classic => 8.0,
      };

  /// 悬浮胶囊/搜索栏/分段底槽圆角。
  static double get pillRadius => switch (_interfaceStyle) {
        InterfaceStyle.liquidGlass => 22.0,
        InterfaceStyle.frostedGlass => 13.0,
        InterfaceStyle.classic => 8.0,
      };

  /// 按钮/徽章/选中行圆角。
  static double get controlRadius => switch (_interfaceStyle) {
        InterfaceStyle.liquidGlass => 12.0,
        InterfaceStyle.frostedGlass => 9.0,
        InterfaceStyle.classic => 6.0,
      };

  /// 媒体卡片圆角。
  static double get cardRadius => switch (_interfaceStyle) {
        InterfaceStyle.liquidGlass => 14.0,
        InterfaceStyle.frostedGlass => 11.0,
        InterfaceStyle.classic => 7.0,
      };

  /// 悬浮胶囊/按钮表面底色（随界面风格与明暗主题变化）。
  static Color get glassSurface {
    if (_interfaceStyle == InterfaceStyle.classic) {
      return isLight
          ? const Color(0xF8F5F5F7)
          : const Color(0xF5252528);
    }
    if (_interfaceStyle == InterfaceStyle.frostedGlass) {
      return isLight
          ? Colors.white.withValues(alpha: 0.74)
          : const Color(0xFF232327).withValues(alpha: 0.74);
    }
    // Liquid Glass：更通透的高折射玻璃底色
    return isLight
        ? Colors.white.withValues(alpha: 0.56)
        : const Color(0xFF202026).withValues(alpha: 0.52);
  }

  /// 悬浮胶囊/按钮高光描边色（Retina 0.5pt 柔和发丝边，避免生硬亮白框）。
  static Color get glassBorder {
    if (_interfaceStyle == InterfaceStyle.classic) {
      return isLight ? const Color(0xFFDCDCE0) : const Color(0xFF3A3A3E);
    }
    if (isLight) {
      return const Color(0xFF0F172A).withValues(
        alpha: _interfaceStyle == InterfaceStyle.liquidGlass ? 0.065 : 0.08,
      );
    }
    return Colors.white.withValues(
      alpha: _interfaceStyle == InterfaceStyle.liquidGlass ? 0.11 : 0.08,
    );
  }

  /// 液态玻璃专属的顶部折射高光渐变（柔和微光，毛玻璃与经典简约返回 null）。
  static LinearGradient? get liquidSpecularGradient {
    if (!isLiquidGlass) return null;
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const [0.0, 0.28, 1.0],
      colors: isLight
          ? [
              Colors.white.withValues(alpha: 0.34),
              Colors.white.withValues(alpha: 0.06),
              Colors.white.withValues(alpha: 0.0),
            ]
          : [
              Colors.white.withValues(alpha: 0.09),
              Colors.white.withValues(alpha: 0.02),
              Colors.white.withValues(alpha: 0.0),
            ],
    );
  }

  /// 面板投影（Classic 无投影，Frosted 轻投影，LiquidGlass 柔和漫反射阴影）。
  static List<BoxShadow> get glassShadows {
    if (isClassic) return const [];
    if (isFrostedGlass) {
      return [
        BoxShadow(
          color: Colors.black.withValues(alpha: isLight ? 0.045 : 0.18),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
      ];
    }
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: isLight ? 0.06 : 0.30),
        blurRadius: 28,
        spreadRadius: -2,
        offset: const Offset(0, 10),
      ),
      BoxShadow(
        color: _accent.withValues(alpha: isLight ? 0.04 : 0.06),
        blurRadius: 20,
        spreadRadius: -6,
        offset: const Offset(0, 2),
      ),
    ];
  }

  /// 侧边栏表面色（主窗口与设置窗口左栏通用）。
  static Color get styledSidebarSurface {
    if (isClassic) return sidebar;
    if (isFrostedGlass) {
      return isLight
          ? const Color(0xFFF3F5F8).withValues(alpha: 0.86)
          : const Color(0xFF252528).withValues(alpha: 0.84);
    }
    return isLight
        ? const Color(0xFFF4F6FA).withValues(alpha: 0.78)
        : const Color(0xFF242429).withValues(alpha: 0.72);
  }

  /// 侧边栏选中项底色。
  static Color get styledSidebarSelected {
    if (isClassic) return selected;
    if (isFrostedGlass) {
      return isLight
          ? _accent.withValues(alpha: 0.13)
          : Colors.white.withValues(alpha: 0.13);
    }
    return isLight
        ? _accent.withValues(alpha: 0.17)
        : Colors.white.withValues(alpha: 0.18);
  }

  /// 设置分组卡片表面色。
  static Color get styledSettingsCard {
    if (isClassic) return settingsCard;
    if (isFrostedGlass) {
      return isLight
          ? Colors.white.withValues(alpha: 0.78)
          : const Color(0xFF27272C).withValues(alpha: 0.76);
    }
    return isLight
        ? Colors.white.withValues(alpha: 0.64)
        : const Color(0xFF26262E).withValues(alpha: 0.54);
  }

  /// 设置分段控件外框底色。
  static Color get styledSettingsSegment {
    if (isClassic) return settingsSegment;
    if (isFrostedGlass) {
      return isLight
          ? Colors.black.withValues(alpha: 0.05)
          : Colors.white.withValues(alpha: 0.07);
    }
    return isLight
        ? Colors.black.withValues(alpha: 0.06)
        : Colors.white.withValues(alpha: 0.09);
  }

  /// 播放器暗色浮层（底部栏 / 顶部工具胶囊 / HUD / 弹出面板）表面色。
  static Color get playerOverlaySurface {
    if (isClassic) return const Color(0xF0222225);
    if (isFrostedGlass) return const Color(0xBA1E1E22);
    return const Color(0x881A1A20);
  }

  /// 播放器暗色浮层描边色。
  static Color get playerOverlayBorder {
    if (isClassic) return const Color(0xFF3A3A3E);
    if (isFrostedGlass) return Colors.white.withValues(alpha: 0.09);
    return Colors.white.withValues(alpha: 0.13);
  }

  /// 播放器暗色浮层顶部折射高光渐变（仅 Liquid Glass）。
  static LinearGradient? get playerSpecularGradient {
    if (!isLiquidGlass) return null;
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const [0.0, 0.30, 1.0],
      colors: [
        Colors.white.withValues(alpha: 0.10),
        Colors.white.withValues(alpha: 0.02),
        Colors.transparent,
      ],
    );
  }

  /// 由两个 MaterialApp 在 build 首行调用（幂等）。
  static void configure({
    required Brightness brightness,
    required Color accent,
    InterfaceStyle interfaceStyle = InterfaceStyle.liquidGlass,
  }) {
    _palette = LexinemaPalette.of(brightness);
    _accent = accent;
    _interfaceStyle = interfaceStyle;
  }

  static Color get background => _palette.background;
  static Color get sidebar => _palette.sidebar;
  static Color get selected => _palette.selected;
  static Color get selectedForeground => _palette.selectedForeground;
  static Color get tabSelected => _palette.tabSelected;
  static Color get tabContainer => _palette.tabContainer;
  static Color get tabUnselectedText => _palette.tabUnselectedText;
  static Color get card => _palette.card;
  static Color get cardHover => _palette.cardHover;
  static Color get textPrimary => _palette.textPrimary;
  static Color get textSecondary => _palette.textSecondary;
  static Color get divider => _palette.divider;
  static Color get accent => _accent;
  static Color get sidebarText => _palette.sidebarText;
  static Color get settingsNav => _palette.settingsNav;
  static Color get settingsSeparator => _palette.settingsSeparator;
  static Color get settingsCard => _palette.settingsCard;
  static Color get settingsRowTitle => _palette.settingsRowTitle;
  static Color get settingsRowHint => _palette.settingsRowHint;
  static Color get settingsSegment => _palette.settingsSegment;
  static Color get settingsSegmentBorder => _palette.settingsSegmentBorder;
  static Color get settingsBackground => _palette.settingsBackground;
  static Color get settingsNavText => _palette.settingsNavText;
  static Color get settingsNavSelectedText => _palette.settingsNavSelectedText;

  // ══════════════════════ 播放器浮层（固定暗色） ══════════════════════
  // 原版亮色主题下播放器仍是暗色渐变 + 白控件（2026-10-18 真机取证）。
  static const Color overlayCard = Color(0xFF232226);
  static const Color overlaySidebar = Color(0xFF2A2928);
  static const Color overlaySelected = Color(0xFF494746);
  static const Color overlayTextPrimary = Color(0xFFF2F2F2);
  static const Color overlayTextSecondary = Color(0xFF9A9A9E);
  static const Color overlayDivider = Color(0x14FFFFFF);
  static const Color overlayTrackOff = Color(0xFF3F3F42);
  static const Color overlayThumbOff = Color(0xFF929294);

  /// 播放器浮层里的强调色（进度条 / 滑块 / 选中图标）。
  ///
  /// 2026-10-25 原版 1.1.1 真机截图逐像素采样：齿轮面板里音量滑块的滑块与
  /// 选中模式方块都是 `#1184FF`（＝系统蓝 `#0A84FF` 经截图色管偏移后的值，
  /// 与设置页开关同源）；播放器浮层不跟 `settings.accentColor`。
  static const Color overlayAccent = Color(0xFF0A84FF);

  /// 选中块底色（齿轮面板里高亮的播放模式方块，采样 `#3E4040`）。
  static const Color overlayChip = Color(0xFF3E4040);
}
