import 'dart:io';

import 'package:path/path.dart' as p;

import 'log_file_sink.dart';
import 'log_redactor.dart';

/// 日志级别。原版行内级别列宽固定 5（`INFO ` / `WARN ` / `ERROR` / `DEBUG`）。
enum LogLevel { debug, info, warn, error }

/// 应用日志 —— 对应原版 `services/logging/app_log.dart`。
///
/// 行格式（原版实测，逐字符对齐）：
/// ```
/// 2026-10-16T08:58:31.232+08:00 INFO  [lexinema.app] Session started os=macos osVersion=… locale=zh-Hans-CN mode=release
/// ```
/// 即 `本地时间(含毫秒+时区偏移) 级别(左对齐5列) [子系统] 消息`。
///
/// 子系统名取自契约（`contract/log_subsystems.txt`，一律以 `lexinema.` 开头）；
/// `lexinema.source.<type>` 与 `lexinema.source.<id>` 两种形态原版都用，见 [source]。
///
/// 注意：静态提取的 `contract/log_subsystems.txt` **漏了** `lexinema.source.emby`
/// （只有 `lexinema.source.jellyfin`），但原版动态日志证据
/// `tools/vzcontract/snapshots/orig/logs/lexinema-2026-10-15.log` 第 6 行确有
/// `WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName 401 (1019 ms)`。
/// 即 Emby 与 Jellyfin **各用各的子系统**（`lexinema.source.emby` /
/// `lexinema.source.jellyfin`），只是共用同一套协议实现。以证据为准，这里补齐。
class AppLog {
  AppLog({
    required this.sink,
    LogRedactor? redactor,
    DateTime Function()? clock,
  })  : _redactor = redactor ?? LogRedactor(),
        _clock = clock ?? DateTime.now;

  /// 进程内默认实例（`main()` 启动日志后设置）。
  static AppLog? instance;

  final LogFileSink sink;
  final LogRedactor _redactor;
  final DateTime Function() _clock;

  /// 子系统命名空间前缀。
  static const String namespace = 'lexinema';

  /// 契约里的子系统全集（`contract/log_subsystems.txt`）。
  static const List<String> subsystems = <String>[
    'lexinema.app',
    'lexinema.db',
    'lexinema.learning',
    'lexinema.media',
    'lexinema.net',
    'lexinema.open_files',
    'lexinema.playback',
    'lexinema.playback.mpv',
    'lexinema.playback.native',
    'lexinema.playback.preview',
    'lexinema.scrape',
    'lexinema.scraper',
    'lexinema.source.bridge',
    'lexinema.source.emby',
    'lexinema.source.ftp',
    'lexinema.source.jellyfin',
    'lexinema.source.local',
    'lexinema.source.nfs',
    'lexinema.source.plex',
    'lexinema.source.smb',
    'lexinema.source.webdav',
    'lexinema.sources',
    'lexinema.sqlite',
    'lexinema.subtitles',
    'lexinema.sync',
    'lexinema.telemetry',
    'lexinema.update',
    'lexinema.window',
  ];

  /// 媒体源子系统：`source=<id>` 行用 `lexinema.source.<type>`，
  /// 与契约里的 `lexinema.source.jellyfin` 这类标签一致。
  ///
  /// [type] 传**源类型名**（`emby` / `jellyfin` / `plex` / `smb` …），
  /// 即 `SourceKind.name`：Emby 源落 `lexinema.source.emby`，Jellyfin 源落
  /// `lexinema.source.jellyfin`（原版动态日志实测两者并存）。
  static String source(String type) => '$namespace.source.$type';

  /// 创建并启动一份日志（目录 `<support>/logs`）。
  static AppLog start(Directory supportDir,
      {DateTime Function()? clock, int? maxFileBytes}) {
    final log = AppLog(
      sink: LogFileSink(
        directory: Directory(p.join(supportDir.path, 'logs')),
        clock: clock,
        maxFileBytes: maxFileBytes ?? 8 * 1024 * 1024,
      ),
      clock: clock,
    );
    instance = log;
    log.sink.prune();
    return log;
  }

  static bool get isStarted => instance != null;

  /// 无需实例即可用的写入口（未启动时静默丢弃）。
  static void write(LogLevel level, String subsystem, String message) {
    instance?.log(level, subsystem, message);
  }

  static void i(String subsystem, String message) =>
      write(LogLevel.info, subsystem, message);
  static void w(String subsystem, String message) =>
      write(LogLevel.warn, subsystem, message);
  static void e(String subsystem, String message) =>
      write(LogLevel.error, subsystem, message);
  static void d(String subsystem, String message) =>
      write(LogLevel.debug, subsystem, message);

  void log(LogLevel level, String subsystem, String message) {
    sink.write(format(level, subsystem, message));
  }

  void info(String subsystem, String message) =>
      log(LogLevel.info, subsystem, message);
  void warn(String subsystem, String message) =>
      log(LogLevel.warn, subsystem, message);
  void error(String subsystem, String message) =>
      log(LogLevel.error, subsystem, message);
  void debug(String subsystem, String message) =>
      log(LogLevel.debug, subsystem, message);

  /// 组装一行（含换行；内容先过脱敏）。
  String format(LogLevel level, String subsystem, String message) {
    final tag = subsystem.startsWith('$namespace.') ? subsystem : '$namespace.$subsystem';
    return '${formatTimestamp(_clock())} ${levelColumn(level)} '
        '[$tag] ${_redactor.redact(message)}\n';
  }

  /// 级别列：左对齐 5 列，后接一个空格（`INFO  [` / `ERROR [`）。
  static String levelColumn(LogLevel level) =>
      level.name.toUpperCase().padRight(5);

  /// `2026-10-16T08:58:31.232+08:00`。
  static String formatTimestamp(DateTime time) {
    final t = time.isUtc ? time.toLocal() : time;
    final offset = t.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final abs = offset.abs();
    final b = StringBuffer()
      ..write(t.year.toString().padLeft(4, '0'))
      ..write('-')
      ..write(t.month.toString().padLeft(2, '0'))
      ..write('-')
      ..write(t.day.toString().padLeft(2, '0'))
      ..write('T')
      ..write(t.hour.toString().padLeft(2, '0'))
      ..write(':')
      ..write(t.minute.toString().padLeft(2, '0'))
      ..write(':')
      ..write(t.second.toString().padLeft(2, '0'))
      ..write('.')
      ..write(t.millisecond.toString().padLeft(3, '0'))
      ..write(sign)
      ..write(abs.inHours.toString().padLeft(2, '0'))
      ..write(':')
      ..write((abs.inMinutes % 60).toString().padLeft(2, '0'));
    return b.toString();
  }

  /// 打开日志目录；失败时按原版文案记录。
  Future<bool> openLogFolder() async {
    final ok = await sink.openInFileManager();
    if (!ok) {
      warn('lexinema.app', 'Could not open the log folder: ${sink.directory.path}');
    }
    return ok;
  }

  Future<void> flush() => sink.flush();

  Future<void> dispose() async {
    await sink.dispose();
    if (identical(instance, this)) instance = null;
  }
}
