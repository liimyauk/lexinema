import 'dart:convert';

import 'package:http/http.dart' as http;

import 'app_log.dart';
import 'log_redactor.dart';

/// 带日志的 HTTP 客户端 —— 对应原版 `services/logging/logged_http_client.dart`。
///
/// 原版每到一个媒体服务器请求都会在 `lexinema.source.<type>` 上留一行，**成功**
/// 落 INFO、**失败**（HTTP 4xx/5xx 或网络异常）落 WARN，形状一致：
/// ```
/// INFO  [lexinema.source.jellyfin] source=1 GET Users/1/Views 200 (12 ms)
/// WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName 401 (1019 ms)
/// ```
/// （第二行取自 `tools/vzcontract/snapshots/orig/logs/lexinema-2026-10-15.log`。）
/// 前缀由调用方决定（媒体源传 `source=<id> `），保证日志契约可断言。
class LoggedHttpClient extends http.BaseClient {
  LoggedHttpClient({
    required http.Client inner,
    this.subsystem = 'lexinema.net',
    this.prefix = '',
    AppLog? log,
    LogRedactor? redactor,
    DateTime Function()? clock,
  })  : _inner = inner,
        _log = log,
        _redactor = redactor ?? LogRedactor(),
        _clock = clock ?? DateTime.now;

  final http.Client _inner;
  final String subsystem;

  /// 行前缀，媒体源传 `source=<id> `。
  final String prefix;
  final AppLog? _log;
  final LogRedactor _redactor;
  final DateTime Function() _clock;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final started = _clock();
    final target = _describe(request);
    try {
      final response = await _inner.send(request);
      // 原版把 4xx/5xx 也当失败：`WARN ... 401 (1019 ms)`。状态与耗时照落，
      // 只是级别换成 WARN（证据见文件头注释）。
      _write(
        response.statusCode >= 400 ? LogLevel.warn : LogLevel.info,
        '$target ${response.statusCode} (${_elapsed(started)} ms)',
      );
      return response;
    } catch (error) {
      _write(LogLevel.warn,
          '$target failed (${_elapsed(started)} ms) error=$error');
      rethrow;
    }
  }

  @override
  void close() => _inner.close();

  int _elapsed(DateTime started) => _clock().difference(started).inMilliseconds;

  void _write(LogLevel level, String message) {
    final log = _log ?? AppLog.instance;
    if (log == null) return;
    final line = '$prefix$message';
    if (level == LogLevel.info) {
      log.info(subsystem, line);
    } else {
      log.warn(subsystem, line);
    }
  }

  /// `POST Users/AuthenticateByName?x=1`（脱敏后）。
  String _describe(http.BaseRequest request) {
    final uri = _redactor.redactUri(request.url);
    final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
    return '${request.method.toUpperCase()} '
        '${path.isEmpty ? '/' : path}${uri.hasQuery ? '?${uri.query}' : ''}';
  }
}

/// 便于在日志里打印一段 JSON（已脱敏）。
String redactedJson(Object? value, [LogRedactor? redactor]) {
  final text = value is String ? value : jsonEncode(value);
  return (redactor ?? LogRedactor()).redact(text);
}
