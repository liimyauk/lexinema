import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/l10n/app_strings.dart';
import 'package:lexinema/l10n/generated/app_localizations.dart';
import 'package:lexinema/l10n/locale_resolution.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/services/window_host.dart';
import 'package:lexinema/state/app_state.dart';

/// P8 · 本地化：ARB 契约 + 语言切换 + `settings.language` 联动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> readArb(String name) => jsonDecode(
        File('lib/l10n/$name').readAsStringSync(),
      ) as Map<String, dynamic>;

  Set<String> messageKeys(Map<String, dynamic> arb) =>
      arb.keys.where((k) => !k.startsWith('@')).toSet();

  Set<String> placeholdersOf(String message) =>
      RegExp(r'\{(\w+)\}').allMatches(message).map((m) => m.group(1)!).toSet();

  group('ARB 契约', () {
    late Map<String, dynamic> zh;
    late Map<String, dynamic> en;
    setUpAll(() {
      zh = readArb('app_zh.arb');
      en = readArb('app_en.arb');
    });

    test('中英两份 ARB 键集合完全一致', () {
      expect(messageKeys(en), messageKeys(zh));
      expect(messageKeys(zh), isNotEmpty);
    });

    test('没有空文案，占位符集合逐键一致', () {
      final keys = messageKeys(zh);
      for (final key in keys) {
        expect((zh[key] as String).trim(), isNotEmpty, reason: 'zh:$key');
        expect((en[key] as String).trim(), isNotEmpty, reason: 'en:$key');
        expect(placeholdersOf(en[key] as String), placeholdersOf(zh[key] as String),
            reason: 'placeholder mismatch: $key');
      }
    });

    test('@@locale 与支持集一致', () {
      expect(zh['@@locale'], 'zh');
      expect(en['@@locale'], 'en');
      expect(AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet(),
          {'zh', 'en'});
    });

    test('模板键（zh）与生成类 getter 齐平（抽样 + 全量 key 可由生成类访问）', () {
      final l = lookupAppLocalizations(const Locale('zh'));
      // 生成类覆盖全部键：逐个取一次，缺键会编译失败（此处防"生成了但值空"）。
      expect(l.videos, '视频');
      expect(l.openFailed('x'), '打开失败: x');
      expect(l.hoursMinutesDuration('1', '2'), '1 小时 2 分钟');
      expect(l.vocabTitle('3'), '生词本(3)');
      expect(l.playlistWithCount('2'), '播放列表(2)');
      expect(l.subtitleTrackN('1'), '字幕 1');
    });
  });

  group('语言切换', () {
    tearDown(() {
      S.debugLocaleOverride = const Locale('zh');
      S.useLocale(const Locale('zh'));
    });

    test('英文表：短词/带占位符/复数无关文案', () {
      final en = lookupAppLocalizations(const Locale('en'));
      expect(en.videos, 'Videos');
      expect(en.settingsGeneral, 'General');
      expect(en.openFailed('boom'), 'Failed to open: boom');
      expect(en.scannedVideos('3'), '3 videos imported');
      expect(en.seasonTitle('2'), 'Season 2');
      expect(en.hoursMinutesDuration('1', '5'), '1 h 5 min');
      expect(en.audioTrackN('2'), 'Audio 2');
      expect(en.vocabTitle('7'), 'Vocabulary (7)');
    });

    test('S 门面随 useLocale 切换（含带占位符函数）', () {
      S.debugLocaleOverride = null;
      S.useLocale(const Locale('en'));
      expect(S.videos, 'Videos');
      expect(S.openFailed('e'), 'Failed to open: e');
      expect(S.playlistWithCount('4'), 'Playlist (4)');
      S.useLocale(const Locale('zh'));
      expect(S.videos, '视频');
      expect(S.openFailed('e'), '打开失败: e');
    });

    test('设置枚举 label 随语言（wire 值不变）', () {
      S.debugLocaleOverride = null;
      S.useLocale(const Locale('en'));
      expect(AppLanguage.system.label, 'Follow system');
      expect(AppThemeMode.dark.label, 'Dark');
      expect(AccentColor.pink.label, 'Pink');
      expect(PlaybackMode.singleOnce.label, 'Play once');
      expect(PlayerCacheMode.off.label, 'No cache');
      expect(SubtitleLanguage.simplifiedChinese.label, 'Chinese (Simplified)');
      expect(AppLanguage.english.wire, 'en');

      S.useLocale(const Locale('zh'));
      expect(AppLanguage.system.label, '跟随系统');
      expect(SubtitleLanguage.auto.label, '自动');
      expect(PlaybackMode.listLoop.label, '列表循环');
    });

    test('settings.language 求值：en / zh-CN / system', () {
      expect(resolvedAppLocale(AppLanguage.english), const Locale('en'));
      expect(resolvedAppLocale(AppLanguage.simplifiedChinese), const Locale('zh'));
      // system 跟随运行机器；断言"是受支持的语言之一"。
      expect(
        const ['zh', 'en'],
        contains(resolvedAppLocale(AppLanguage.system).languageCode),
      );
    });

    testWidgets('MaterialApp 换 locale 后 S 文案真的重建', (tester) async {
      S.debugLocaleOverride = null;
      S.useLocale(const Locale('en'));
      final value = ValueNotifier<Locale>(const Locale('en'));
      await tester.pumpWidget(ValueListenableBuilder<Locale>(
        valueListenable: value,
        builder: (_, locale, __) {
          S.useLocale(locale);
          return MaterialApp(
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(body: Text(S.videos)),
          );
        },
      ));
      expect(find.text('Videos'), findsOneWidget);
      value.value = const Locale('zh');
      await tester.pumpAndSettle();
      expect(find.text('视频'), findsOneWidget);
    });
  });

  group('settings.language 落盘联动', () {
    late Directory dir;
    late Map<String, Object?> prefs;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lexinema_l10n_test');
      prefs = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => dir.path,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('lexinema/prefs'),
        (call) async {
          final args = (call.arguments as Map?)?.cast<Object?, Object?>();
          switch (call.method) {
            case 'loadAll':
              return Map<String, Object?>.of(prefs);
            case 'set':
              prefs[args!['key'].toString()] = args['value'];
              return null;
            case 'remove':
              prefs.remove(args!['key'].toString());
              return null;
            case 'keys':
              return prefs.keys.toList();
            case 'sync':
              return null;
            case 'osVersion':
              return 'Version 15.8 (Build 24H23)';
          }
          throw MissingPluginException('unexpected ${call.method}');
        },
      );
    });

    tearDown(() async {
      S.debugLocaleOverride = const Locale('zh');
      S.useLocale(const Locale('zh'));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('lexinema/prefs'), null);
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    testWidgets('saveSetting(setUiLanguage) 立即改 S，并写原版偏好键', (tester) async {
      final host = RecordingWindowHost();
      final app = (await tester.runAsync(() async {
        final a = AppState(supportDirOverride: dir, windowHost: host);
        await a.bootstrap();
        return a;
      }))!;
      S.debugLocaleOverride = null;

      await tester.runAsync(
          () => app.saveSetting((s) => s.setUiLanguage(AppLanguage.english)));
      expect(prefs['settings.language'], 'en');
      // 已打开的设置/更新窗口标题随语言同步（WindowHost.syncTitles）。
      expect(host.calls, contains('syncTitles'));
      expect(S.locale, const Locale('en'));
      expect(S.videos, 'Videos');
      // 英文界面下给用户看的异常文案也切了（服务层无 BuildContext 也能取）。
      expect(S.loginExpired, 'Your session has expired. Please sign in again.');

      await tester.runAsync(
          () => app.saveSetting((s) => s.setUiLanguage(AppLanguage.simplifiedChinese)));
      expect(prefs['settings.language'], 'zh-CN');
      expect(S.videos, '视频');
    });
  });
}
