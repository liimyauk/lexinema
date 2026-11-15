import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/models/player_subtitle_style.dart';
import 'package:lexinema/models/segment_skip_mode.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/settings_screen.dart';
import 'package:lexinema/ui/widgets/lexinema_switch.dart';

/// 设置功能接线测试：旧 JSON 设置 → 原版偏好键的迁移，以及设置页各分区
/// 「点一下真的落盘」。取证见 `analysis/evidence/settings_window.md`。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_settings_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('lexinema/prefs'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// 把原生 `lexinema/prefs` 通道 mock 成内存字典（等价真实 `NSUserDefaults` 域），
  /// 用于验证「偏好键已存在时旧 app.json 不覆盖」。
  void mockPrefs(Map<String, Object?> values) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('lexinema/prefs'),
      (call) async {
        final args = (call.arguments as Map?)?.cast<Object?, Object?>();
        switch (call.method) {
          case 'loadAll':
            return Map<String, Object?>.of(values);
          case 'set':
            values[args!['key'].toString()] = args['value'];
            return null;
          case 'remove':
            values.remove(args!['key'].toString());
            return null;
          case 'keys':
            return values.keys.toList();
          case 'sync':
            return null;
          case 'osVersion':
            return 'Version 15.8 (Build 24H23)';
        }
        throw MissingPluginException('unexpected ${call.method}');
      },
    );
  }

  Future<AppState> boot() async {
    final app = AppState(supportDirOverride: dir);
    await app.bootstrap();
    return app;
  }

  Future<void> pumpSettings(WidgetTester tester, AppState app) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(
        home: Scaffold(body: SettingsScreen()),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> openSection(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  test('app.json 旧设置键一次性迁入 settings.*（P7：迁完删文件）', () async {
    await File('${dir.path}/app.json').writeAsString(jsonEncode({
      'learningMode': false,
      'showSkipIntro': true,
      'playerFillWindow': true,
    }));

    final app = await boot();

    expect(app.learningMode, isFalse);
    expect(app.showSkipIntro, isTrue);
    expect(app.playerFillWindow, isTrue);
    expect(app.settings.raw(SettingsStore.keyLearningEnabled), false);
    expect(app.settings.raw(SettingsStore.keySkipIntro), true);
    expect(app.settings.raw(SettingsStore.keyAdaptAspectRatio), true);

    // P7：JSON 文档存储退役，迁移完成后 app.json 整体删除。
    expect(File('${dir.path}/app.json').existsSync(), isFalse);
  });

  test('已有偏好键不被旧 app.json 覆盖', () async {
    // 用户已在设置页改过（偏好键存在），app.json 里还留着旧值。
    mockPrefs(<String, Object?>{SettingsStore.keySkipIntro: false});
    await File('${dir.path}/app.json').writeAsString(jsonEncode({
      'showSkipIntro': true,
    }));

    final app = await boot();

    expect(app.settings.raw(SettingsStore.keySkipIntro), false);
    expect(app.showSkipIntro, isFalse);
  });

  testWidgets('设置页：四个分区齐备，通用页显示外观与存储占用', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);

    for (final label in [
      S.settingsGeneral,
      S.settingsPlay,
      S.settingsExtensions,
      S.settingsAbout,
    ]) {
      expect(find.text(label), findsOneWidget, reason: '缺少分区: $label');
    }
    // 产品口径：不提供「授权」分区，也没有任何 PRO 标识。
    expect(find.text('授权'), findsNothing);
    expect(find.text('PRO'), findsNothing);
    expect(find.text(S.appearance), findsOneWidget);
    expect(find.text(S.theme), findsOneWidget);
    expect(find.text(S.accentColor), findsOneWidget);
    expect(find.text(S.language), findsOneWidget);
    expect(find.text(S.storage), findsOneWidget);
    expect(find.text(S.imageCache), findsOneWidget);
    expect(find.text(S.logs), findsOneWidget);
    expect(
      find.textContaining(S.used),
      findsNWidgets(2),
      reason: '图片缓存与日志各一行「已占用 …」',
    );
  });

  testWidgets('通用页：主题/语言分段按钮写 wire 值', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);

    await tester.tap(find.text(S.themeDark));
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyThemeMode), 'dark');
    expect(app.themeMode.label, S.themeDark);

    await tester.tap(find.text(S.languageEnglish));
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyLanguage), 'en');
  });

  testWidgets('通用页：清除缓存清空图片缓存并提示', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);

    await tester.tap(find.text(S.clearCache));
    await tester.pumpAndSettle();
    expect(app.imageCacheBytes, 0);
    expect(find.text(S.imageCacheCleared), findsOneWidget);
  });

  testWidgets('播放页：跳过模式下拉与开关落到 settings.player.*（1.1.1）', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    await openSection(tester, S.settingsPlay);

    // 第 1/2 行＝跳过片头/片尾模式下拉（1.1.1 取代 1.0.0 的 bool 键）。
    await tester.tap(find.byType(DropdownButton<SegmentSkipMode>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.skipModeAutoSkip).last);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyIntroSkipMode), 'auto');

    await tester.tap(find.byType(DropdownButton<SegmentSkipMode>).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.skipModeShowButton).last);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyCreditsSkipMode), 'ask');

    // 开关行：进度条预览（默认 true → 关）、显示网速（默认 true → 关）。
    await tester.tap(find.byType(LexinemaSwitch).at(0));
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyProgressPreview), false);
    await tester.tap(find.byType(LexinemaSwitch).at(1));
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyShowNetworkSpeed), false);

    // 播放器大小自适应（第 4 个开关）。
    await tester.tap(find.byType(LexinemaSwitch).at(3));
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyAdaptAspectRatio), false);
  });

  testWidgets('播放页：字幕偏好语言下拉落盘', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    await openSection(tester, S.settingsPlay);

    await tester.tap(find.text(S.subtitleAuto));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.subtitleJapanese).last);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyPreferredSubtitleLanguage), 'ja');
  });

  testWidgets('扩展页：学习模式与字幕样式都写进 settings.learning.*', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    await openSection(tester, S.settingsExtensions);

    await tester.tap(find.byType(LexinemaSwitch).first);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyLearningEnabled), false);

    // 字幕样式在卡片下方，先滚下去
    await tester.drag(find.byType(ListView), const Offset(0, -320));
    await tester.pumpAndSettle();

    final before = app.settings.subtitleStyleValue.translationSize;
    await tester.tap(find.byIcon(Icons.add).at(1)); // 译文「字号 +」
    await tester.pumpAndSettle();
    expect(app.settings.subtitleStyleValue.translationSize, before + 1);

    await tester.tap(find.text(S.resetDefaults));
    await tester.pumpAndSettle();
    expect(
      app.settings.subtitleStyleValue.translationSize,
      SubtitleStyle.fallback.translationSize,
    );
    expect(app.settings.subtitleStyleValue, SubtitleStyle.fallback);
  });

  testWidgets('设置窗口尺寸（900×820）四个分区无布局溢出', (tester) async {
    // 设置自多窗口体系起是独立窗口（900×820，原版 AX 实测），
    // 导航宽恢复原版 180。最长标题「仅在鼠标移动到边缘时显示播放器控件」
    // 曾触发 0.63px 溢出（真机调试横幅），这条测试锁死该回归。
    tester.view.physicalSize = const Size(900, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final app = (await tester.runAsync(boot))!;
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 820,
            child: SettingsScreen(),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    for (final label in [
      S.settingsGeneral,
      S.settingsPlay,
      S.settingsExtensions,
      S.settingsAbout,
    ]) {
      await openSection(tester, label);
      expect(tester.takeException(), isNull, reason: '$label 分区布局异常');
    }

    // 扩展页：滚到底（字幕样式的颜色点/字号/字重/不透明度三行）
    await openSection(tester, S.settingsExtensions);
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -140));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull, reason: '字幕样式行布局异常');
    expect(find.text(S.opacity), findsOneWidget);
  });

  testWidgets('免费功能：无授权分区/PRO 标识，原 PRO 项可直接开关', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);

    expect(find.text('授权'), findsNothing);
    expect(find.text('PRO'), findsNothing);

    // 跳过片头：1.1.1 起是「跳过片头模式」下拉（无 PRO 门禁，可直接选）。
    await openSection(tester, S.settingsPlay);
    expect(find.text(S.introSkipMode), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<SegmentSkipMode>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.skipModeAutoSkip).last);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyIntroSkipMode), 'auto');

    // 句子导航 / 字幕列表：原 PRO 项，不再有徽标，也不受授权门禁。
    await openSection(tester, S.settingsExtensions);
    expect(find.text(S.sentenceNavigation), findsOneWidget);
    expect(find.text(S.subtitleList), findsOneWidget);
    expect(find.text('PRO'), findsNothing);
  });

  testWidgets('关于页：显示版本/上次检查，隐私开关落盘', (tester) async {
    final app = (await tester.runAsync(boot))!;
    await pumpSettings(tester, app);
    await openSection(tester, S.settingsAbout);

    expect(find.text('${S.currentVersion}: 1.0.0'), findsOneWidget);
    expect(find.text(S.neverChecked), findsOneWidget);

    await app.saveSetting(
      (store) => store.setUpdatesLastCheck(DateTime(2026, 10, 15, 9, 12, 8)),
    );
    await tester.pumpAndSettle();
    expect(find.text('${S.lastCheck}: 2026-10-15 09:12:08'), findsOneWidget);

    // 支持分区的四个入口
    for (final label in [S.telegram, S.github, S.feedback, S.website]) {
      expect(find.text(label), findsOneWidget);
    }

    // 遥测开关默认开（P5：原版机器没动过开关却已落 installId + lastPingDay），
    // 关一次应落盘 false。
    await tester.tap(find.byType(LexinemaSwitch).last);
    await tester.pumpAndSettle();
    expect(app.settings.raw(SettingsStore.keyTelemetryEnabled), false);
  });

  test('播放器字幕样式面板写入的两个键落到偏好域（P21 端到端）', () async {
    final values = <String, Object?>{};
    mockPrefs(values);
    final app = await boot();

    // 面板上的三个动作：改字体颜色、拖字号缩放、恢复默认。
    await app.saveSetting((s) => s.setPlayerSubtitleStyleValue(
        s.playerSubtitleStyleValue.copyWith(fontColor: 0xFFFFD60A)));
    await app.saveSetting((s) => s.setPlayerSubtitleScale(1.35));

    // 落的是真键（不是占位字符串名），且样式是单键 JSON。
    final styleRaw = values[SettingsStore.keyPlayerSubtitleStyle] as String;
    expect(styleRaw, contains('"fontColor":4294956554'));
    expect(values[SettingsStore.keyPlayerSubtitleScale], 1.35);
    // 读回：新 AppState 从同一份偏好域恢复。
    final reopened = await boot();
    expect(reopened.settings.playerSubtitleStyleValue.fontColor, 0xFFFFD60A);
    expect(reopened.settings.playerSubtitleScale, 1.35);

    await reopened.saveSetting((s) => s.resetPlayerSubtitleStyle());
    expect(reopened.settings.playerSubtitleStyleValue.fontColor,
        PlayerSubtitleStyle.fallback.fontColor);
  });
}
