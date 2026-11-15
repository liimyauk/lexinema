import 'dart:convert';

/// 播放器字幕样式 —— 对应原版 1.2.0 `models/subtitle_style.dart` 的**播放器**侧
/// 样式（与学习模式那份 `settings.learning.subtitleStyle` 是两套，原版串池明确
/// 说明「播放器字幕的外观；和学习模式的字幕样式互不影响」）。
///
/// 键面契约（contract_120）：
/// * `settings.player.subtitleScale` —— 字号缩放（滑块 `player_subtitle_scale_slider`）；
/// * `settings.player.subtitleStyle` —— 单键 JSON，装颜色/位置/背景。
///
/// 面板键证据（全部只在**桌面**串池出现，1.1.1 无）：
/// `player_subtitle_style_panel` / `_close` / `_reset`、
/// `player_subtitle_size_position`、`player_subtitle_font`、
/// `player_subtitle_background`、`player_subtitle_scale_slider`、
/// `player_subtitle_position_slider`、`player_subtitle_opacity_slider`、
/// `player_subtitle_ass_override`。
///
/// JSON 字段名属 D5（AOT 静态无法恢复键序）：沿用学习样式那份的命名习惯
/// （`fontColor` / `backgroundColor` / `backgroundOpacity` + 播放器独有的
/// `positionPercent`），解码对缺字段/坏值全部回落默认，不抛错。
class PlayerSubtitleStyle {
  const PlayerSubtitleStyle({
    required this.fontColor,
    required this.backgroundColor,
    required this.backgroundOpacity,
    required this.positionPercent,
  });

  /// 默认值取学习样式同源色（原文 `#D8D8D8` / 黑底 55%），位置贴底 8%。
  static const PlayerSubtitleStyle fallback = PlayerSubtitleStyle(
    fontColor: 0xFFD8D8D8,
    backgroundColor: 0xFF000000,
    backgroundOpacity: 0.55,
    positionPercent: 8,
  );

  /// 字号缩放的上下限与步长（滑块 `player_subtitle_scale_slider`）。
  static const double minScale = 0.5;
  static const double maxScale = 2.0;
  static const double scaleStep = 0.05;

  /// 位置（距画面底部百分比）上下限：0 = 贴底，40 = 抬到画面中部偏下。
  static const double minPositionPercent = 0;
  static const double maxPositionPercent = 40;

  /// 字体颜色候选（原版色点数未取证，取系统色板 + 原版实测原文色）。
  static const List<int> fontColorOptions = <int>[
    0xFFFFFFFF, // 白
    0xFFD8D8D8, // 浅灰（原版实测原文色）
    0xFFFFD60A, // 黄
    0xFF0A84FF, // 蓝
    0xFF32D74B, // 绿
    0xFFBF5AF2, // 紫
  ];

  /// 背景色候选（首项是原版实测背景黑）。
  static const List<int> backgroundOptions = <int>[
    0xFF000000, // 黑
    0xFF1B1B1D, // 内容区灰
    0xFFFFFFFF, // 白
    0xFF0A84FF, // 蓝
    0xFFBF5AF2, // 紫
    0xFF32D74B, // 绿
  ];

  /// 文字颜色（ARGB int）。
  final int fontColor;

  /// 字幕条背景色（ARGB int）。
  final int backgroundColor;

  /// 背景不透明度（0–1，落 double，与学习样式同口径）。
  final double backgroundOpacity;

  /// 距画面底部的百分比位置（0–40）。
  final double positionPercent;

  /// 键序固定（Dart 的 Map 保序，`jsonEncode` 按序输出）。
  Map<String, Object> toJson() => <String, Object>{
        'fontColor': fontColor,
        'backgroundColor': backgroundColor,
        'backgroundOpacity': backgroundOpacity,
        'positionPercent': positionPercent,
      };

  String encode() => jsonEncode(toJson());

  static PlayerSubtitleStyle fromJson(Map<String, Object?> json) {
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

    return PlayerSubtitleStyle(
      fontColor: intOf('fontColor', fallback.fontColor),
      backgroundColor: intOf('backgroundColor', fallback.backgroundColor),
      backgroundOpacity:
          doubleOf('backgroundOpacity', fallback.backgroundOpacity).clamp(0, 1),
      positionPercent: doubleOf('positionPercent', fallback.positionPercent)
          .clamp(minPositionPercent, maxPositionPercent),
    );
  }

  /// 解析落盘字符串；空/损坏一律回落 [fallback]（不抛错，不中断播放）。
  static PlayerSubtitleStyle decode(String? raw) {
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

  PlayerSubtitleStyle copyWith({
    int? fontColor,
    int? backgroundColor,
    double? backgroundOpacity,
    double? positionPercent,
  }) =>
      PlayerSubtitleStyle(
        fontColor: fontColor ?? this.fontColor,
        backgroundColor: backgroundColor ?? this.backgroundColor,
        backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
        positionPercent: positionPercent ?? this.positionPercent,
      );

  @override
  bool operator ==(Object other) =>
      other is PlayerSubtitleStyle &&
      other.fontColor == fontColor &&
      other.backgroundColor == backgroundColor &&
      other.backgroundOpacity == backgroundOpacity &&
      other.positionPercent == positionPercent;

  @override
  int get hashCode =>
      Object.hash(fontColor, backgroundColor, backgroundOpacity, positionPercent);
}
