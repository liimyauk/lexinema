import 'package:flutter/material.dart';

import '../models/app_settings.dart';
import 'lexinema_colors.dart';

/// 主题装配 —— 主窗口与各子窗口（设置/播放器/更新）共用同一套。
///
/// 主题由设置驱动：`settings.themeMode`（跟随系统/亮色/暗色）+
/// `settings.accentColor`（六色强调色）。对应原版「通用 → 外观」。
/// 多窗口体系下每个窗口各自持有一个 MaterialApp（同一 isolate、同一
/// AppState），主题取值保持一致。
ThemeData buildLexinemaTheme(Brightness brightness, Color accent) {
  // 按目标亮度取色板（不读全局 palette）：MaterialApp 会同时构建 theme/darkTheme，
  // 两套都必须各自正确。
  final palette = LexinemaPalette.of(brightness);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: palette.background,
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: brightness,
    ).copyWith(
      primary: accent,
      secondary: accent,
      surface: palette.background,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
    ),
    dividerColor: palette.divider,
    dialogTheme: DialogThemeData(
      backgroundColor: LexinemaColors.isClassic
          ? palette.settingsCard
          : Color.alphaBlend(
              LexinemaColors.glassSurface,
              palette.settingsCard,
            ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LexinemaColors.panelRadius),
        side: BorderSide(
          color: LexinemaColors.glassBorder,
          width: LexinemaColors.isClassic ? 1.0 : 0.6,
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: LexinemaColors.isClassic
          ? palette.settingsCard
          : Color.alphaBlend(
              LexinemaColors.glassSurface,
              palette.settingsCard,
            ),
      elevation: LexinemaColors.isClassic ? 2 : 10,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(LexinemaColors.controlRadius + 2),
        side: BorderSide(
          color: LexinemaColors.glassBorder,
          width: LexinemaColors.isClassic ? 1.0 : 0.6,
        ),
      ),
    ),
  );
}

/// `settings.themeMode` + 系统外观 → 实际亮度（`system` 跟随 macOS）。
Brightness resolvedBrightness(AppThemeMode mode) => switch (mode) {
      AppThemeMode.light => Brightness.light,
      AppThemeMode.dark => Brightness.dark,
      AppThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };

/// 主题模式映射（`AppThemeMode` → Material `ThemeMode`）。
ThemeMode materialThemeMode(AppThemeMode mode) => switch (mode) {
      AppThemeMode.system => ThemeMode.system,
      AppThemeMode.light => ThemeMode.light,
      AppThemeMode.dark => ThemeMode.dark,
    };
