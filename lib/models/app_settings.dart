import 'dart:convert';
import 'dart:ui' show Color;

import '../l10n/app_strings.dart';

/// 原版 `models/app_settings.dart` / `models/learning_settings.dart` 的复刻。
///
/// 取值形态（wire 值）逐字对齐原版 `NSUserDefaults` 实测
/// （取证见 `analysis/evidence/settings_window.md` §4）：
/// `settings.language = system`、`settings.themeMode = dark`、
/// `settings.accentColor = blue`、`settings.player.cacheMode = followLearning`、
/// `settings.player.playbackMode = sequential`、`settings.player.volume = 100`。
///
/// 枚举都提供 `wire`（落盘值）与 `label`（界面文案，随 `settings.language`
/// 在中文/英文之间切换；文案取自 `lib/l10n/app_{zh,en}.arb`）。

/// 界面语言（原版「通用 → 外观 → 语言」分段按钮：跟随系统 / English / 简体中文）。
enum AppLanguage {
  system('system'),
  english('en'),
  simplifiedChinese('zh-CN');

  const AppLanguage(this.wire);

  final String wire;

  String get label => switch (this) {
        system => S.followSystem,
        english => S.languageEnglish,
        simplifiedChinese => S.languageChinese,
      };

  static AppLanguage fromWire(String? value) => values.firstWhere(
        (language) => language.wire == value,
        orElse: () => AppLanguage.system,
      );
}

/// 主题（原版「通用 → 外观 → 主题」分段按钮：跟随系统 / 亮色 / 暗色）。
enum AppThemeMode {
  system('system'),
  light('light'),
  dark('dark');

  const AppThemeMode(this.wire);

  final String wire;

  String get label => switch (this) {
        system => S.followSystem,
        light => S.themeLight,
        dark => S.themeDark,
      };

  static AppThemeMode fromWire(String? value) => values.firstWhere(
        (mode) => mode.wire == value,
        orElse: () => AppThemeMode.system,
      );
}

/// 强调色（原版「通用 → 外观 → 强调色」六个色点）。
///
/// 色值取 macOS/iOS 系统色板；原版截图像素采样值
/// （`#1184FF`/`#BF5AF2`/`#FE375F`/`#FC4539`/`#FF9F07`/`#32D158`）与该色板逐项对应，
/// 差值来自截图色彩配置转换（见取证文档 §2）。
enum AccentColor {
  blue('blue', 0xFF0A84FF),
  purple('purple', 0xFFBF5AF2),
  pink('pink', 0xFFFF375F),
  red('red', 0xFFFF453A),
  orange('orange', 0xFFFF9F0A),
  green('green', 0xFF32D74B);

  const AccentColor(this.wire, this.argb);

  final String wire;
  final int argb;

  String get label => switch (this) {
        blue => S.accentBlue,
        purple => S.accentPurple,
        pink => S.accentPink,
        red => S.accentRed,
        orange => S.accentOrange,
        green => S.accentGreen,
      };

  Color get color => Color(argb);

  static AccentColor fromWire(String? value) => values.firstWhere(
        (accent) => accent.wire == value,
        orElse: () => AccentColor.blue,
      );
}

/// 播放模式（`settings.player.playbackMode`）。
///
/// **四个 wire 值全部是原版 1.1.1 真机实测**（2026-10-25，点播放器齿轮面板的
/// 四个模式方块后读原版 defaults 域的 `settings.player.playbackMode`）：
/// 顺序播放 `sequential`、单个播放 `single`、单个循环 `repeatOne`、
/// 列表循环 `repeatAll`。后三个此前是从文案推断的 `singleOnce`/`singleLoop`/
/// `listLoop`，与原版落盘形态不符——这里按实测值写死，旧推断值只作为
/// 兼容别名读入（见 [fromWire]），写盘一律用实测值。
enum PlaybackMode {
  sequential('sequential'),
  singleOnce('single'),
  singleLoop('repeatOne'),
  listLoop('repeatAll');

  const PlaybackMode(this.wire);

  final String wire;

  String get label => switch (this) {
        sequential => S.playbackSequential,
        listLoop => S.playbackListLoop,
        singleLoop => S.playbackSingleLoop,
        singleOnce => S.playbackSingleOnce,
      };

  static PlaybackMode fromWire(String? value) => switch (value) {
        // 早期克隆按文案推断的旧值：只读兼容，不回写。
        'singleOnce' => PlaybackMode.singleOnce,
        'singleLoop' => PlaybackMode.singleLoop,
        'listLoop' => PlaybackMode.listLoop,
        _ => values.firstWhere(
            (mode) => mode.wire == value,
            orElse: () => PlaybackMode.sequential,
          ),
      };
}

/// 播放缓存模式（`settings.player.cacheMode`）。
///
/// `followLearning` 为原版实测取值；其余为推断值（原版 UI 未取证到）。
enum PlayerCacheMode {
  followLearning('followLearning'),
  always('always'),
  off('off');

  const PlayerCacheMode(this.wire);

  final String wire;

  String get label => switch (this) {
        followLearning => S.cacheFollowLearning,
        always => S.cacheAlways,
        off => S.cacheOff,
      };

