import 'dart:async';

import 'package:media_kit/media_kit.dart';

import '../services/logging/app_log.dart';

/// mpv 日志桥 —— 对应原版把 libmpv 日志转发到 `lexinema.playback.mpv` 的那一层。
///
/// 行格式（原版动态证据，逐字）：
///
/// ```
/// WARN  [lexinema.playback.mpv] [media_kit] error: error: property not found _setProperty(osc, 1)
/// WARN  [lexinema.playback.mpv] [lavf] error: Failed to create file cache.
/// ```
///
/// 即 `[<prefix>] <level>: <text>`，前缀与级别都是 mpv 自己给的
/// （media_kit 的 `PlayerLog(prefix, level, text)` 原样透传）；
/// 行内的 **WARN** 是 原版 自己的级别列：mpv 的 `error`/`fatal` 归 WARN
/// （播放不因此中断，属"可继续"的问题），`warn` 也归 WARN，其余降为 DEBUG。
class MpvLogBridge {
  MpvLogBridge({this.player, this.subsystem = defaultSubsystem});

  static const String defaultSubsystem = 'lexinema.playback.mpv';

  /// 播放器实例；`null` 表示只做格式转换（单元测试用，不建 libmpv 上下文）。
  final Player? player;
  final String subsystem;

  StreamSubscription<PlayerLog>? _sub;

  /// 订阅 `player.stream.log`；无播放器时不订阅（[forward] 仍可单独调用）。
  void start() {
    final p = player;
    if (p == null) return;
    _sub ??= p.stream.log.listen(forward);
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }

  /// 单行格式化（供测试与复用）。
  static String formatLine(PlayerLog log) =>
      '[${log.prefix}] ${log.level}: ${log.text}';

  /// 原版 日志级别映射。
  static LogLevel levelFor(String mpvLevel) {
    switch (mpvLevel.trim().toLowerCase()) {
      case 'fatal':
      case 'error':
      case 'warn':
        return LogLevel.warn;
      default:
        return LogLevel.debug;
    }
  }

  void forward(PlayerLog log) {
    final line = formatLine(log);
    switch (levelFor(log.level)) {
      case LogLevel.warn:
        AppLog.w(subsystem, line);
      case LogLevel.error:
        AppLog.e(subsystem, line);
      case LogLevel.info:
        AppLog.i(subsystem, line);
      case LogLevel.debug:
        AppLog.d(subsystem, line);
    }
  }
}
