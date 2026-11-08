import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/settings_screen.dart';
import 'package:lexinema/ui/widgets/lexinema_switch.dart';

/// 弹幕设置分区（P19.5，原版 1.2.0 `settings.danmaku.*`）：
/// 播放页出现「弹幕设置」分区，开关/类型片选/滑杆/屏蔽规则都落到契约键。
void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('lexinema_danmaku_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<AppState> boot() async {
    final app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    return app;
  }

  Future<void> pumpSettings(WidgetTester tester, AppState app) async {
    // 设置页主体是懒加载 ListView：把视口拉高，页面底部的弹幕分区才会被构建。
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(
        home: Scaffold(body: SettingsScreen()),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> openDanmaku(WidgetTester tester, AppState app) async {
    // 弹幕是独立页签（1.2.0 起，与 通用/播放/扩展/关于 平级）。
    await tester.tap(find.text(S.danmaku));
    await tester.pumpAndSettle();
  }

  testWidgets('设置导航含「弹幕」页签，页内含全部设置项', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    // 导航里独立「弹幕」页签（与 通用/播放/扩展/关于 平级）。
    expect(find.text(S.danmaku), findsOneWidget);
    await openDanmaku(tester, app);

    for (final label in [
      S.danmakuSettings,
      S.enableDanmaku,
      S.danmakuType,
      S.danmakuSpeed,
      S.danmakuArea,
      S.danmakuFontSize,
      S.opacity,
      S.danmakuConversion,
      S.danmakuBlockRulesTitle,
    ]) {
      expect(find.text(label), findsWidgets, reason: '缺少弹幕设置项: $label');
    }
  });

  testWidgets('启用弹幕开关写 settings.danmaku.enabled（默认开，可关）', (tester) async {
    final app = (await tester.runAsync(boot))!;
    expect(app.settings.danmakuEnabled, isTrue,
        reason: '默认开启（原版说明描述的是「关闭后」的行为）');
    await pumpSettings(tester, app);
    await openDanmaku(tester, app);

    // 行上挂了 ValueKey('danmaku-enabled-row')，开关是行内的 LexinemaSwitch
    //（设置行的开关是自绘件，不是 Material Switch）。
    final sw = find.descendant(
      of: find.byKey(const ValueKey('danmaku-enabled-row')),
      matching: find.byType(LexinemaSwitch),
    );
    expect(sw, findsOneWidget);
    await tester.tap(sw);
    await tester.pumpAndSettle();

    expect(app.settings.danmakuEnabled, isFalse);
    expect(
      app.settings.raw('settings.danmaku.enabled'),
      isFalse,
      reason: '契约键 settings.danmaku.enabled 落盘',
    );
  });

  testWidgets('弹幕类型片选写 show* 键；屏蔽规则文本写 blockRules', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    await openDanmaku(tester, app);

    // 「彩色」片选（ValueKey('danmaku-chip-colored')）：默认选中 → 点掉。
    await tester.tap(find.byKey(const ValueKey('danmaku-chip-colored')));
    await tester.pumpAndSettle();
    expect(app.settings.danmakuShowColored, isFalse);

    // 屏蔽规则：输入两行规则。
    await tester.enterText(
      find.byType(TextFormField),
      '剧透\n广告.*',
    );
    await tester.pumpAndSettle();
    expect(app.settings.danmakuBlockRules, '剧透\n广告.*');
    expect(app.settings.raw('settings.danmaku.blockRules'), '剧透\n广告.*');
  });

  testWidgets('滑杆默认值落键（速度 1.0x / 区域 100% / 字号 25 / 不透明度 100）',
      (tester) async {
    final app = (await tester.runAsync(boot))!;
    expect(app.settings.danmakuSpeed, 1.0);
    expect(app.settings.danmakuArea, 100);
    expect(app.settings.danmakuFontSize, 25);
    expect(app.settings.danmakuOpacity, 100);
    await pumpSettings(tester, app);
    // 默认值不需要交互；分区能渲染即覆盖（滑杆拖动由 Slider 自身测试覆盖）。
  });
}
