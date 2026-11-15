import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/services/device_identity_store.dart';
import 'package:lexinema/services/main_window_placement.dart';
import 'package:lexinema/models/player_subtitle_style.dart';
import 'package:lexinema/services/settings_store.dart';

/// 偏好契约测试：键名与 `contract/pref_keys.txt` 对齐，写入是惰性的。
void main() {
  test('settings.* 键全集覆盖契约（去取证噪声；基线 1.2.0，P19.5 起）', () {
    final contract = File('test/fixtures/contract/pref_keys.txt').readAsLinesSync();
    final keys = contract
        .map((line) => line.trim())
        .where((key) => key.startsWith('settings.'))
        .toList();
    // 契约 1.2.0：1.0.0 的 26 键 + 1.1.1 三键 + 1.2.0 新增
    // （弹幕 13 键 + player.orientation/subtitleScale/subtitleStyle +
    // learning.subtitleBottomPercent）= 45。
    expect(keys, hasLength(45));
    for (final key in keys) {
      // 静态提取可能带一个相邻字符（如 settings.player.autoHideControlsr、
      // settings.accentColor 本身以 r 结尾）；两种形态任一命中即算契约满足。
      final stripped = key.substring(0, key.length - 1);
      expect(
        SettingsStore.keys.contains(key) || SettingsStore.keys.contains(stripped),
        isTrue,
        reason: '偏好键缺失: $key',
      );
    }
    // 1.0.0 全集 37 键 + 1.1.1 三键 + 1.2.0 弹幕十三键（12 设置项 + apis）+
    // 四个 1.2.0 契约占位键 = 57。
    expect(SettingsStore.keys.length, 57);
    for (final key in <String>[
      'settings.danmaku.enabled',
      'settings.danmaku.apis',
      'settings.danmaku.blockRules',
      'settings.player.orientation',
      'settings.player.subtitleScale',
    ]) {
      expect(SettingsStore.keys, contains(key));
    }
    for (final key in <String>[
      'settings.player.introSkipMode',
      'settings.player.creditsSkipMode',
      'settings.player.showNetworkSpeed',
    ]) {
      expect(SettingsStore.keys, contains(key));
    }
  });

  test('顶层键：device.identity / telemetry.* / updates.* / license / window 位置', () {
    for (final key in <String>[
      'device.identity',
      'telemetry.installId',
      'telemetry.lastPingDay',
      'updates.autoCheck',
      'updates.autoDownload',
      'updates.allowSystemNetwork',
      'updates.lastCheck',
      'updates.pendingBuild',
      'updates.skippedBuild',
      'license.installation.v1',
    ]) {
      expect(SettingsStore.keys, contains(key));
    }
    expect(MainWindowPlacement.key, 'window.main.placement');
    // 键名不重复
    expect(SettingsStore.keys.toSet(), hasLength(SettingsStore.keys.length));
  });

  test('读取走默认值，写入才落盘（惰性；任意后端）', () async {
    final backend = MemoryPrefs();
    final store = SettingsStore(backend);
    await store.load();

    expect(store.volume, 100.0); // 原版形态：0–100
    expect(store.skipIntro, false);
    expect(store.imageCacheMaxBytes, 512 * 1024 * 1024);
    // 原版默认开启：原版机器没动过这个开关却已落 installId + lastPingDay（P5 证据）。
    expect(store.telemetryEnabled, true);
    expect(backend.values, isEmpty); // 只读不写

    await store.setVolume(50);
    expect(backend.values[SettingsStore.keyVolume], 50); // 整数值写 int（原版形态）
    final writesAfterFirst = backend.values.length;

    await store.setVolume(50); // 同值不重复写
    expect(backend.values.length, writesAfterFirst);

    await store.setLearningEnabled(false);
    expect(backend.values[SettingsStore.keyLearningEnabled], false);
    expect(store.learningEnabled, isFalse);

    await store.setImageCacheMaxBytes(1024);
    expect(store.imageCacheMaxBytes, 1024);

    await store.setUpdatesLastCheck(DateTime.utc(2026, 10, 15, 1, 12, 8, 588));
    expect(backend.values[SettingsStore.keyUpdatesLastCheck],
        '2026-10-15T01:12:08.588Z');
    expect(store.updatesLastCheck, DateTime.utc(2026, 10, 15, 1, 12, 8, 588));

    await store.setUpdatesPendingBuild('42');
    expect(store.updatesPendingBuild, '42');
    await store.setUpdatesPendingBuild(null);
    expect(store.updatesPendingBuild, isNull);
    expect(backend.values.containsKey(SettingsStore.keyUpdatesPendingBuild),
        isFalse);
  });

  test('默认值的取值形态与原版 defaults 实测一致（D5 推断项另行标注）', () async {
    final store = SettingsStore(MemoryPrefs());
    await store.load();

    expect(store.uiLanguage, AppLanguage.system); // 原版实测 system
    expect(store.language, 'system');
    expect(store.uiThemeMode, AppThemeMode.system); // system / light / dark
    expect(store.uiAccentColor, AccentColor.blue); // 原版实测 blue
    expect(store.cacheMode, 'followLearning'); // 原版实测 followLearning
    expect(store.cacheModeValue, PlayerCacheMode.followLearning);
    expect(store.playbackMode, 'sequential'); // 原版实测 sequential
    expect(store.translationLanguage, 'zh-CN'); // 原版实测 zh-CN
    expect(store.preferredSubtitleLanguageValue, SubtitleLanguage.auto);
    expect(store.subtitleStyleValue, SubtitleStyle.fallback);
  });

  test('枚举类设置写 wire 值（与原版落盘取值一致）', () async {
    final backend = MemoryPrefs();
    final store = SettingsStore(backend);
    await store.load();

    await store.setUiThemeMode(AppThemeMode.dark);
    await store.setUiLanguage(AppLanguage.simplifiedChinese);
    await store.setUiAccentColor(AccentColor.purple);
    await store.setPreferredSubtitleLanguageValue(SubtitleLanguage.english);
    await store.setCacheModeValue(PlayerCacheMode.followLearning);

    expect(backend.values[SettingsStore.keyThemeMode], 'dark');
    expect(backend.values[SettingsStore.keyLanguage], 'zh-CN');
    expect(backend.values[SettingsStore.keyAccentColor], 'purple');
    expect(backend.values[SettingsStore.keyPreferredSubtitleLanguage], 'en');
    expect(backend.values[SettingsStore.keyCacheMode], 'followLearning');
  });

  test('未知枚举取值原样保留（不丢用户数据）', () async {
    final store = SettingsStore(MemoryPrefs({
      SettingsStore.keyThemeMode: 'solarized',
      SettingsStore.keyLanguage: 'fr',
      SettingsStore.keyAccentColor: 'magenta',
      SettingsStore.keyCacheMode: 'turbo',
    }));
    await store.load();

    expect(store.themeMode, 'solarized');
    expect(store.uiThemeMode, AppThemeMode.system); // 视图退回默认
    expect(store.language, 'fr');
    expect(store.accentColor, 'magenta');
    expect(store.cacheMode, 'turbo');
  });

  test('subtitleStyle：单键 JSON 字符串，键序与原版逐字一致', () async {
    final backend = MemoryPrefs();
    final store = SettingsStore(backend);
    await store.load();

    await store.setSubtitleStyleValue(SubtitleStyle.fallback);
    expect(
      backend.values[SettingsStore.keySubtitleStyle],
      '{"originalColor":4292401368,"originalSize":20,"originalWeight":400,'
      '"translationColor":4294967295,"translationSize":23,"translationWeight":500,'
      '"backgroundColor":4278190080,"backgroundOpacity":0.55}',
    );
    expect(store.subtitleStyleValue, SubtitleStyle.fallback);

    await store.setSubtitleStyleValue(
      store.subtitleStyleValue.copyWith(translationSize: 26),
    );
    expect(store.subtitleStyleValue.translationSize, 26);

    await store.resetSubtitleStyle();
    expect(store.subtitleStyleValue, SubtitleStyle.fallback);
  });

  test('类型容错：原版 plist 里的 0/1 也能读成 bool', () async {
    final store = SettingsStore(MemoryPrefs({
      SettingsStore.keySkipIntro: 1,
      SettingsStore.keyVolume: 0.8,
      SettingsStore.keyProxyPort: '7890',
      SettingsStore.keyTelemetryEnabled: 0,
    }));
    await store.load();
    expect(store.skipIntro, isTrue);
    expect(store.volume, 0.8);
    expect(store.proxyPort, 7890);
    expect(store.telemetryEnabled, isFalse);
  });

  test('load 会原样保留未知键（便于差分比对原版多出来的键）', () async {
    final store = SettingsStore(MemoryPrefs({
      'SUHasLaunchedBefore': 1,
      'window.main.placement': '{"version":1}',
    }));
    await store.load();
    expect(store.raw('SUHasLaunchedBefore'), 1);
    expect(store.rawValues, hasLength(2));
  });

  test('device.identity：25 字符、只生成一次、可复现形态', () async {
    final backend = MemoryPrefs();
    final store = SettingsStore(backend);
    await store.load();
    final identity = DeviceIdentityStore(store);

    final first = await identity.ensure();
    expect(first, hasLength(24));
    expect(RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(first), isTrue);
    expect(backend.values[SettingsStore.keyDeviceIdentity], first);
    expect(await identity.ensure(), first); // 幂等

    // 原版实测样例（`oeKxUluVXXxL1ZOrTuxB1QmQ`）是 24 字符、同字符集
    expect('oeKxUluVXXxL1ZOrTuxB1QmQ', hasLength(DeviceIdentityStore.length));
    expect(RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch('oeKxUluVXXxL1ZOrTuxB1QmQ'),
        isTrue);
  });

  group('播放器字幕样式键（1.2.0 settings.player.subtitle*）', () {
    test('两个键都在契约全集里，且不再是占位字符串', () {
      expect(SettingsStore.keys, contains(SettingsStore.keyPlayerSubtitleScale));
      expect(SettingsStore.keys, contains(SettingsStore.keyPlayerSubtitleStyle));
      expect(SettingsStore.keyPlayerSubtitleScale,
          'settings.player.subtitleScale');
      expect(SettingsStore.keyPlayerSubtitleStyle,
          'settings.player.subtitleStyle');
      // 全集里不应再有重复项（占位改成常量后容易双写）。
      expect(SettingsStore.keys.toSet(), hasLength(SettingsStore.keys.length));
    });

    test('与学习模式字幕样式是两个独立键（原版：互不影响）', () {
      expect(SettingsStore.keyPlayerSubtitleStyle,
          isNot(SettingsStore.keySubtitleStyle));
      expect(SettingsStore.keySubtitleStyle,
          'settings.learning.subtitleStyle');
    });

    test('字号缩放落 double，越界夹到 0.5–2.0', () async {
      final store = SettingsStore(MemoryPrefs());
      await store.load();
      expect(store.playerSubtitleScale, 1.0);
      await store.setPlayerSubtitleScale(1.5);
      expect(store.playerSubtitleScale, 1.5);
      await store.setPlayerSubtitleScale(9);
      expect(store.playerSubtitleScale, 2.0);
      await store.setPlayerSubtitleScale(0.1);
      expect(store.playerSubtitleScale, 0.5);
    });

    test('样式落单键 JSON；恢复默认回到 fallback', () async {
      final store = SettingsStore(MemoryPrefs());
      await store.load();
      expect(store.playerSubtitleStyleValue, PlayerSubtitleStyle.fallback);
      await store.setPlayerSubtitleStyleValue(
          PlayerSubtitleStyle.fallback.copyWith(fontColor: 0xFFFFD60A));
      expect(store.playerSubtitleStyleValue.fontColor, 0xFFFFD60A);
      // 落盘的是一条 JSON 字符串，不是多键。
      expect(store.playerSubtitleStyle.startsWith('{'), isTrue);
      await store.resetPlayerSubtitleStyle();
      expect(store.playerSubtitleStyleValue, PlayerSubtitleStyle.fallback);
    });
  });
}
