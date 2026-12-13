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
    this.proxyResolver,
    this.log,
    this.connectTimeout = const Duration(seconds: 20),
    this.maxAttempts = 3,
  });

  /// 系统代理（默认不设 = DIRECT）。
  final ProxySettings? proxy;

  /// 动态代理求值器（1.2.1：支持运行时切换系统代理/自定义代理/关闭代理）。
  final ProxySettings? Function()? proxyResolver;
  final AppLog? log;
  final Duration connectTimeout;
  final int maxAttempts;

  /// 建一条客户端链。[subsystem] 决定日志落点，[prefix] 为行前缀
  /// （媒体源传 `source=<id> `）。
  ///
  /// [logged] = false 时去掉脱敏日志层（学习层的词典/翻译/TTS 请求走同一
  /// 代理+重试链，但原版没有 `lexinema.learning` 的请求行证据，不发明日志）。
  /// [proxyOverride] 为单源代理覆盖求值器（1.2.1：服务器与文件源可单独设代理）。
  http.Client create({
    required String subsystem,
    String prefix = '',
    http.Client Function()? transport,
    bool logged = true,
    ProxySettings? Function()? proxyOverride,
  }) {
    final factory = transport ??
        () {
          final io = HttpClient()..connectionTimeout = connectTimeout;
          final effective =
              proxyOverride != null ? proxyOverride() : (proxyResolver?.call() ?? proxy);
          final proxyUri = effective?.proxyUri;
          if (proxyUri != null) {
            io.findProxy = (_) => 'PROXY ${proxyUri.host}:${proxyUri.port}';
            if (effective != null && effective.requiresAuth) {
              io.addProxyCredentials(
                proxyUri.host,
                proxyUri.port,
                '',
                HttpClientBasicCredentials(
                  effective.username,
                  effective.password,
                ),
              );
            }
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
