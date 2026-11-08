/// 服务器地址探活 —— 1.1.1 多地址连接的 Emby/Jellyfin 侧
/// （token `systemInfoPublicGet`：`GET /System/Info/Public`，无需认证，
/// 1.1.1 池新增该调用；与 Plex 侧的 `probePlexAddresses` 分属两套端点）。
///
/// 次序语义与 Plex 一致：首选地址在前，逐个 GET `<base>/System/Info/Public`
/// （2s 超时），第一个 200 胜出；全部失败返回 null（调用方落
/// 「服务器的地址都连不上」契约文案）。
library;

import 'package:http/http.dart' as http;

/// 逐个探活；返回第一个响应 200 的归一化地址，全部失败返回 null。
Future<String?> probeServerAddresses(
  List<String> candidates,
  http.Client client, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  for (final candidate in candidates) {
    final base = normalizeServerBase(candidate);
    if (base.isEmpty) continue;
    try {
      final res = await client
          .get(Uri.parse('$base/System/Info/Public'),
              headers: {'Accept': 'application/json'})
          .timeout(timeout);
      if (res.statusCode == 200) return base;
    } catch (_) {
      // 下一个候选。
    }
  }
  return null;
}

/// 去尾斜杠并补 scheme（与 Jellyfin 网关同款宽容归一化）。
String normalizeServerBase(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return value;
  if (!value.startsWith('http://') && !value.startsWith('https://')) {
    value = 'http://$value';
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}
