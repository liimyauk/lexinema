import 'package:flutter/material.dart';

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

  /// 暗色下的强调色兜底（亮色由 `settings.accentColor` 提供）。
  static const Color accentFallback = Color(0xFF4C8DFF);

  /// 当前配色（测试可直接断言亮/暗两套）。
  static LexinemaPalette get palette => _palette;

  /// 当前是否亮色（内容页 key 用它强制 const 页面重建）。
  static bool get isLight => identical(_palette, LexinemaPalette.light);

  /// 由两个 MaterialApp 在 build 首行调用（幂等）。
  static void configure({
    required Brightness brightness,
    required Color accent,
  }) {
    _palette = LexinemaPalette.of(brightness);
    _accent = accent;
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
