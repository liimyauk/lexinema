/// 网络层错误类型与文案 —— 对应原版 `services/network_exception.dart`。
///
/// 原版把「连不上源」这一族错误归一化后，在 UI 上落同一句话（契约
/// `contract/errors.txt`）：
/// ```
/// Could not reach the source. Check the address and your network.
/// ```
/// 这里复刻同一文案与判据，供各媒体源复用。
library;

import 'dart:io';

/// 源不可达（地址错/网络断/服务未起）。UI 层据此落统一文案。
class SourceUnreachableException implements Exception {
  const SourceUnreachableException(this.detail, {this.uri});

  final String detail;
  final Uri? uri;

  /// 原版文案（逐字）。
  static const String message =
      'Could not reach the source. Check the address and your network.';

  @override
  String toString() => '$message ($detail)';
}

/// 会话建立失败（登录/握手/协议协商阶段）。
class SessionEstablishException implements Exception {
  const SessionEstablishException(this.target, [this.detail]);

  final String target;
  final Object? detail;

  /// 原版文案前缀（`Failed to establish session with `）。
  @override
  String toString() => 'Failed to establish session with $target'
      '${detail == null ? '' : ': $detail'}';
}

/// 原版 `Failed to establish session with ` —— 供 smb/ftp 源在会话阶段抛出。
const String failedToEstablishSession = 'Failed to establish session with ';

/// 这些片段出现即视为陈旧连接（大小写不敏感）。
///
/// 判据只覆盖「连接被对端单方面关掉」这一类；**不**覆盖 DNS/超时/证书错误
/// （那些重试也没用，只会拖慢失败反馈）。
const List<String> staleConnectionFragments = <String>[
  'connection closed before full header was received',
  'connection closed',
  'connection reset by peer',
  'broken pipe',
  'software caused connection abort',
  'connection abort',
  'connection terminated',
  'connection was closed',
  'socket has been closed',
  'connection pool is empty',
];

/// 该错误是否属于「陈旧连接」。
///
/// `package:http` 的 `ClientException` 与 `dart:io` 的 `SocketException` 都靠
/// `toString()` / `osError` 文本判定，因此本文件不必 import `package:http`。
bool isStaleConnectionError(Object error) {
  var text = error.toString();
  if (error is SocketException) {
    text = '$text ${error.message} ${error.osError?.message ?? ''}';
  }
  final lower = text.toLowerCase();
  return staleConnectionFragments.any(lower.contains);
}
