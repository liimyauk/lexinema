import 'dart:convert';

import 'package:http/http.dart' as http;

import '../db/learning_cache_repository.dart';
import '../services/logging/app_log.dart';

/// 字幕/取词翻译 —— 对应原版 `learning/subtitle_translator.dart`。
///
/// 双通道与原版二进制取证一致（`contract/hosts_paths.txt`）：
/// 1. 主通道：`https://translate.google.com/translate_a/single`（`client=gtx`）；
/// 2. 备用：`https://edge.microsoft.com/translate/translatetext`（`/translate/auth` 取 Bearer）。
///
/// 结果落 `translation_cache`（`cache_key` → `translation` + `size_bytes` +
/// `last_access_ms`），超预算按 `last_access_ms` 最旧优先驱逐（LRU，见
/// `LearningCacheRepository.evictTranslations`）。
class SubtitleTranslator {
  SubtitleTranslator({
    required this.repository,
    http.Client? client,
    this.log,
    this.maxCacheBytes = defaultMaxCacheBytes,
    this.timeout = const Duration(seconds: 8),
  }) : _client = client ?? http.Client();

  static const String subsystem = 'lexinema.learning';

  /// 契约错误文案（`contract/errors.txt`）。
  static const String failedToReadCache = 'Failed to read translation cache';
  static const String failedToWriteCache = 'Failed to write translation cache';

  /// 翻译缓存预算。原版取值属 D5，这里取 8 MiB（与日志单文件上限同量级）。
  static const int defaultMaxCacheBytes = 8 * 1024 * 1024;

  final LearningCacheRepository repository;
  final AppLog? log;
  final int maxCacheBytes;
  final Duration timeout;

  final http.Client _client;
  final Map<String, Future<String>> _inflight = {};
  String? _edgeToken;

  /// 翻译一段文本到 [to]（默认简中）。命中缓存直接返回。
  Future<String> translate(String text, {String to = 'zh-CN'}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return '';
    final key = _cacheKey(trimmed, to);

    try {
      final cached = repository.translation(key);
      if (cached != null) {
        // LRU：命中即刷新最近使用。
        repository.touchTranslation(key, DateTime.now().millisecondsSinceEpoch);
        return cached;
      }
    } catch (e) {
      log?.warn(subsystem, '$failedToReadCache: $e');
    }

    final inflight = _inflight[key];
    if (inflight != null) return inflight;
    final future = _translateRemote(key, trimmed, to);
    _inflight[key] = future;
    return future.whenComplete(() => _inflight.remove(key));
  }

  Future<String> _translateRemote(String key, String trimmed, String to) async {
    var out = '';
    try {
      out = await _google(trimmed, to);
    } catch (_) {
      out = '';
    }
    if (out.isEmpty) {
      try {
        out = await _edge(trimmed, to);
      } catch (_) {
        out = '';
      }
    }
    if (out.isEmpty) return '';

    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      repository.putTranslation(cacheKey: key, translation: out, nowMs: now);
      repository.evictTranslations(maxBytes: maxCacheBytes);
    } catch (e) {
      log?.warn(subsystem, '$failedToWriteCache: $e');
    }
    return out;
  }

  /// 批量顺序翻译（预取用；并发由 [SubtitleTranslationPrefetch] 控制）。
  Future<List<String>> translateAll(List<String> texts,
          {String to = 'zh-CN'}) async =>
      [
        for (final text in texts) await translate(text, to: to),
      ];

  // ---------- 通道 ----------

  Future<String> _google(String text, String to) async {
    final uri = Uri.https('translate.google.com', '/translate_a/single', {
      'client': 'gtx',
      'sl': 'auto',
      'tl': to,
      'dt': 't',
      'q': text,
    });
    final res = await _client.get(uri, headers: {
      'User-Agent':
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
    }).timeout(timeout);
    if (res.statusCode != 200) return '';
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    if (data is! List || data.isEmpty || data[0] is! List) return '';
    final buf = StringBuffer();
    for (final seg in (data[0] as List)) {
      if (seg is List && seg.isNotEmpty) {
        buf.write(seg[0]?.toString() ?? '');
      }
    }
    return buf.toString().trim();
  }

  Future<String> _edge(String text, String to) async {
    _edgeToken ??= await _fetchEdgeToken();
    if (_edgeToken == null || _edgeToken!.isEmpty) return '';
    final uri = Uri.https('edge.microsoft.com', '/translate/translatetext', {
      'from': 'auto',
      'to': to,
    });
    final res = await _client
        .post(uri,
            headers: {
              'Authorization': 'Bearer $_edgeToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode([
              {'Text': text}
            ]))
        .timeout(timeout);
    if (res.statusCode == 401) {
      // 令牌过期：重取一次。
      _edgeToken = await _fetchEdgeToken();
      if (_edgeToken == null) return '';
      final retry = await _client.post(uri,
          headers: {
            'Authorization': 'Bearer $_edgeToken',
            'Content-Type': 'application/json',
          },
          body: jsonEncode([
            {'Text': text}
          ])).timeout(timeout);
      return _edgeParse(retry);
    }
    return _edgeParse(res);
  }

  Future<String?> _fetchEdgeToken() async {
    try {
      final res = await _client
          .get(Uri.parse('https://edge.microsoft.com/translate/auth'))
          .timeout(timeout);
      if (res.statusCode != 200) return null;
      final token = res.body.trim();
      return token.isEmpty ? null : token;
    } catch (_) {
      return null;
    }
  }

  String _edgeParse(http.Response res) {
    if (res.statusCode != 200) return '';
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    if (data is List && data.isNotEmpty) {
      return ((data[0] as Map)['Translations'] as List? ?? [])
          .map((t) => (t as Map)['Text']?.toString() ?? '')
          .join();
    }
    return '';
  }

  /// 缓存键：目标语言 + 文本（原版键格式属 D5，取稳定规范化形态）。
  static String _cacheKey(String text, String to) => '$to::${text.trim()}';
}
