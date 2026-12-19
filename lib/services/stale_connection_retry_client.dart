import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'network_exception.dart';

/// 陈旧连接重试客户端 —— 对应原版 `services/stale_connection_retry_client.dart`。
///
/// 媒体服务器（Emby/Jellyfin/Plex）都跑在 keep-alive 长连接上。对端（或中间的
/// NAT/反向代理）会在空闲后单方面关掉连接，此时下一个请求会以
/// `ClientException: Connection closed before full header was received` 之类的
/// 形态失败 —— **同一条请求重试即可成功**。
///
/// 本客户端只在 [isStaleConnectionError] 为真时重试，且只对可重放 body 的
/// [http.Request] 生效（`MultipartRequest`/`StreamedRequest` 的 body 是单次流，
/// 不能重放，直接透传，避免半途重发造成服务端状态错乱）。
class StaleConnectionRetryClient extends http.BaseClient {
  StaleConnectionRetryClient({
    required http.Client Function() clientFactory,
    this.maxAttempts = 3,
    this.retryDelay = Duration.zero,
  })  : assert(maxAttempts >= 1),
        _clientFactory = clientFactory,
        _inner = clientFactory();

  /// 重建内层客户端（陈旧连接通常整池都脏了，重试要换新连接）。
  final http.Client Function() _clientFactory;

  /// 单条请求的最大尝试次数（含首次）。
  final int maxAttempts;

  /// 两次尝试之间的等待。默认 0，避免给播放路径引入额外延迟。
  final Duration retryDelay;

  http.Client? _inner;
  int retryCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request is http.Request ? request.bodyBytes : null;

    for (var attempt = 1;; attempt++) {
      final attemptRequest = attempt == 1 ? request : _clone(request, body);
      final currentClient = _client;
      try {
        return await currentClient.send(attemptRequest);
      } catch (error) {
        final canRetry = body != null &&
            attempt < maxAttempts &&
            isStaleConnectionError(error);
        if (!canRetry) rethrow;
        retryCount++;
        await _reset(currentClient);
        if (retryDelay > Duration.zero) await Future<void>.delayed(retryDelay);
      }
    }
  }

  http.Client get _client => _inner ??= _clientFactory();

  Future<void> _reset(http.Client failed) async {
    if (!identical(_inner, failed)) return;
    _inner = null;
    try {
      failed.close();
    } catch (_) {
      // 关闭脏连接本身失败无所谓。
    }
  }

  @override
  void close() {
    _inner?.close();
    _inner = null;
  }

  /// 重放 body：仅 [http.Request] 可用（body 已在内存里）。
  http.BaseRequest _clone(http.BaseRequest original, List<int>? body) {
    if (original is http.Request && body != null) {
      return http.Request(original.method, original.url)
        ..headers.addAll(original.headers)
        ..bodyBytes = body
        ..followRedirects = original.followRedirects
        ..maxRedirects = original.maxRedirects
        ..persistentConnection = original.persistentConnection;
    }
    return original;
  }
}

/// 诊断辅助：把 `SocketException` 归一成原版文案（供 UI 展示）。
String describeNetworkError(Object error) {
  if (error is SourceUnreachableException) return SourceUnreachableException.message;
  if (error is SocketException) {
    return '${SourceUnreachableException.message} (${error.message})';
  }
  return error.toString();
}