  static PlayerCacheMode fromWire(String? value) => values.firstWhere(
        (mode) => mode.wire == value,
        orElse: () => PlayerCacheMode.followLearning,
      );
}

/// 字幕样式 —— 原版把整份样式存成**单个 JSON 字符串**键
/// `settings.learning.subtitleStyle`，键序与类型逐字固定：
///
/// ```text
/// {"originalColor":4292401368,"originalSize":20,"originalWeight":400,
///  "translationColor":4294967295,"translationSize":23,"translationWeight":500,
///  "backgroundColor":4278190080,"backgroundOpacity":0.55}
/// ```
///
/// 颜色是 **ARGB int**（`4292401368 = 0xFFD8D8D8`），`backgroundOpacity` 是 double。
class SubtitleStyle {
  const SubtitleStyle({
    required this.originalColor,
    required this.originalSize,
    required this.originalWeight,
    required this.translationColor,
    required this.translationSize,
    required this.translationWeight,
    required this.backgroundColor,
    required this.backgroundOpacity,
  });

  /// 原版 defaults 域实测值，同时作为「恢复默认」目标。
  static const SubtitleStyle fallback = SubtitleStyle(
    originalColor: 0xFFD8D8D8,
    originalSize: 20,
    originalWeight: 400,
    translationColor: 0xFFFFFFFF,
    translationSize: 23,
    translationWeight: 500,
    backgroundColor: 0xFF000000,
    backgroundOpacity: 0.55,
  );

  /// 原版「字号」上下限与步长（UI 为 `- 20 +` 形式）。
  static const int minFontSize = 10;
  static const int maxFontSize = 48;

  /// 原版「字重」候选项（UI 为数字下拉：400 / 500 …）。
  static const List<int> fontWeightOptions = <int>[
    100, 200, 300, 400, 500, 600, 700, 800, 900,
  ];

  /// 原版字幕颜色色点候选（截图像素不足以逐点定性，取系统色板补齐）。
  static const List<int> colorOptions = <int>[
    0xFFFFFFFF, // 白
    0xFFD8D8D8, // 浅灰（原版实测原文色）
    0xFFFFD60A, // 黄
    0xFF0A84FF, // 蓝
    0xFF32D74B, // 绿
    0xFFBF5AF2, // 紫
  ];

  /// 背景色色点候选（顺序对应原版「背景 颜色」一行）。
  static const List<int> backgroundOptions = <int>[
    0xFF000000, // 黑（原版实测背景色）
    0xFF1B1B1D, // 内容区灰
    0xFFFFFFFF, // 白
    0xFF0A84FF, // 蓝
    0xFFBF5AF2, // 紫
    0xFF32D74B, // 绿
  ];

  final int originalColor;
  final int originalSize;
  final int originalWeight;
  final int translationColor;
  final int translationSize;
  final int translationWeight;
  final int backgroundColor;
  final double backgroundOpacity;

  Color get originalColorValue => Color(originalColor);
  Color get translationColorValue => Color(translationColor);
  Color get backgroundColorValue => Color(backgroundColor);

  /// 键序与原版逐字一致（Dart 的 Map 字面量保序，`jsonEncode` 按序输出）。
  Map<String, Object> toJson() => <String, Object>{
        'originalColor': originalColor,
        'originalSize': originalSize,
        'originalWeight': originalWeight,
        'translationColor': translationColor,
        'translationSize': translationSize,
        'translationWeight': translationWeight,
        'backgroundColor': backgroundColor,
        'backgroundOpacity': backgroundOpacity,
      };

  String encode() => jsonEncode(toJson());

  static SubtitleStyle fromJson(Map<String, Object?> json) {
    int intOf(String key, int fallbackValue) {
      final value = json[key];
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value) ?? fallbackValue;
      return fallbackValue;
    }

