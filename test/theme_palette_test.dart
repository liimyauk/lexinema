import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/theme/app_themes.dart';
import 'package:lexinema/theme/lexinema_colors.dart';
import 'package:lexinema/theme/tokens.dart';

/// Lexinema 4 层冷中性色板、语义色、排版 Token 与 `settings.themeMode` 求值。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    // 复位成暗色，避免静态 palette 影响同进程其它测试。
    LexinemaColors.configure(
      brightness: Brightness.dark,
      accent: LexinemaColors.accentFallback,
    );
  });

  group('Lexinema 4 层中性色板与 3 级文字层级', () {
    const light = LexinemaPalette.light;
    const dark = LexinemaPalette.dark;

    test('亮色：L0 白 / L1 #F5F6F8 / L2 #EEEFF2 / L3 #E4E6EB 与 #1D1D1F 透明度', () {
      expect(light.background, const Color(0xFFFFFFFF));
      expect(light.sidebar, const Color(0xFFF5F6F8));
      expect(light.card, const Color(0xFFEEEFF2));
      expect(light.cardHover, const Color(0xFFE4E6EB));
      expect(light.selected, const Color(0xFFE2ECFC));
      expect(light.selectedForeground, const Color(0xFF1A5CD3));
      expect(light.sidebarText, const Color(0xFF465368));
      expect(light.tabContainer, const Color(0xFFF5F6F8));
      expect(light.tabSelected, const Color(0xFFE4E6EB));
      expect(light.textPrimary, const Color(0xEB1D1D1F));
      expect(light.textSecondary, const Color(0x991D1D1F));
      expect(light.textTertiary, const Color(0x611D1D1F));
    });

    test('暗色：冷中性 L0-L3 统一表面与白色 3 级透明度', () {
      expect(dark.background, const Color(0xFF121215));
      expect(dark.sidebar, const Color(0xFF1A1A1F));
      expect(dark.card, const Color(0xFF222228));
      expect(dark.selected, const Color(0xFF2C2C33));
      expect(dark.selectedForeground, const Color(0xEBFFFFFF));
      expect(dark.settingsCard, const Color(0xFF222228));
      expect(dark.settingsBackground, const Color(0xFF121215));
      expect(dark.textPrimary, const Color(0xEBFFFFFF));
      expect(dark.textSecondary, const Color(0x99FFFFFF));
      expect(dark.textTertiary, const Color(0x61FFFFFF));
    });

    test('语义色、荧光笔色与 Token 定义完备', () {
      expect(LexinemaColors.success, const Color(0xFF30D158));
      expect(LexinemaColors.warning, const Color(0xFFFF9F0A));
      expect(LexinemaColors.danger, const Color(0xFFFF453A));
      expect(LexinemaColors.marker, const Color(0xFFFFD60A));
      expect(LexType.display.fontSize, 30);
      expect(LexType.title.fontSize, 20);
      expect(LexType.headline.fontSize, 15);
      expect(LexType.body.fontSize, 13);
      expect(LexType.footnote.fontSize, 12);
      expect(LexType.caption.fontSize, 11);
      expect(LexSpace.gutter, 28.0);
      expect(LexMotion.fast, const Duration(milliseconds: 120));
      expect(LexMotion.base, const Duration(milliseconds: 200));
      expect(LexMotion.slow, const Duration(milliseconds: 360));
    });
  });

  group('configure / getter 切换与卡片悬停', () {
    test('亮色配置后读到亮色；accent 跟随设置；textTertiary 跟随主题', () {
      const purple = Color(0xFFBF5AF2);
      LexinemaColors.configure(brightness: Brightness.light, accent: purple);
      expect(LexinemaColors.isLight, isTrue);
      expect(LexinemaColors.background, LexinemaPalette.light.background);
      expect(LexinemaColors.sidebar, LexinemaPalette.light.sidebar);
      expect(LexinemaColors.settingsCard, LexinemaPalette.light.settingsCard);
      expect(LexinemaColors.textTertiary, LexinemaPalette.light.textTertiary);
      expect(LexinemaColors.accent, purple);

      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: LexinemaColors.accentFallback,
      );
      expect(LexinemaColors.isLight, isFalse);
      expect(LexinemaColors.background, LexinemaPalette.dark.background);
      expect(LexinemaColors.textTertiary, LexinemaPalette.dark.textTertiary);
    });

    test('播放器浮层固定冷中性暗色；Classic 卡片悬停无阴影', () {
      LexinemaColors.configure(brightness: Brightness.light, accent: Colors.blue);
      expect(LexinemaColors.overlayCard, const Color(0xFF222228));
      expect(LexinemaColors.overlaySidebar, const Color(0xFF1A1A1F));
      expect(LexinemaColors.overlayTextPrimary, const Color(0xEBFFFFFF));
      expect(LexinemaColors.overlayTrackOff, const Color(0xFF3A3A44));
      expect(LexinemaColors.cardBorderWidth, 0.5);
      expect(LexinemaColors.cardHoverShadows(hovered: true), isNotEmpty);

      LexinemaColors.configure(
        brightness: Brightness.dark,
        accent: LexinemaColors.accentFallback,
        interfaceStyle: InterfaceStyle.classic,
      );
      expect(LexinemaColors.cardBorderWidth, 1.0);
      expect(LexinemaColors.cardHoverShadows(hovered: true), isEmpty);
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
      expect(dark.scaffoldBackgroundColor, const Color(0xFF121215));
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
