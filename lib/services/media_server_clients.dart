import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'logging/app_log.dart';
import 'logging/logged_http_client.dart';
import 'proxy_service.dart';
import 'stale_connection_retry_client.dart';

/// 媒体服务器 HTTP 客户端装配 —— 对齐原版在各源客户端构造处拼装的链：
///
/// ```
/// 系统代理(IOClient.findProxy)
///   └─ 陈旧连接重试 (StaleConnectionRetryClient)
///        └─ 脱敏请求日志 (LoggedHttpClient)
/// ```
///
/// 日志放在**最外层**：一次请求重试了 N 次也只留最终一行，且耗时包含重试，
/// 与原版 `source=<id> GET Items 200 (12 ms)` 的观测语义一致。
class MediaServerClients {
  MediaServerClients({
    this.proxy,
    this.log,
    this.connectTimeout = const Duration(seconds: 20),
    this.maxAttempts = 3,
  });

  /// 系统代理（默认不设 = DIRECT）。
  final ProxySettings? proxy;
  final AppLog? log;
  final Duration connectTimeout;
  final int maxAttempts;

  /// 建一条客户端链。[subsystem] 决定日志落点，[prefix] 为行前缀
  /// （媒体源传 `source=<id> `）。
  ///
  /// [logged] = false 时去掉脱敏日志层（学习层的词典/翻译/TTS 请求走同一
  /// 代理+重试链，但原版没有 `lexinema.learning` 的请求行证据，不发明日志）。
  http.Client create({
    required String subsystem,
    String prefix = '',
    http.Client Function()? transport,
    bool logged = true,
  }) {
    final factory = transport ??
        () {
          final io = HttpClient()..connectionTimeout = connectTimeout;
          final proxyUri = proxy?.proxyUri;
          if (proxyUri != null) {
            io.findProxy = (_) => 'PROXY ${proxyUri.host}:${proxyUri.port}';
          }
          return IOClient(io);
        };
    final retry = StaleConnectionRetryClient(
      clientFactory: factory,
      maxAttempts: maxAttempts,
    );
    if (!logged) return retry;
    return LoggedHttpClient(
      inner: retry,
      subsystem: subsystem,
      prefix: prefix,
      log: log,
    );
  }
}