    double doubleOf(String key, double fallbackValue) {
      final value = json[key];
      if (value is double) return value;
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value) ?? fallbackValue;
      return fallbackValue;
    }

    return SubtitleStyle(
      originalColor: intOf('originalColor', fallback.originalColor),
      originalSize: intOf('originalSize', fallback.originalSize),
      originalWeight: intOf('originalWeight', fallback.originalWeight),
      translationColor: intOf('translationColor', fallback.translationColor),
      translationSize: intOf('translationSize', fallback.translationSize),
      translationWeight: intOf('translationWeight', fallback.translationWeight),
      backgroundColor: intOf('backgroundColor', fallback.backgroundColor),
      backgroundOpacity: doubleOf('backgroundOpacity', fallback.backgroundOpacity),
    );
  }

  /// 解析落盘字符串；非法/空值退回 [fallback]（不抛错，不丢启动流程）。
  static SubtitleStyle decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return fallback;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return fromJson(decoded.cast<String, Object?>());
      }
    } on FormatException {
      // 落盘值损坏：退回默认样式
    }
    return fallback;
  }

  SubtitleStyle copyWith({
    int? originalColor,
    int? originalSize,
    int? originalWeight,
    int? translationColor,
    int? translationSize,
    int? translationWeight,
    int? backgroundColor,
    double? backgroundOpacity,
  }) {
    return SubtitleStyle(
      originalColor: originalColor ?? this.originalColor,
      originalSize: originalSize ?? this.originalSize,
      originalWeight: originalWeight ?? this.originalWeight,
      translationColor: translationColor ?? this.translationColor,
      translationSize: translationSize ?? this.translationSize,
      translationWeight: translationWeight ?? this.translationWeight,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SubtitleStyle &&
      other.originalColor == originalColor &&
      other.originalSize == originalSize &&
      other.originalWeight == originalWeight &&
      other.translationColor == translationColor &&
      other.translationSize == translationSize &&
      other.translationWeight == translationWeight &&
      other.backgroundColor == backgroundColor &&
      other.backgroundOpacity == backgroundOpacity;

  @override
  int get hashCode => Object.hash(
        originalColor,
        originalSize,
        originalWeight,
        translationColor,
        translationSize,
        translationWeight,
        backgroundColor,
        backgroundOpacity,
      );
}

/// 字幕语言（`settings.subtitles.preferredLanguage` / `searchLanguage`）。
///
/// 原版「字幕偏好语言」下拉当前显示 `中文（简体）`，说明取值是语言标签；
/// `auto` 对应原版文案 `自动`（未手动选择字幕时按偏好语言自动选择）。
enum SubtitleLanguage {
  auto('auto'),
  simplifiedChinese('zh-CN'),
  traditionalChinese('zh-TW'),
  english('en'),
  japanese('ja'),
  korean('ko');

  const SubtitleLanguage(this.wire);

  final String wire;

  String get label => switch (this) {
        auto => S.subtitleAuto,
        simplifiedChinese => S.subtitleChineseSimplified,
        traditionalChinese => S.subtitleChineseTraditional,
        english => S.languageEnglish,
        japanese => S.subtitleJapanese,
        korean => S.subtitleKorean,
      };

  static SubtitleLanguage fromWire(String? value) => values.firstWhere(
        (language) => language.wire == value,
        orElse: () => SubtitleLanguage.auto,
      );
}

/// 网络代理模式（1.2.1：`settings.proxy.mode` —— 系统代理 / 自定义代理 / 关闭代理）。
enum ProxyMode {
  system('system'),
  custom('custom'),
  off('off');

  const ProxyMode(this.wire);

  final String wire;

  String get label => switch (this) {
        system => S.locale.languageCode == 'zh' ? '系统代理' : 'System Proxy',
        custom => S.locale.languageCode == 'zh' ? '自定义代理' : 'Custom Proxy',
        off => S.locale.languageCode == 'zh' ? '关闭代理' : 'Proxy Off',
      };

  static ProxyMode fromWire(String? value, {bool legacyEnabled = false}) {
    if (value == null || value.isEmpty) {
      return legacyEnabled ? ProxyMode.custom : ProxyMode.system;
    }
    return values.firstWhere(
      (mode) => mode.wire == value,
      orElse: () => ProxyMode.system,
    );
  }
}

/// 单个服务器/文件源的代理覆盖模式（1.2.1：跟随应用 / 系统代理 / 自定义代理 / 关闭代理）。
enum SourceProxyMode {
  follow('follow'),
  system('system'),
  custom('custom'),
  off('off');

  const SourceProxyMode(this.wire);

  final String wire;

  String get label => switch (this) {
        follow => S.locale.languageCode == 'zh' ? '跟随应用设置' : 'Follow App',
        system => S.locale.languageCode == 'zh' ? '系统代理' : 'System Proxy',
        custom => S.locale.languageCode == 'zh' ? '自定义代理' : 'Custom Proxy',
        off => S.locale.languageCode == 'zh' ? '关闭代理' : 'Proxy Off',
      };

  static SourceProxyMode fromWire(String? value) => values.firstWhere(
        (mode) => mode.wire == value,
        orElse: () => SourceProxyMode.follow,
      );
}

/// 界面风格（1.3.0：`settings.appearance.style` —— 液态玻璃 / 毛玻璃 / 经典简约）。
enum InterfaceStyle {
  liquidGlass('liquidGlass'),
  frostedGlass('frostedGlass'),
  classic('classic');

  const InterfaceStyle(this.wire);

  final String wire;

  String get label => switch (this) {
        liquidGlass => S.locale.languageCode == 'zh' ? '液态玻璃' : 'Liquid Glass',
        frostedGlass => S.locale.languageCode == 'zh' ? '毛玻璃' : 'Frosted Glass',
        classic => S.locale.languageCode == 'zh' ? '经典简约' : 'Classic',
      };

  static InterfaceStyle fromWire(String? value) => values.firstWhere(
        (s) => s.wire == value,
        orElse: () => InterfaceStyle.liquidGlass,
      );
}

/// 字节数 → 原版「通用 → 存储」的占用文本（`22.1 MB` / `10.6 KB`）。
///
/// 原版实测：图片缓存 `已占用 22.1 MB`、日志 `已占用 10.6 KB`（1024 进制、1 位小数）。
String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}
