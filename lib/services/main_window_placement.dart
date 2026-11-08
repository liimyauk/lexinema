import 'dart:convert';

import 'package:flutter/services.dart';

import 'settings_store.dart';

/// 主窗口位置/尺寸 —— 对应原版 `services/main_window_placement.dart`。
///
/// 落盘契约（原版 defaults 域实测）：
/// ```
/// "window.main.placement" = "{\"version\":1,\"x\":56.0,\"y\":426.0,\"width\":720.0,\"height\":520.0,\"scale\":1.0,\"state\":\"normal\"}";
/// ```
/// 即值是**字符串形式的 JSON**（不是 plist 字典），键序为
/// `version, x, y, width, height, scale, state`，数值一律带 `.0`。
class WindowPlacement {
  const WindowPlacement({
    this.version = 1,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.scale = 1.0,
    this.state = normal,
  });

  static const int currentVersion = 1;
  static const String normal = 'normal';
  static const String maximized = 'maximized';
  static const String fullscreen = 'fullscreen';

  final int version;
  final double x;
  final double y;
  final double width;
  final double height;
  final double scale;

  /// `normal` / `maximized` / `fullscreen`（原版实测值为 `normal`）。
  final String state;

  /// 原版逐字形态：`{"version":1,"x":56.0,"y":426.0,"width":720.0,"height":520.0,"scale":1.0,"state":"normal"}`。
  String toJsonString() => jsonEncode(<String, Object?>{
        'version': version,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'scale': scale,
        'state': state,
      });

  Map<String, Object?> toMap() => <String, Object?>{
        'version': version,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'scale': scale,
        'state': state,
      };

  factory WindowPlacement.fromMap(Map<Object?, Object?> map) => WindowPlacement(
        version: _asInt(map['version']) ?? currentVersion,
        x: _asDouble(map['x']) ?? 0,
        y: _asDouble(map['y']) ?? 0,
        width: _asDouble(map['width']) ?? 0,
        height: _asDouble(map['height']) ?? 0,
        scale: _asDouble(map['scale']) ?? 1.0,
        state: (map['state'] as String?) ?? normal,
      );

  /// 解析；不是合法 JSON 或缺少必需字段时返回 null（原版对坏值走默认窗口）。
  static WindowPlacement? tryParse(String? json) {
    if (json == null || json.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map) return null;
      final placement = WindowPlacement.fromMap(decoded);
      if (placement.width <= 0 || placement.height <= 0) return null;
      return placement;
    } on FormatException {
      return null;
    }
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static double? _asDouble(Object? value) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  @override
  String toString() => toJsonString();
}

/// 窗口几何平台能力（原生侧读/写真实 `NSWindow.frame`）。
abstract class WindowGeometry {
  Future<WindowPlacement?> capture();

  Future<void> apply(WindowPlacement placement);
}

/// 走原生 `lexinema/window` 通道（macOS Runner 侧实现）。
class MethodChannelWindowGeometry implements WindowGeometry {
  MethodChannelWindowGeometry({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('lexinema/window');

  final MethodChannel _channel;

  @override
  Future<WindowPlacement?> capture() async {
    final result = await _channel.invokeMethod<Map<Object?, Object?>>('capture');
    if (result == null) return null;
    return WindowPlacement.fromMap(result);
  }

  @override
  Future<void> apply(WindowPlacement placement) => _channel.invokeMethod<void>(
      'apply', <String, Object?>{'placement': placement.toJsonString()});
}

/// 读写 `window.main.placement`。
class MainWindowPlacement {
  MainWindowPlacement({
    required this.settings,
    WindowGeometry? geometry,
  }) : geometry = geometry ?? MethodChannelWindowGeometry();

  final SettingsStore settings;
  final WindowGeometry geometry;

  static const String key = 'window.main.placement';

  /// 读回已保存的位置（无/坏值时 null）。
  Future<WindowPlacement?> read() async =>
      WindowPlacement.tryParse(settings.raw(key)?.toString());

  /// 抓取当前窗口几何并落盘（原版在窗口移动/缩放后写）。
  ///
  /// 无原生窗口（测试/非 macOS）时返回 null。
  Future<WindowPlacement?> captureAndSave() async {
    final WindowPlacement? placement;
    try {
      placement = await geometry.capture();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
    if (placement == null) return null;
    await save(placement);
    return placement;
  }

  Future<void> save(WindowPlacement placement) =>
      settings.setValue(key, placement.toJsonString());

  /// 启动时把上次的位置应用回窗口；没有记录或平台不支持时返回 false。
  Future<bool> restore() async {
    final placement = await read();
    if (placement == null) return false;
    try {
      await geometry.apply(placement);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
