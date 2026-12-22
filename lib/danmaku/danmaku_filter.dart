import 'package:flutter/foundation.dart';

import 'danmaku_comment.dart';

/// 弹幕设置快照 —— 对应原版 1.2.0 `models/danmaku_settings.dart`。
///
/// 从 `SettingsStore` 的 `settings.danmaku.*` 取值拼成的不可变快照，
/// 会话/过滤器/渲染层都吃它（不直接依赖 store，测试可注入）。
class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.fontSize = 25,
    this.opacity = 100,
    this.area = 100,
    this.speed = 1.0,
    this.showScroll = true,
    this.showTop = true,
    this.showBottom = true,
    this.showFixed = true,
    this.showColored = true,
    this.conversion = false,
    this.blockRules = const [],
    this.offsetMs = 0,
  });

  final bool enabled;
  final int fontSize;

  /// 不透明度（0–100）。
  final int opacity;

  /// 显示区域（占画面高度百分比，25–100）。
  final int area;

  /// 弹幕速度倍率（0.5–2.0；越大越快 = 停留越短）。
  final double speed;
  final bool showScroll;
  final bool showTop;
  final bool showBottom;
  final bool showFixed;
  final bool showColored;

  /// 简繁转换（开 = 转成简体；本地字符表实现，见
  /// `danmaku/chinese_converter.dart`）。远端源另外会把开关带给 dandanplay 的
  /// `chConvert`，两条路径结果一致。
  final bool conversion;

  /// 屏蔽规则（每行一条：正则优先，解析失败按字面量）。
  final List<String> blockRules;

  /// 弹幕时间偏移（毫秒；正数 = 弹幕整体延后）。落在
  /// `danmaku_selections.offset_ms`，原版「弹幕偏移」面板同口径。
  final int offsetMs;

  DanmakuSettings copyWith({
    bool? enabled,
    int? fontSize,
    int? opacity,
    int? area,
    double? speed,
    bool? showScroll,
    bool? showTop,
    bool? showBottom,
    bool? showFixed,
    bool? showColored,
    bool? conversion,
    List<String>? blockRules,
    int? offsetMs,
  }) =>
      DanmakuSettings(
        enabled: enabled ?? this.enabled,
        fontSize: fontSize ?? this.fontSize,
        opacity: opacity ?? this.opacity,
        area: area ?? this.area,
        speed: speed ?? this.speed,
        showScroll: showScroll ?? this.showScroll,
        showTop: showTop ?? this.showTop,
        showBottom: showBottom ?? this.showBottom,
        showFixed: showFixed ?? this.showFixed,
        showColored: showColored ?? this.showColored,
        conversion: conversion ?? this.conversion,
        blockRules: blockRules ?? this.blockRules,
        offsetMs: offsetMs ?? this.offsetMs,
      );

  @override
  bool operator ==(Object other) =>
      other is DanmakuSettings &&
      other.enabled == enabled &&
      other.fontSize == fontSize &&
      other.opacity == opacity &&
      other.area == area &&
      other.speed == speed &&
      other.showScroll == showScroll &&
      other.showTop == showTop &&
      other.showBottom == showBottom &&
      other.showFixed == showFixed &&
      other.showColored == showColored &&
      other.conversion == conversion &&
      listEquals(other.blockRules, blockRules) &&
      other.offsetMs == offsetMs;

  @override
  int get hashCode => Object.hash(
        enabled,
        fontSize,
        opacity,
        area,
        speed,
        showScroll,
        showTop,
        showBottom,
        showFixed,
        showColored,
        conversion,
        Object.hashAll(blockRules),
        offsetMs,
      );
}

/// 弹幕过滤器 —— 对应原版 1.2.0 `danmaku/danmaku_filter.dart`。
///
/// 过滤口径：类型开关（滚动/顶部/底部/固定）、彩色开关（关 = 只看白色）、
/// 屏蔽规则（每行：先按正则解析，失败按字面量子串）。
class DanmakuFilter {
  DanmakuFilter(this.settings);

  final DanmakuSettings settings;

  late final List<RegExp>? _regexes = _compile();

  List<RegExp>? _compile() {
    if (settings.blockRules.isEmpty) return null;
    final out = <RegExp>[];
    for (final line in settings.blockRules) {
      final rule = line.trim();
      if (rule.isEmpty) continue;
      try {
        out.add(RegExp(rule, caseSensitive: false));
      } on FormatException {
        // 非法正则按字面量处理（转义后作为子串匹配）。
        out.add(RegExp(RegExp.escape(rule), caseSensitive: false));
      }
    }
    return out.isEmpty ? null : out;
  }

  /// 是否放行该条弹幕。
  bool accepts(DanmakuComment c) {
    // 类型开关（原版弹幕类型五片选）。
    if (c.isScroll && !settings.showScroll) return false;
    if (c.isTop && !settings.showTop) return false;
    if (c.isBottom && !settings.showBottom) return false;
    if (c.isFixed && !settings.showFixed) return false;
    if (c.isColored && !settings.showColored) return false;
    // 屏蔽规则。
    final regexes = _regexes;
    if (regexes != null) {
      for (final re in regexes) {
        if (re.hasMatch(c.text)) return false;
      }
    }
    return true;
  }

  /// 过滤并保持时间序。
  List<DanmakuComment> apply(Iterable<DanmakuComment> comments) =>
      [for (final c in comments) if (accepts(c)) c];
}
