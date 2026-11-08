/// 网速计量 —— 对应原版 1.1.1 `playback/network_speed.dart`。
///
/// 数据源是 mpv 的 `cache-speed` 属性（网络流进缓存的字节/秒；仅远端流有意义，
/// 本地文件恒 0）。显示层做一次滑动平均让数字不跳：
///
/// * `add(bytesPerSecond)` 每秒喂一次当前采样；
/// * `clear()` 对应池 token `clearNetworkSpeed` —— 暂停/停止/换片时清零，
///   避免挂着上一次的旧值。
///
/// 展示格式原版未取证（D5）；采用 `12.3 MB/s` 常规形态。
library;

import 'dart:math';

/// 网速采样器（滑动窗口平均）。
class NetworkSpeed {
  NetworkSpeed({this.windowSize = 5});

  /// 参与平均的最近采样数（1s 一个采样 → 5s 窗口）。
  final int windowSize;
  final List<double> _samples = <double>[];

  /// 当前展示值（字节/秒；窗口平均，无数据为 0）。
  double get bytesPerSecond {
    if (_samples.isEmpty) return 0;
    final sum = _samples.reduce((a, b) => a + b);
    return sum / _samples.length;
  }

  void add(num bytesPerSecond) {
    _samples.add(max(0, bytesPerSecond.toDouble()));
    while (_samples.length > windowSize) {
      _samples.removeAt(0);
    }
  }

  /// 清零（暂停/停止/换片）。
  void clear() => _samples.clear();

  /// 展示文本；低于 1 KB/s 显示 `0 B/s`，负值/NaN 同样归零。
  String format() => formatBytesPerSecond(bytesPerSecond);

  static String formatBytesPerSecond(double bytes) {
    if (!bytes.isFinite || bytes <= 0) return '0 B/s';
    const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
    var value = bytes;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final text = value >= 100
        ? value.round().toString()
        : value.toStringAsFixed(value >= 10 ? 1 : 2);
    return '$text ${units[unit]}';
  }
}
