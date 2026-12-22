import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/app_settings.dart';
import '../models/home_layout_config.dart';
import '../models/player_subtitle_style.dart';
import '../models/segment_skip_mode.dart';
import '../store/secure_store.dart';

/// 偏好后端抽象。
///
/// macOS 上原版走 `NSUserDefaults`（原版偏好域 plist，域名字面含旧名从略），
/// 键名逐字可见（见 `contract/pref_keys.txt`）。`shared_preferences` 会加
/// `flutter.` 前缀，因此这里走自定义平台通道 [MethodChannelPrefs]，
/// **键名不加任何前缀**。
abstract class PrefsBackend {
  /// 读出本 app 域下的全部键值。
  Future<Map<String, Object?>> loadAll();

  Future<void> write(String key, Object? value);

  Future<void> remove(String key);

  Future<void> sync();

  Future<List<String>> keys();
}

/// 走原生 `lexinema/prefs` 通道（macOS Runner 侧实现，直写 NSUserDefaults）。
class MethodChannelPrefs implements PrefsBackend {
  MethodChannelPrefs({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('lexinema/prefs');

  final MethodChannel _channel;

  @override
  Future<Map<String, Object?>> loadAll() async {
    final result = await _channel.invokeMethod<Map<Object?, Object?>>('loadAll');
    if (result == null) return <String, Object?>{};
    return result.map((key, value) => MapEntry(key.toString(), value));
  }

  /// 原生 `ProcessInfo.operatingSystemVersionString`，形如
  /// `Version 15.8 (Build 24H23)`（原版日志首行的 `osVersion=`）。
  Future<String?> osVersion() =>
      _channel.invokeMethod<String>('osVersion');

  @override
  Future<void> write(String key, Object? value) =>
      _channel.invokeMethod<void>('set', <String, Object?>{'key': key, 'value': value});

  @override
  Future<void> remove(String key) =>
      _channel.invokeMethod<void>('remove', <String, Object?>{'key': key});

  @override
  Future<void> sync() => _channel.invokeMethod<void>('sync');

  @override
  Future<List<String>> keys() async =>
      (await _channel.invokeMethod<List<Object?>>('keys'))
          ?.map((e) => e.toString())
          .toList() ??
      const <String>[];
}

/// 非 macOS / 测试用的内存后端。
class MemoryPrefs implements PrefsBackend {
  MemoryPrefs([Map<String, Object?>? initial])
      : values = <String, Object?>{...?initial};

  final Map<String, Object?> values;
  int syncCount = 0;

  @override
  Future<Map<String, Object?>> loadAll() async => Map<String, Object?>.of(values);

  @override
  Future<void> write(String key, Object? value) async {
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }

  @override
  Future<void> sync() async {
    syncCount++;
  }

  @override
  Future<List<String>> keys() async => values.keys.toList();
}

/// 设置存取 —— 对应原版 `services/settings_store.dart`。
///
/// 一致性口径：
/// * **键名逐字复刻**（26 个静态提取确认的 `settings.*` + 顶层 `updates.*` /
///   `telemetry.*` / `device.identity` / `license.installation.v1`）。
/// * **写入是惰性的**：只在设置真正变化时写 `NSUserDefaults`，
///   与原版（shared_preferences 逐个写键）行为一致 —— 原版首启只落了 10 个键，
///   不是把全集铺一遍。
/// * 静态提取的键名带一个相邻噪声字符（如 `settings.player.autoHideControlsr`），
///   一律按去掉尾随单字符处理（见实施方案 §1.2 的取证噪声约定）。
class SettingsStore {
  SettingsStore(this.backend, {SecureStore? secrets})
      : _secrets = secrets ?? SecureStore();

  final PrefsBackend backend;
  final SecureStore _secrets;

  final Map<String, Object?> _values = <String, Object?>{};
  bool _loaded = false;

  /// 默认值。
  ///
  /// 形态（类型、取值范围、枚举取值）逐字对齐原版 `NSUserDefaults` 实测
  /// （`analysis/evidence/settings_window.md` §4）；
  /// 具体默认值中无法静态恢复的部分沿用原版 UI 显示推断，标注 D5。
  static const double defaultVolume = 100; // 0–100（原版实测 `100`，不是 0–1）
  static const bool defaultSkipIntro = false;
  static const bool defaultShowAutoTracks = true;
  static const bool defaultProgressPreview = true;
  static const bool defaultAutoHideControls = true;
  static const bool defaultAdaptAspectRatio = true;
  static const bool defaultLearningEnabled = true;
  static const bool defaultHoverLookup = true;
  static const bool defaultSentenceNavigation = false;
  static const bool defaultSubtitleBottom = true;
  static const bool defaultSubtitleList = true;

  /// 原版默认开启：原版机器没动过这个开关（defaults 无 `settings.telemetry.enabled`），
  /// 却已落 `telemetry.installId` + `telemetry.lastPingDay`。克隆的 ping 是
  /// 本地占位（不发包，见 `TelemetryService`）。
  static const bool defaultTelemetryEnabled = true;
  static const bool defaultUpdatesAutoCheck = false;
  static const bool defaultUpdatesAutoDownload = false;
  static const bool defaultUpdatesAllowSystemNetwork = false;
  static const String defaultPlaybackMode = 'sequential';
  static const String defaultCacheMode = 'followLearning';
  static const String defaultLanguage = 'system'; // system / en / zh-CN
  static const String defaultThemeMode = 'system'; // system / light / dark
  static const String defaultAccentColor = 'blue';
  static const String defaultTranslationLanguage = 'zh-CN';
  static const String defaultSubtitleLanguage = 'auto';
  static const int defaultImageCacheMaxBytes = 512 * 1024 * 1024;

  // ---------- 键名契约 ----------

  static const String keyVolume = 'settings.player.volume';
  static const String keySkipIntro = 'settings.player.skipIntro';

  /// 1.1.1 片段跳过模式（替代 1.0.0 的 bool [keySkipIntro]；原版不迁移旧键，
  /// 真机 defaults 两键并存且下拉仍显示「关闭」——P13 取证）。
  static const String keyIntroSkipMode = 'settings.player.introSkipMode';
  static const String keyCreditsSkipMode = 'settings.player.creditsSkipMode';

  /// 1.1.1 网速显示（播放远端视频时在播放器信息栏显示当前网速；默认开）。
  static const String keyShowNetworkSpeed = 'settings.player.showNetworkSpeed';
  static const String keyShowAutoTracks = 'settings.player.showAutoTracks';
  static const String keyProgressPreview = 'settings.player.progressPreview';
  static const String keyPlaybackMode = 'settings.player.playbackMode';
  static const String keyCacheMode = 'settings.player.cacheMode';
  static const String keyAutoHideControls = 'settings.player.autoHideControls';
  static const String keyAdaptAspectRatio = 'settings.player.adaptAspectRatio';

  // ---------- 弹幕（原版 1.2.0 `settings.danmaku.*`，13 键逐字） ----------
  //
  // 取证：本机原版 1.2.0 (build 4) 二进制 pref 键提取（contract_120）。
  // 取值形态静态不可恢复（D5）：enabled/show* 为 bool；fontSize/area/opacity
  // 落整数；speed 落 double；blockRules 为换行分隔的关键词或正则串。

  /// 主开关「启用弹幕」；原版说明「关闭后播放器中不显示弹幕相关的按钮，
  /// 也不会自动匹配弹幕」。
  static const String keyDanmakuEnabled = 'settings.danmaku.enabled';
  /// 显示区域（占画面高度百分比，25–100）。
  static const String keyDanmakuArea = 'settings.danmaku.area';
  /// 屏蔽规则：关键词或正则表达式（换行分隔）。
  static const String keyDanmakuBlockRules = 'settings.danmaku.blockRules';
  /// 弹幕简繁转换。
  static const String keyDanmakuConversion = 'settings.danmaku.conversion';
  /// 字体大小。
  static const String keyDanmakuFontSize = 'settings.danmaku.fontSize';
  /// 不透明度（0–100）。
  static const String keyDanmakuOpacity = 'settings.danmaku.opacity';
  /// 弹幕类型：滚动 / 顶部 / 底部 / 固定 / 彩色。
  static const String keyDanmakuShowScroll = 'settings.danmaku.showScroll';
  static const String keyDanmakuShowTop = 'settings.danmaku.showTop';
  static const String keyDanmakuShowBottom = 'settings.danmaku.showBottom';
  static const String keyDanmakuShowFixed = 'settings.danmaku.showFixed';
  static const String keyDanmakuShowColored = 'settings.danmaku.showColored';
  /// 弹幕速度（倍率，0.5–2.0）。
  static const String keyDanmakuSpeed = 'settings.danmaku.speed';
  /// 弹幕 API 列表（dandanplay 等数据源；1.2.0 起可配置，二进制里已无
  /// 硬编码弹幕主机——端点随此键走）。
  static const String keyDanmakuApis = 'settings.danmaku.apis';


  static const String keyLearningEnabled = 'settings.learning.enabled';
  /// 1.2.2 学习模式「显示译文」开关（默认开启；关闭后字幕只显示原文）。
  static const String keyShowTranslation = 'settings.learning.showTranslation';
  /// 1.2.1 桌面端「开始播放时自动全屏」（默认关闭）。
  static const String keyAutoFullscreen = 'settings.player.autoFullscreen';
  /// 1.2.1 网络代理模式（`system` / `custom` / `off`）。
  static const String keyProxyMode = 'settings.proxy.mode';
  static const String keyHoverLookup = 'settings.learning.hoverLookup';
  static const String keySentenceNavigation = 'settings.learning.sentenceNavigation';
  static const String keySubtitleBottom = 'settings.learning.subtitleBottom';
  static const String keySubtitleList = 'settings.learning.subtitleList';
  static const String keySubtitleStyle = 'settings.learning.subtitleStyle';
  static const String keyTranslationLanguage = 'settings.learning.translationLanguage';

  // ---------- 播放器字幕样式（原版 1.2.0 `settings.player.subtitle*`） ----------
  //
  // 与学习模式的 `settings.learning.subtitleStyle` 是两套独立样式（原版串池说明
  // 「播放器字幕的外观；和学习模式的字幕样式互不影响」）。

  /// 播放器字幕字号缩放（`player_subtitle_scale_slider`，0.5–2.0）。
  static const String keyPlayerSubtitleScale = 'settings.player.subtitleScale';

  /// 播放器字幕样式（单键 JSON：颜色/背景/位置），见
  /// `models/player_subtitle_style.dart`。
  static const String keyPlayerSubtitleStyle = 'settings.player.subtitleStyle';

  static const String keyPreferredSubtitleLanguage = 'settings.subtitles.preferredLanguage';
  static const String keySearchSubtitleLanguage = 'settings.subtitles.searchLanguage';

  static const String keyProxyEnabled = 'settings.proxy.enabled';
  static const String keyProxyHost = 'settings.proxy.host';
  static const String keyProxyPort = 'settings.proxy.port';
  static const String keyProxyUsername = 'settings.proxy.username';

  /// 方案列出但静态提取未确认（疑与原版一致走 keychain）；默认不写 defaults。
  static const String keyProxyPassword = 'settings.proxy.password';

  static const String keyLanguage = 'settings.language';
  static const String keyThemeMode = 'settings.themeMode';
  static const String keyAccentColor = 'settings.accentColor';
  static const String keyImageCacheMaxBytes = 'settings.imageCache.maxBytes';
  static const String keyTelemetryEnabled = 'settings.telemetry.enabled';

  static const String keyUpdatesAutoCheck = 'updates.autoCheck';
  static const String keyUpdatesAutoDownload = 'updates.autoDownload';
  static const String keyUpdatesAllowSystemNetwork = 'updates.allowSystemNetwork';
  static const String keyUpdatesLastCheck = 'updates.lastCheck';
  static const String keyUpdatesPendingBuild = 'updates.pendingBuild';
  static const String keyUpdatesSkippedBuild = 'updates.skippedBuild';

  static const String keyDeviceIdentity = 'device.identity';
  static const String keyLicenseInstallation = 'license.installation.v1';
  static const String keyTelemetryInstallId = 'telemetry.installId';
  static const String keyTelemetryLastPingDay = 'telemetry.lastPingDay';

  /// TMDB API key（AOT 串池 `tmdb.apiKey` + `TmdbApiKeyStore`；
  /// 不在 `settings.*` 命名空间，惰性写入）。
  static const String keyTmdbApiKey = 'tmdb.apiKey';

  // Sparkle 自有键（P5）：不属于 settings.* 契约全集，是更新器同构占位的一部分。
  // 键名与取值形态见 `tools/vzcontract/snapshots/orig/defaults.txt`。
  static const String keySuHasLaunchedBefore = 'SUHasLaunchedBefore';
  static const String keySuEnableAutomaticChecks = 'SUEnableAutomaticChecks';
  static const String keySuSendProfileInfo = 'SUSendProfileInfo';
  static const String keySuLastCheckTime = 'SULastCheckTime';
  static const String keySuUpdateGroupIdentifier = 'SUUpdateGroupIdentifier';

  /// 全集（40 个）——实施方案 §1.2 的「设置键全集」+ 1.1.1 新增三键。
  static const List<String> keys = <String>[
    keyVolume,
    keySkipIntro,
    keyIntroSkipMode,
    keyCreditsSkipMode,
    keyShowNetworkSpeed,
    keyShowAutoTracks,
    keyProgressPreview,
    keyPlaybackMode,
    keyCacheMode,
    keyAutoHideControls,
    keyAdaptAspectRatio,
    keyDanmakuEnabled,
    keyDanmakuArea,
    keyDanmakuBlockRules,
    keyDanmakuConversion,
    keyDanmakuFontSize,
    keyDanmakuOpacity,
    keyDanmakuShowScroll,
    keyDanmakuShowTop,
    keyDanmakuShowBottom,
    keyDanmakuShowFixed,
    keyDanmakuShowColored,
    keyDanmakuSpeed,
    keyDanmakuApis,

    // 1.2.0 新增契约键（contract_120）。`settings.player.subtitleScale` 与
    // `settings.player.subtitleStyle` 已接播放器字幕样式面板（见
    // [keyPlayerSubtitleScale] / [keyPlayerSubtitleStyle]）。
    'settings.learning.subtitleBottomPercent',
    'settings.player.orientation',
    keyPlayerSubtitleScale,
    keyPlayerSubtitleStyle,
    keyLearningEnabled,
    keyHoverLookup,
    keySentenceNavigation,
    keySubtitleBottom,
    keySubtitleList,
    keySubtitleStyle,
    keyTranslationLanguage,
    keyPreferredSubtitleLanguage,
    keySearchSubtitleLanguage,
    keyProxyEnabled,
    keyProxyHost,
    keyProxyPort,
    keyProxyUsername,
    keyProxyPassword,
    keyLanguage,
    keyThemeMode,
    keyAccentColor,
    keyImageCacheMaxBytes,
    keyTelemetryEnabled,
    keyUpdatesAutoCheck,
    keyUpdatesAutoDownload,
    keyUpdatesAllowSystemNetwork,
    keyUpdatesLastCheck,
    keyUpdatesPendingBuild,
    keyUpdatesSkippedBuild,
    keyDeviceIdentity,
    keyLicenseInstallation,
    keyTelemetryInstallId,
    keyTelemetryLastPingDay,
  ];

  // ---------- 生命周期 ----------

  /// 打开一份可用的设置存储。
  ///
  /// macOS 上优先走原生 `NSUserDefaults` 通道；在没有 Runner 的场景
  /// （`flutter test`、纯 Dart CLI）或通道调用失败时降级为内存后端，
  /// 保证启动流程不会因为平台能力缺失而中断。
  static Future<SettingsStore> open({
    PrefsBackend? backend,
    SecureStore? secrets,
  }) async {
    final preferred =
        backend ?? (Platform.isMacOS ? MethodChannelPrefs() : MemoryPrefs());
    final store = SettingsStore(preferred, secrets: secrets);
    try {
      await store.load();
      return store;
    } on MissingPluginException {
      // 落到内存后端
    } on PlatformException {
      // 落到内存后端
    }
    final fallback = SettingsStore(MemoryPrefs(), secrets: secrets);
    await fallback.load();
    return fallback;
  }

  /// 是否真的读到了原生 `NSUserDefaults`。
  bool get isNative => backend is MethodChannelPrefs;

  Future<void> load() async {
    _values
      ..clear()
      ..addAll(await backend.loadAll());
    _loaded = true;
  }

  bool get isLoaded => _loaded;

  /// 当前读到的原始值（含未在 [keys] 里的原版键，便于差分比对）。
  Map<String, Object?> get rawValues => Map<String, Object?>.unmodifiable(_values);

  Object? raw(String key) => _values[key];

  /// 写入；值未变化时**不落盘**（与原版逐键写入行为一致）。
  Future<void> setValue(String key, Object? value) async {
    if (_values[key] == value) return;
    _values[key] = value;
    await backend.write(key, value);
  }

  Future<void> removeValue(String key) async {
    if (!_values.containsKey(key)) return;
    _values.remove(key);
    await backend.remove(key);
  }

  Future<void> sync() => backend.sync();

  // ---------- 播放 ----------

  double get volume => _double(keyVolume, defaultVolume);

  /// 音量 0–100（原版形态）。整数值落盘为 int，与原版 `NSUserDefaults` 一致。
  Future<void> setVolume(double value) {
    final clamped = value.clamp(0, 100).toDouble();
    return setValue(
      keyVolume,
      clamped == clamped.roundToDouble() ? clamped.round() : clamped,
    );
  }

  bool get skipIntro => _bool(keySkipIntro, defaultSkipIntro);
  Future<void> setSkipIntro(bool value) => setValue(keySkipIntro, value);

  /// 片段跳过模式（1.1.1）。落盘值为枚举名；默认「关闭」，
  /// 与原版一致地**忽略**旧 [keySkipIntro]（不软迁移）。
  SegmentSkipMode get introSkipMode =>
      segmentSkipModeFromName(_values[keyIntroSkipMode] as String?);
  Future<void> setIntroSkipMode(SegmentSkipMode mode) =>
      setValue(keyIntroSkipMode, mode.name);

  SegmentSkipMode get creditsSkipMode =>
      segmentSkipModeFromName(_values[keyCreditsSkipMode] as String?);
  Future<void> setCreditsSkipMode(SegmentSkipMode mode) =>
      setValue(keyCreditsSkipMode, mode.name);

  /// 网速显示（1.1.1，默认开；真机 UI 取证开关默认 ON）。
  static const bool defaultShowNetworkSpeed = true;
  bool get showNetworkSpeed =>
      _bool(keyShowNetworkSpeed, defaultShowNetworkSpeed);
  Future<void> setShowNetworkSpeed(bool value) =>
      setValue(keyShowNetworkSpeed, value);

  bool get showAutoTracks => _bool(keyShowAutoTracks, defaultShowAutoTracks);
  Future<void> setShowAutoTracks(bool value) => setValue(keyShowAutoTracks, value);

  bool get progressPreview => _bool(keyProgressPreview, defaultProgressPreview);
  Future<void> setProgressPreview(bool value) => setValue(keyProgressPreview, value);

  bool get autoHideControls => _bool(keyAutoHideControls, defaultAutoHideControls);
  Future<void> setAutoHideControls(bool value) => setValue(keyAutoHideControls, value);

  bool get adaptAspectRatio => _bool(keyAdaptAspectRatio, defaultAdaptAspectRatio);
  Future<void> setAdaptAspectRatio(bool value) => setValue(keyAdaptAspectRatio, value);

  String get playbackMode => _string(keyPlaybackMode, defaultPlaybackMode);
  Future<void> setPlaybackMode(String value) => setValue(keyPlaybackMode, value);

  /// 播放模式的枚举视图（原版 `models/app_settings.dart` 的 `PlaybackMode`）。
  PlaybackMode get playbackModeValue => PlaybackMode.fromWire(playbackMode);
  Future<void> setPlaybackModeValue(PlaybackMode value) =>
      setValue(keyPlaybackMode, value.wire);

  String get cacheMode => _string(keyCacheMode, defaultCacheMode);
  Future<void> setCacheMode(String value) => setValue(keyCacheMode, value);

  PlayerCacheMode get cacheModeValue => PlayerCacheMode.fromWire(cacheMode);
  Future<void> setCacheModeValue(PlayerCacheMode value) =>
      setValue(keyCacheMode, value.wire);

  // ---------- 弹幕（1.2.0） ----------

  static const bool defaultDanmakuEnabled = true;
  static const int defaultDanmakuFontSize = 25;
  static const int defaultDanmakuOpacity = 100;
  static const int defaultDanmakuArea = 100;
  static const double defaultDanmakuSpeed = 1.0;

  bool get danmakuEnabled => _bool(keyDanmakuEnabled, defaultDanmakuEnabled);
  Future<void> setDanmakuEnabled(bool value) =>
      setValue(keyDanmakuEnabled, value);

  /// 字体大小（12–72）。
  int get danmakuFontSize =>
      _int(keyDanmakuFontSize, defaultDanmakuFontSize).clamp(12, 72);
  Future<void> setDanmakuFontSize(int value) =>
      setValue(keyDanmakuFontSize, value.clamp(12, 72));

  /// 不透明度（0–100 整数形态，与音量同口径）。
  int get danmakuOpacity =>
      _int(keyDanmakuOpacity, defaultDanmakuOpacity).clamp(0, 100);
  Future<void> setDanmakuOpacity(int value) =>
      setValue(keyDanmakuOpacity, value.clamp(0, 100));

  /// 显示区域（占画面高度百分比，25–100）。
  int get danmakuArea =>
      _int(keyDanmakuArea, defaultDanmakuArea).clamp(25, 100);
  Future<void> setDanmakuArea(int value) =>
      setValue(keyDanmakuArea, value.clamp(25, 100));

  /// 弹幕速度倍率（0.5–2.0）。
  double get danmakuSpeed =>
      _double(keyDanmakuSpeed, defaultDanmakuSpeed).clamp(0.5, 2.0);
  Future<void> setDanmakuSpeed(double value) =>
      setValue(keyDanmakuSpeed, value.clamp(0.5, 2.0));

  /// 弹幕 API 列表（换行分隔；空 = 内置默认源）。
  String get danmakuApis => _string(keyDanmakuApis, '');
  Future<void> setDanmakuApis(String value) =>
      setValue(keyDanmakuApis, value);

  /// 屏蔽规则（换行分隔的关键词或正则表达式）。
  String get danmakuBlockRules => _string(keyDanmakuBlockRules, '');
  Future<void> setDanmakuBlockRules(String value) =>
      setValue(keyDanmakuBlockRules, value);

  bool get danmakuConversion => _bool(keyDanmakuConversion, false);
  Future<void> setDanmakuConversion(bool value) =>
      setValue(keyDanmakuConversion, value);

  bool get danmakuShowScroll => _bool(keyDanmakuShowScroll, true);
  Future<void> setDanmakuShowScroll(bool value) =>
      setValue(keyDanmakuShowScroll, value);

  bool get danmakuShowTop => _bool(keyDanmakuShowTop, true);
  Future<void> setDanmakuShowTop(bool value) =>
      setValue(keyDanmakuShowTop, value);

  bool get danmakuShowBottom => _bool(keyDanmakuShowBottom, true);
  Future<void> setDanmakuShowBottom(bool value) =>
      setValue(keyDanmakuShowBottom, value);

  bool get danmakuShowFixed => _bool(keyDanmakuShowFixed, true);
  Future<void> setDanmakuShowFixed(bool value) =>
      setValue(keyDanmakuShowFixed, value);

  bool get danmakuShowColored => _bool(keyDanmakuShowColored, true);
  Future<void> setDanmakuShowColored(bool value) =>
      setValue(keyDanmakuShowColored, value);

  // ---------- 学习 ----------

  bool get learningEnabled => _bool(keyLearningEnabled, defaultLearningEnabled);
  Future<void> setLearningEnabled(bool value) => setValue(keyLearningEnabled, value);

  bool get hoverLookup => _bool(keyHoverLookup, defaultHoverLookup);
  Future<void> setHoverLookup(bool value) => setValue(keyHoverLookup, value);

  bool get sentenceNavigation => _bool(keySentenceNavigation, defaultSentenceNavigation);
  Future<void> setSentenceNavigation(bool value) => setValue(keySentenceNavigation, value);

  bool get subtitleBottom => _bool(keySubtitleBottom, defaultSubtitleBottom);
  Future<void> setSubtitleBottom(bool value) => setValue(keySubtitleBottom, value);

  bool get subtitleList => _bool(keySubtitleList, defaultSubtitleList);
  Future<void> setSubtitleList(bool value) => setValue(keySubtitleList, value);

  String get subtitleStyle => _string(keySubtitleStyle, '');
  Future<void> setSubtitleStyle(String value) => setValue(keySubtitleStyle, value);

  /// 字幕样式（单个 JSON 字符串键，键序与原版逐字一致）。
  SubtitleStyle get subtitleStyleValue => SubtitleStyle.decode(subtitleStyle);
  Future<void> setSubtitleStyleValue(SubtitleStyle value) =>
      setValue(keySubtitleStyle, value.encode());

  /// 原版「扩展 → 字幕样式 → 恢复默认」。
  Future<void> resetSubtitleStyle() =>
      setSubtitleStyleValue(SubtitleStyle.fallback);

  // ---------- 播放器字幕样式（1.2.0） ----------

  static const double defaultPlayerSubtitleScale = 1.0;

  /// 播放器字幕字号缩放（0.5–2.0）。
  double get playerSubtitleScale => _double(
        keyPlayerSubtitleScale,
        defaultPlayerSubtitleScale,
      ).clamp(PlayerSubtitleStyle.minScale, PlayerSubtitleStyle.maxScale);
  Future<void> setPlayerSubtitleScale(double value) => setValue(
        keyPlayerSubtitleScale,
        value.clamp(PlayerSubtitleStyle.minScale, PlayerSubtitleStyle.maxScale),
      );

  String get playerSubtitleStyle => _string(keyPlayerSubtitleStyle, '');

  /// 播放器字幕样式（单键 JSON）。
  PlayerSubtitleStyle get playerSubtitleStyleValue =>
      PlayerSubtitleStyle.decode(playerSubtitleStyle);
  Future<void> setPlayerSubtitleStyleValue(PlayerSubtitleStyle value) =>
      setValue(keyPlayerSubtitleStyle, value.encode());

  /// 播放器「字幕样式 → 恢复默认」（`player_subtitle_style_reset`）。
  Future<void> resetPlayerSubtitleStyle() =>
      setPlayerSubtitleStyleValue(PlayerSubtitleStyle.fallback);

  String get translationLanguage =>
      _string(keyTranslationLanguage, defaultTranslationLanguage);
  Future<void> setTranslationLanguage(String value) =>
      setValue(keyTranslationLanguage, value);

  // ---------- 字幕 ----------

  String get preferredSubtitleLanguage =>
      _string(keyPreferredSubtitleLanguage, defaultSubtitleLanguage);
  Future<void> setPreferredSubtitleLanguage(String value) =>
      setValue(keyPreferredSubtitleLanguage, value);

  /// 字幕偏好语言的枚举视图（原版「播放 → 字幕 → 字幕偏好语言」下拉）。
  SubtitleLanguage get preferredSubtitleLanguageValue =>
      SubtitleLanguage.fromWire(preferredSubtitleLanguage);
  Future<void> setPreferredSubtitleLanguageValue(SubtitleLanguage value) =>
      setValue(keyPreferredSubtitleLanguage, value.wire);

  String get searchSubtitleLanguage =>
      _string(keySearchSubtitleLanguage, defaultSubtitleLanguage);
  Future<void> setSearchSubtitleLanguage(String value) =>
      setValue(keySearchSubtitleLanguage, value);

  bool get autoFullscreen => _bool(keyAutoFullscreen, false);
  Future<void> setAutoFullscreen(bool value) =>
      setValue(keyAutoFullscreen, value);

  bool get showTranslation => _bool(keyShowTranslation, true);
  Future<void> setShowTranslation(bool value) =>
      setValue(keyShowTranslation, value);

  // ---------- 代理 ----------

  ProxyMode get proxyMode => ProxyMode.fromWire(
        raw(keyProxyMode)?.toString(),
        legacyEnabled: proxyEnabled,
      );
  Future<void> setProxyMode(ProxyMode mode) async {
    await setValue(keyProxyMode, mode.wire);
    await setValue(keyProxyEnabled, mode == ProxyMode.custom);
  }

  bool get proxyEnabled => _bool(keyProxyEnabled, false);
  Future<void> setProxyEnabled(bool value) => setValue(keyProxyEnabled, value);

  String get proxyHost => _string(keyProxyHost, '');
  Future<void> setProxyHost(String value) => setValue(keyProxyHost, value);

  int get proxyPort => _int(keyProxyPort, 0);
  Future<void> setProxyPort(int value) => setValue(keyProxyPort, value);

  String get proxyUsername => _string(keyProxyUsername, '');
  Future<void> setProxyUsername(String value) => setValue(keyProxyUsername, value);

  /// 代理密码走 keychain（键名 [keyProxyPassword] 只作为账号名使用）。
  Future<String> proxyPassword() async => await _secrets.read(keyProxyPassword) ?? '';

  Future<void> setProxyPassword(String value) =>
      _secrets.write(keyProxyPassword, value);

  // ---------- 通用 ----------

  String get language => _string(keyLanguage, defaultLanguage);
  Future<void> setLanguage(String value) => setValue(keyLanguage, value);

  /// 界面语言枚举视图（原版「通用 → 外观 → 语言」：跟随系统 / English / 简体中文）。
  AppLanguage get uiLanguage => AppLanguage.fromWire(language);
  Future<void> setUiLanguage(AppLanguage value) =>
      setValue(keyLanguage, value.wire);

  String get themeMode => _string(keyThemeMode, defaultThemeMode);
  Future<void> setThemeMode(String value) => setValue(keyThemeMode, value);

  /// 主题枚举视图（原版「通用 → 外观 → 主题」：跟随系统 / 亮色 / 暗色）。
  AppThemeMode get uiThemeMode => AppThemeMode.fromWire(themeMode);
  Future<void> setUiThemeMode(AppThemeMode value) =>
      setValue(keyThemeMode, value.wire);

  String get accentColor => _string(keyAccentColor, defaultAccentColor);
  Future<void> setAccentColor(String value) => setValue(keyAccentColor, value);

  /// 强调色枚举视图（原版「通用 → 外观 → 强调色」六个色点；实测落盘 `blue`）。
  AccentColor get uiAccentColor => AccentColor.fromWire(accentColor);
  Future<void> setUiAccentColor(AccentColor value) =>
      setValue(keyAccentColor, value.wire);

  int get imageCacheMaxBytes => _int(keyImageCacheMaxBytes, defaultImageCacheMaxBytes);
  Future<void> setImageCacheMaxBytes(int value) =>
      setValue(keyImageCacheMaxBytes, value);

  bool get telemetryEnabled => _bool(keyTelemetryEnabled, defaultTelemetryEnabled);
  Future<void> setTelemetryEnabled(bool value) =>
      setValue(keyTelemetryEnabled, value);

  // ---------- 更新 ----------

  bool get updatesAutoCheck => _bool(keyUpdatesAutoCheck, defaultUpdatesAutoCheck);
  Future<void> setUpdatesAutoCheck(bool value) =>
      setValue(keyUpdatesAutoCheck, value);

  bool get updatesAutoDownload =>
      _bool(keyUpdatesAutoDownload, defaultUpdatesAutoDownload);
  Future<void> setUpdatesAutoDownload(bool value) =>
      setValue(keyUpdatesAutoDownload, value);

  bool get updatesAllowSystemNetwork =>
      _bool(keyUpdatesAllowSystemNetwork, defaultUpdatesAllowSystemNetwork);
  Future<void> setUpdatesAllowSystemNetwork(bool value) =>
      setValue(keyUpdatesAllowSystemNetwork, value);

  /// `updates.lastCheck`（原版形态：ISO-8601 UTC 字符串）。
  DateTime? get updatesLastCheck {
    final raw = _string(keyUpdatesLastCheck, '');
    return raw.isEmpty ? null : DateTime.tryParse(raw);
  }

  Future<void> setUpdatesLastCheck(DateTime value) =>
      setValue(keyUpdatesLastCheck, value.toUtc().toIso8601String());

  String? get updatesPendingBuild => _string(keyUpdatesPendingBuild, '').isEmpty
      ? null
      : _string(keyUpdatesPendingBuild, '');

  Future<void> setUpdatesPendingBuild(String? build) => build == null
      ? removeValue(keyUpdatesPendingBuild)
      : setValue(keyUpdatesPendingBuild, build);

  String? get updatesSkippedBuild => _string(keyUpdatesSkippedBuild, '').isEmpty
      ? null
      : _string(keyUpdatesSkippedBuild, '');

  Future<void> setUpdatesSkippedBuild(String? build) => build == null
      ? removeValue(keyUpdatesSkippedBuild)
      : setValue(keyUpdatesSkippedBuild, build);

  // ---------- 设备/授权/遥测 ----------

  String? get deviceIdentity => _string(keyDeviceIdentity, '').isEmpty
      ? null
      : _string(keyDeviceIdentity, '');

  Future<void> setDeviceIdentity(String value) =>
      setValue(keyDeviceIdentity, value);

  String? get telemetryInstallId => _string(keyTelemetryInstallId, '').isEmpty
      ? null
      : _string(keyTelemetryInstallId, '');

  Future<void> setTelemetryInstallId(String value) =>
      setValue(keyTelemetryInstallId, value);

  String? get telemetryLastPingDay => _string(keyTelemetryLastPingDay, '').isEmpty
      ? null
      : _string(keyTelemetryLastPingDay, '');

  Future<void> setTelemetryLastPingDay(String value) =>
      setValue(keyTelemetryLastPingDay, value);

  // ---------- 刮削 ----------

  String? get tmdbApiKey =>
      _string(keyTmdbApiKey, '').isEmpty ? null : _string(keyTmdbApiKey, '');

  Future<void> setTmdbApiKey(String? key) => (key == null || key.isEmpty)
      ? removeValue(keyTmdbApiKey)
      : setValue(keyTmdbApiKey, key);

  String? get licenseInstallation =>
      _string(keyLicenseInstallation, '').isEmpty ? null : _string(keyLicenseInstallation, '');

  Future<void> setLicenseInstallation(String value) =>
      setValue(keyLicenseInstallation, value);

  // ---------- Sparkle（P5 更新器同构占位） ----------

  bool? get suHasLaunchedBefore => _optBool(keySuHasLaunchedBefore);
  Future<void> setSuHasLaunchedBefore(bool value) =>
      setValue(keySuHasLaunchedBefore, value);

  bool? get suEnableAutomaticChecks => _optBool(keySuEnableAutomaticChecks);
  Future<void> setSuEnableAutomaticChecks(bool value) =>
      setValue(keySuEnableAutomaticChecks, value);

  bool? get suSendProfileInfo => _optBool(keySuSendProfileInfo);
  Future<void> setSuSendProfileInfo(bool value) =>
      setValue(keySuSendProfileInfo, value);

  /// `SUUpdateGroupIdentifier`：原版实测是整数（853856695）。
  int? get suUpdateGroupIdentifier => _values[keySuUpdateGroupIdentifier] is int
      ? _values[keySuUpdateGroupIdentifier] as int
      : null;

  Future<void> setSuUpdateGroupIdentifier(int value) =>
      setValue(keySuUpdateGroupIdentifier, value);

  /// `SULastCheckTime`：Sparkle 日期形态 `2026-10-15 01:12:08 +0000`（UTC）。
  DateTime? get suLastCheckTime {
    final raw = _string(keySuLastCheckTime, '');
    if (raw.isEmpty) return null;
    return DateTime.tryParse('${raw.substring(0, 19)}.000Z');
  }

  Future<void> setSuLastCheckTime(DateTime value) =>
      setValue(keySuLastCheckTime, sparkleDate(value));

  /// NSDate 在 `defaults read` 里的展示形态（UTC）。
  static String sparkleDate(DateTime value) {
    final utc = value.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${utc.year.toString().padLeft(4, '0')}-${two(utc.month)}-'
        '${two(utc.day)} ${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)} +0000';
  }

  /// 缺失 → null；0/1、bool、字符串「0/1」都读得回。
  bool? _optBool(String key) {
    final value = _values[key];
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      if (value == '1' || value.toLowerCase() == 'true') return true;
      if (value == '0' || value.toLowerCase() == 'false') return false;
    }
    return null;
  }

  // ---------- 1.3.0 外观 / 播放 / 搜索历史 / 弹幕源记忆 ----------

  static const String keyInterfaceStyle = 'settings.appearance.style';
  static const String keyShowServerCarousel =
      'settings.appearance.showServerCarousel';
  static const String keySidebarWidth = 'settings.appearance.sidebarWidth';
  static const String keyRememberSpeed = 'settings.player.rememberSpeed';
  static const String keyPlaybackSpeed = 'settings.player.playbackSpeed';
  static const String keyDragToMoveWindow = 'settings.player.dragToMoveWindow';
  static const String keyPlayerAlwaysOnTop = 'settings.player.alwaysOnTop';
  static const String keySearchHistory = 'settings.search.history';
  static const String keyLastDanmakuSource = 'settings.danmaku.lastSearchSource';
  static const String keyHomeLayout = 'settings.home.layout';
  static const String keyHomeScope = 'settings.home.scope';

  static const double defaultSidebarWidth = 220.0;
  static const int maxSearchHistory = 20;

  InterfaceStyle get interfaceStyle =>
      InterfaceStyle.fromWire(_values[keyInterfaceStyle] as String?);
  Future<void> setInterfaceStyle(InterfaceStyle style) =>
      setValue(keyInterfaceStyle, style.wire);

  bool get showServerCarousel => _bool(keyShowServerCarousel, true);
  Future<void> setShowServerCarousel(bool value) async {
    await setValue(keyShowServerCarousel, value);
    final rawLayout = _values[keyHomeLayout] as String?;
    if (rawLayout != null && rawLayout.isNotEmpty) {
      final decoded = HomeLayoutConfig.decode(rawLayout);
      if (!value && decoded.heroSource != HomeHeroSource.off) {
        await setValue(
          keyHomeLayout,
          decoded.copyWith(heroSource: HomeHeroSource.off).encode(),
        );
      } else if (value && decoded.heroSource == HomeHeroSource.off) {
        await setValue(
          keyHomeLayout,
          decoded.copyWith(heroSource: HomeHeroSource.featured).encode(),
        );
      }
    }
  }

  /// 首页布局偏好（不计入 `SettingsStore.keys` 1.2.0 契约集合）。
  HomeLayoutConfig get homeLayout {
    final decoded = HomeLayoutConfig.decode(_values[keyHomeLayout] as String?);
    if (!showServerCarousel && decoded.heroSource != HomeHeroSource.off) {
      return decoded.copyWith(heroSource: HomeHeroSource.off);
    }
    return decoded;
  }

  Future<void> setHomeLayout(HomeLayoutConfig config) async {
    await setValue(keyHomeLayout, config.encode());
    await setValue(
      keyShowServerCarousel,
      config.heroSource != HomeHeroSource.off,
    );
  }

  /// 上次选中的聚合首页范围（`all` / `local` / `<serverSourceId>`）。
  String get homeScope => _string(keyHomeScope, 'all');
  Future<void> setHomeScope(String value) => setValue(keyHomeScope, value);

  /// 一次性钥匙串迁移完成标记（不计入 `SettingsStore.keys` 57 键契约）。
  static const String keyKeychainMigratedV2 = 'keychain.migrated.v2';
  bool get keychainMigratedV2 => _bool(keyKeychainMigratedV2, false);
  Future<void> setKeychainMigratedV2(bool value) =>
      setValue(keyKeychainMigratedV2, value);

  double get sidebarWidth =>
      _double(keySidebarWidth, defaultSidebarWidth).clamp(170.0, 340.0);
  Future<void> setSidebarWidth(double value) =>
      setValue(keySidebarWidth, value.clamp(170.0, 340.0));

  bool get rememberSpeed => _bool(keyRememberSpeed, true);
  Future<void> setRememberSpeed(bool value) =>
      setValue(keyRememberSpeed, value);

  double get playbackSpeed => _double(keyPlaybackSpeed, 1.0).clamp(0.5, 4.0);
  Future<void> setPlaybackSpeed(double value) =>
      setValue(keyPlaybackSpeed, value.clamp(0.5, 4.0));

  bool get dragToMoveWindow => _bool(keyDragToMoveWindow, true);
  Future<void> setDragToMoveWindow(bool value) =>
      setValue(keyDragToMoveWindow, value);

  bool get playerAlwaysOnTop => _bool(keyPlayerAlwaysOnTop, false);
  Future<void> setPlayerAlwaysOnTop(bool value) =>
      setValue(keyPlayerAlwaysOnTop, value);

  String get lastDanmakuSource => _string(keyLastDanmakuSource, '');
  Future<void> setLastDanmakuSource(String value) =>
      setValue(keyLastDanmakuSource, value);

  /// 全局搜索与各服务器搜索共用的搜索历史（最多保留 20 条，最新在前）。
  List<String> get searchHistory {
    final raw = _string(keySearchHistory, '');
    if (raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .take(maxSearchHistory)
            .toList(growable: false);
      }
    } catch (_) {}
    return const [];
  }

  Future<void> addSearchHistory(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    final list = searchHistory.where((e) => e != clean).toList();
    list.insert(0, clean);
    if (list.length > maxSearchHistory) {
      list.removeRange(maxSearchHistory, list.length);
    }
    await setValue(keySearchHistory, jsonEncode(list));
  }

  Future<void> removeSearchHistory(String query) async {
    final list = searchHistory.where((e) => e != query).toList();
    await setValue(keySearchHistory, jsonEncode(list));
  }

  Future<void> clearSearchHistory() => setValue(keySearchHistory, '[]');

  // ---------- 类型读取 ----------

  bool _bool(String key, bool fallback) {
    final value = _values[key];
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) return value == '1' || value.toLowerCase() == 'true';
    return fallback;
  }

  int _int(String key, int fallback) {
    final value = _values[key];
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  double _double(String key, double fallback) {
    final value = _values[key];
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  String _string(String key, String fallback) {
    final value = _values[key];
    return value == null ? fallback : value.toString();
  }
}
