/// Plex 多地址连接 —— 对应原版 1.1.1 `sources/plex/plex_connections.dart`
/// （token `decodePlexConnections` / `encodePlexConnections` /
/// `plexConnectionOrder` / `probePlexAddresses` / `_detectPlexAddress`）。
///
/// 形态（1.1.1 schema v8 给 `sources` 加的 `connections_json` 列）：
/// ```json
/// {"candidates": ["https://plex.example:32400", "http://192.168.1.5:32400"],
///  "preferred": "http://192.168.1.5:32400"}
/// ```
/// * `candidates`：连接候选全集（plex.tv `/resources` 的 `Connections[]`，
///   含 local/relay；加用户手动输入的地址）；
/// * `preferred`：用户在源表单「高级选项 → 首选地址」里选的地址（null = 自动）。
///
/// 连接次序（`plexConnectionOrder` 语义）：preferred 优先，其余保持 plex.tv
/// 返回顺序（本地在前、relay 在后），逐个 `GET /identity` 探活，第一个成功者
/// 胜出；全部失败即「服务器的地址都连不上」。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class PlexConnectionPlan {
  const PlexConnectionPlan({
    this.candidates = const <String>[],
    this.preferred,
  });

  final List<String> candidates;

  /// 首选地址（用户选定；null = 自动排序）。
  final String? preferred;

  static const PlexConnectionPlan empty = PlexConnectionPlan();

  bool get isEmpty => candidates.isEmpty && preferred == null;

  /// 探活/连接次序：preferred 在前，其余按原顺序去重。
  List<String> get ordered {
    final out = <String>[];
    final preferred = this.preferred;
    if (preferred != null && preferred.isNotEmpty) out.add(preferred);
    for (final candidate in candidates) {
      if (!out.contains(candidate)) out.add(candidate);
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'candidates': candidates,
        if (preferred != null) 'preferred': preferred,
      };

  static PlexConnectionPlan fromJson(dynamic decoded) {
    if (decoded is! Map) return empty;
    final list = (decoded['candidates'] ?? const []) as List;
    return PlexConnectionPlan(
      candidates: list.map((e) => e.toString()).toList(),
      preferred: (decoded['preferred'] as String?)?.isEmpty == true
          ? null
          : decoded['preferred'] as String?,
    );
  }
}

/// `connections_json` 列的编码/解码（无效 JSON/形态不符都按空计划处理）。
PlexConnectionPlan decodePlexConnections(String? json) {
  if (json == null || json.isEmpty) return PlexConnectionPlan.empty;
  try {
    return PlexConnectionPlan.fromJson(jsonDecode(json));
  } catch (_) {
    return PlexConnectionPlan.empty;
  }
}

String encodePlexConnections(PlexConnectionPlan plan) =>
    jsonEncode(plan.toJson());

/// 把 plex.tv 资源的连接列表折叠成候选集：URI 去重保序
/// （plex.tv 已把 local 排在前面，relay 在后）。
PlexConnectionPlan planFromResources(List<String> uris, {String? preferred}) {
  final candidates = <String>[];
  for (final uri in uris) {
    if (uri.isNotEmpty && !candidates.contains(uri)) candidates.add(uri);
  }
  return PlexConnectionPlan(candidates: candidates, preferred: preferred);
}

/// 逐个探活（`GET <base>/identity`，2s 超时）：返回第一个响应 200 的地址，
/// 全部失败返回 null（`probePlexAddresses` 语义）。
Future<String?> probePlexAddresses(
  List<String> candidates,
  http.Client client, {
  String? token,
  Duration timeout = const Duration(seconds: 2),
}) async {
  for (final candidate in candidates) {
    try {
      final base = normalizePlexBase(candidate);
      final res = await client
          .get(
            Uri.parse('$base/identity'),
            headers: {
              'Accept': 'application/json',
              if (token != null && token.isNotEmpty)
                'X-Plex-Token': token,
            },
          )
          .timeout(timeout);
      if (res.statusCode == 200) return base;
    } catch (_) {
      // 下一个候选。
    }
  }
  return null;
}

/// 与 [PlexSource] 同款宽容归一化（补 scheme、去尾斜杠）。
String normalizePlexBase(String raw) {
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
