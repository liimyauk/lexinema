import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/theme/app_themes.dart';
import 'package:lexinema/theme/lexinema_colors.dart';

/// P9 · 亮色主题：色板契约、主题装配与 `settings.themeMode` 求值。
///
/// 亮色取值全部来自 2026-10-18 原版真机亮色截图采样
/// （`analysis/ui_orig_main_light.png`、`analysis/ui_orig_settings_light.png`）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    // 复位成暗色，避免静态 palette 影响同进程其它测试。
    LexinemaColors.configure(
      brightness: Brightness.dark,
      accent: LexinemaColors.accentFallback,
    );
  });

  group('亮色色板（原版真机采样）', () {
    const light = LexinemaPalette.light;

    test('主窗口：内容白 / 侧栏浅灰 / 选中浅蓝 + 深蓝前景', () {
      expect(light.background, const Color(0xFFFFFFFF));
      expect(light.sidebar, const Color(0xFFF3F5F8));
      expect(light.selected, const Color(0xFFE2ECFC));
      expect(light.selectedForeground, const Color(0xFF1A5CD3));
      expect(light.sidebarText, const Color(0xFF465368));
      expect(light.tabContainer, const Color(0xFFF7F7F8));
      expect(light.tabSelected, const Color(0xFFD8D8DC));
      expect(light.tabUnselectedText, const Color(0xFF636363));
    });

    test('设置窗口：窗口底 #F5F5F7 / 卡片白 / 导航与分段', () {
      expect(light.settingsBackground, const Color(0xFFF5F5F7));
      expect(light.settingsNav, const Color(0xFFF2F2F4));
      expect(light.settingsCard, const Color(0xFFFFFFFF));
      expect(light.settingsSegment, const Color(0xFFFFFFFF));
      expect(light.settingsRowTitle, const Color(0xFF1D1D1F));
      expect(light.settingsRowHint, const Color(0xFF8A8A8E));
      expect(light.settingsNavText, const Color(0xFF1D1D1F));
      expect(light.settingsNavSelectedText, const Color(0xFF1D1D1F));
    });

    test('暗色仍是原采样值（P9 不回归）', () {
      const dark = LexinemaPalette.dark;
      expect(dark.background, const Color(0xFF1B1B1D));
      expect(dark.sidebar, const Color(0xFF2A2928));
      expect(dark.selected, const Color(0xFF494746));
      expect(dark.selectedForeground, const Color(0xFFF2F2F2));
      expect(dark.settingsCard, const Color(0xFF252528));
    });
  });

  group('configure / getter 切换', () {
    test('亮色配置后 150+ 调用点读到的都是亮色；accent 跟随设置', () {
      const purple = Color(0xFFBF5AF2);
      LexinemaColors.configure(brightness: Brightness.light, accent: purple);
      expect(LexinemaColors.isLight, isTrue);
      expect(LexinemaColors.background, LexinemaPalette.light.background);
      expect(LexinemaColors.sidebar, LexinemaPalette.light.sidebar);
      expect(LexinemaColors.settingsCard, LexinemaPalette.light.settingsCard);
      expect(LexinemaColors.accent, purple);

      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: LexinemaColors.accentFallback,
      );
      expect(LexinemaColors.isLight, isFalse);
      expect(LexinemaColors.background, LexinemaPalette.dark.background);
    });

    test('播放器浮层固定暗色（原版亮色主题下播放器仍是暗色渐变）', () {
      LexinemaColors.configure(brightness: Brightness.light, accent: Colors.blue);
      expect(LexinemaColors.overlayCard, const Color(0xFF232226));
      expect(LexinemaColors.overlaySidebar, const Color(0xFF2A2928));
      expect(LexinemaColors.overlayTextPrimary, const Color(0xFFF2F2F2));
      expect(LexinemaColors.overlayTrackOff, const Color(0xFF3F3F42));
    });
  });

  group('主题装配与 themeMode 求值', () {
    test('buildLexinemaTheme 按目标亮度取背景/分隔线', () {
      const accent = Color(0xFF0A84FF);
      final light = buildLexinemaTheme(Brightness.light, accent);
      final dark = buildLexinemaTheme(Brightness.dark, accent);
      expect(light.brightness, Brightness.light);
      expect(light.scaffoldBackgroundColor, const Color(0xFFFFFFFF));
      expect(light.dividerColor, const Color(0xFFE5E5E7));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF1B1B1D));
      expect(dark.dividerColor, const Color(0x14FFFFFF));
    });

    test('settings.themeMode → 实际亮度；system 跟随平台', () {
      expect(resolvedBrightness(AppThemeMode.light), Brightness.light);
      expect(resolvedBrightness(AppThemeMode.dark), Brightness.dark);
      expect(
        resolvedBrightness(AppThemeMode.system),
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
      );
    });
  });
}
