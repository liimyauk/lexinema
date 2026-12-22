import 'dart:convert';

import 'package:http/http.dart' as http;

import '../services/logging/app_log.dart';
import 'danmaku_comment.dart';

/// dandanplay 弹幕客户端 —— 对应原版 1.2.0 `danmaku/dandanplay_client.dart`。
///
/// 协议（dandanplay API v2 通用口径）：
/// * `POST {api}/api/v2/match` —— 按文件名/哈希匹配剧集；
/// * `GET  {api}/api/v2/comment/{episodeId}?withRelated=true&chConvert=N`
///   —— 拉取弹幕（`comments[].p = "time,mode,color,…"`）。
///
/// **API 基址可配置**：1.2.0 起原版二进制里没有硬编码弹幕主机，数据源随
/// `settings.danmaku.apis` 走（取第一行；空 = 官方 api.dandanplay.net）。
/// 自建/镜像部署大多不做鉴权；官方 API 的 AppId 签名头未取证（D5），缺省不发。
class DandanplayClient {
  DandanplayClient({
    String? apiBase,
    http.Client? client,
    AppLog? log,
  })  : apiBase = (apiBase == null || apiBase.trim().isEmpty)
            ? defaultApiBase
            : apiBase.trim().replaceAll(RegExp(r'/+$'), ''),
        _ownsClient = client == null,
        client = client ?? http.Client();

  /// 官方默认源（1.0.0 契约 `contract/endpoints.txt` 的
  /// `/api.dandanplay.net/api/v2/`）。
  static const String defaultApiBase = 'https://api.dandanplay.net';

  /// 弹幕日志子系统（原版 `lexinema.danmaku`）。
  static const String subsystem = 'lexinema.danmaku';

  final String apiBase;
  final http.Client client;
  final bool _ownsClient;

  /// 关闭自建的 HTTP 客户端（注入外部 client 时不关闭）。
  void close() {
    if (_ownsClient) client.close();
  }

  /// 按文件名匹配剧集（`matchMode=fileNameOnly`；媒体哈希路径
  /// `Failed to hash media for danmaku match` 属 D5，本轮仅文件名匹配）。
  Future<List<DanmakuMatch>> match(String fileName) async {
    final res = await client.post(
      Uri.parse('$apiBase/api/v2/match'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'fileName': fileName,
        'matchMode': 'fileNameOnly',
      }),
    );
    if (res.statusCode != 200) {
      AppLog.w(subsystem, 'Failed to load danmaku');
      throw const DandanplayException();
    }
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final matches = (data is Map ? data['matches'] : null) as List? ?? const [];
    return [
      for (final m in matches.whereType<Map>())
        if ((m['episodeId'] ?? 0) != 0)
          DanmakuMatch(
            episodeId: (m['episodeId'] as num).toInt(),
            animeTitle: (m['animeTitle'] ?? '').toString(),
            episodeTitle: (m['episodeTitle'] ?? '').toString(),
          ),
    ];
  }

  /// 拉取某集弹幕；[chConvert] 0=原始 1=简体 2=繁体（设置「弹幕简繁转换」接这里）。
  Future<List<DanmakuComment>> comments(int episodeId,
      {int chConvert = 0}) async {
    final res = await client.get(
      Uri.parse('$apiBase/api/v2/comment/$episodeId')
          .replace(queryParameters: {
        'withRelated': 'true',
        'chConvert': '$chConvert',
      }),
    );
    if (res.statusCode != 200) {
      AppLog.w(subsystem, 'Failed to load danmaku');
      throw const DandanplayException();
    }
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final comments = (data is Map ? data['comments'] : null) as List? ?? const [];
    final out = <DanmakuComment>[];
    for (final c in comments.whereType<Map>()) {
      final p = (c['p'] ?? '').toString();
      final text = (c['m'] ?? '').toString();
      if (p.isEmpty || text.isEmpty) continue;
      out.add(DanmakuComment.fromDandanplay(p, text));
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }
}

/// 请求失败（非 200）。
class DandanplayException implements Exception {
  const DandanplayException();
}
