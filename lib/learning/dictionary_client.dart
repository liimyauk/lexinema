import 'dart:convert';

import 'package:http/http.dart' as http;

import 'dictionary_entry.dart';

/// Bing 词典客户端 —— 对应原版 `learning/dictionary_client.dart`。
///
/// 原版证据（AOT 字符串）：`https://www.bing.com`、`/dict/search`、
/// `parseBingDictionary`、`DictionaryPhonetic`、`Dictionary lookup failed`。
class DictionaryClient {
  DictionaryClient({
    http.Client? client,
    this.base = defaultBase,
    this.timeout = const Duration(seconds: 8),
  })  : client = client ?? http.Client();

  /// Bing 词典主机（`contract/hosts_paths.txt`）。
  static const String defaultBase = 'https://www.bing.com';

  /// 国际版在部分网络下会对词条返回空壳页（`No results found`，区域服务分流）；
  /// 中国版 `cn.bing.com` 恒有词典内容——作为第二通道（2026-10-18 真机核对结论）。
  static const String cnBase = 'https://cn.bing.com';

  /// 查询路径（原版逐字）。
  static const String searchPath = '/dict/search';

  /// 契约错误文案。
  static const String lookupFailed = 'Dictionary lookup failed';

  final String base;
  final Duration timeout;
  final http.Client client;

  Future<DictionaryEntry> lookup(String word) async {
    final uri = Uri.parse('$base$searchPath').replace(queryParameters: {
      'q': word,
    });
    final http.Response res;
    try {
      res = await client
          .get(uri, headers: {
            'User-Agent':
                'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
            'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
          })
          .timeout(timeout);
    } catch (e) {
      throw DictionaryException('$lookupFailed: $e');
    }
    if (res.statusCode >= 300) {
      throw DictionaryException('$lookupFailed: HTTP ${res.statusCode}');
    }
    final entry =
        parseBingDictionary(word, _decodeBody(res), audioBaseForAudio: base);
    // 页面 200 但结构对不上（验证页/改版/区域空壳）时，解析结果是空壳——
    // 先走中国版兜底，仍为空才按失败处理（避免把空条目当成功缓存进
    // dictionary_cache）。
    if (entry.phonetics.isEmpty &&
        entry.definitions.isEmpty &&
        entry.examples.isEmpty) {
      if (base != cnBase) {
        return lookupOn(word, cnBase);
      }
      throw DictionaryException('$lookupFailed: empty result');
    }
    return entry;
  }

  Future<DictionaryEntry> lookupOn(String word, String base) async {
    final uri = Uri.parse('$base$searchPath').replace(queryParameters: {
      'q': word,
    });
    try {
      final res = await client.get(uri, headers: {
        'User-Agent':
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      }).timeout(timeout);
      if (res.statusCode >= 300) {
        throw DictionaryException('$lookupFailed: HTTP ${res.statusCode}');
      }
      final entry = parseBingDictionary(word, _decodeBody(res),
          audioBaseForAudio: base);
      if (entry.phonetics.isEmpty &&
          entry.definitions.isEmpty &&
          entry.examples.isEmpty) {
        throw DictionaryException('$lookupFailed: empty result');
      }
      return entry;
    } on DictionaryException {
      rethrow;
    } catch (e) {
      throw DictionaryException('$lookupFailed: $e');
    }
  }

  void close() => client.close();
}

/// 词典错误。
class DictionaryException implements Exception {
  const DictionaryException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 解析 Bing 词典 HTML —— 原版函数名逐字（`parseBingDictionary`）。
///
/// 两代页面标记都吃（2026-10-18 对拍 `cn.bing.com/dict/search` 真实页面）：
/// * 音标：新版 `<div class="hd_prUS b_primtxt">美&#160;[swɪtʃ]</div>`（美）
///   与 `<div class="hd_pr b_primtxt">英国&#160;[…]</div>`（英，class 就是
///   `hd_pr`）；老版 `hd_prUK`/`hd_prUS` + `US/UK` 前缀；另有 `b_pron` 形态。
/// * 释义（qdef 列表）：`<li><span class="pos">v.</span><span class="def
///   b_regtxt">…</span></li>`，一个 li 里多个词义以 `；` 分隔（含
///   `<span class="pos web">网络</span>` 行）；老版 span/def 直排。
/// * 例句：新版 `<div class="sen_en b_regtxt">…</div><div class="sen_cn
///   b_regtxt">…</div>`（词被逐词 `<a>` 包裹，去标签后按空白拼接）；
///   老版 `<b class="sen_eg">…</b><b class="sen_ch">…</b>`。
DictionaryEntry parseBingDictionary(String word, String html,
    {String? audioBaseForAudio}) {
  final phonetics = <DictionaryPhonetic>[];
  // 先抓带后缀的（hd_prUK/hd_prUS），再抓精确的 hd_pr（新版英式）——
  // `class="hd_pr[^"]*"` 一把抓会把新版英式重复算进 US。
  for (final m in RegExp(r'class="hd_pr(UK|US)[^"]*"[^>]*>([^<]*)<')
      .allMatches(html)) {
    final label = m.group(1) == 'UK' ? '英' : '美';
    final value = _cleanPhonetic(m.group(2) ?? '');
    if (value.isNotEmpty) {
      phonetics.add(DictionaryPhonetic(label: label, value: value));
    }
  }
  for (final m
      in RegExp(r'class="hd_pr(?: [^"]*)?"[^>]*>([^<]*)<').allMatches(html)) {
    final value = _cleanPhonetic(m.group(1) ?? '');
    if (value.isNotEmpty && !phonetics.any((p) => p.label == '英')) {
      phonetics.add(DictionaryPhonetic(label: '英', value: value));
    }
  }
  if (phonetics.isEmpty) {
    for (final m
        in RegExp(r'class="b_pron"[^>]*>([^<]*)<').allMatches(html)) {
      final value = _cleanPhonetic(m.group(1) ?? '');
      if (value.isNotEmpty) {
        phonetics.add(DictionaryPhonetic(label: '', value: value));
      }
    }
  }

  final definitions = <DictionaryDefinition>[];
  // 新版 qdef：li 内 pos + def（def 里多个词义以「；」分隔）。
  for (final m in RegExp(
          r'<li[^>]*>\s*<span class="pos[^"]*"[^>]*>([^<]*)</span>'
          r'\s*<span class="def[^"]*"[^>]*>(.*?)</span>\s*</li>',
          dotAll: true)
      .allMatches(html)) {
    final pos = _stripTags(m.group(1) ?? '').trim();
    final meanings = _stripTags(m.group(2) ?? '')
        .split(RegExp(r'[；;]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (meanings.isEmpty) continue;
    _appendDefinition(definitions, pos, meanings);
  }
  // 老版形态兜底：pos/def 成对直排。
  if (definitions.isEmpty) {
    final defRe = RegExp(
      r'class="pos"[^>]*>([^<]*)</span>\s*(?:<span[^>]*>)?\s*<span class="def"[^>]*>(.*?)</span>',
      dotAll: true,
    );
    for (final m in defRe.allMatches(html)) {
      final pos = _stripTags(m.group(1) ?? '').trim();
      final def = _stripTags(m.group(2) ?? '').trim();
      if (def.isEmpty) continue;
      _appendDefinition(definitions, pos, [def]);
    }
  }
  // 再兜底：简单释义形态 `<span class="def">`（无词性）。
  if (definitions.isEmpty) {
    final simple = <String>[];
    for (final m in RegExp(r'class="def"[^>]*>(.*?)</span>', dotAll: true)
        .allMatches(html)) {
      final def = _stripTags(m.group(1) ?? '').trim();
      if (def.isNotEmpty) simple.add(def);
    }
    if (simple.isNotEmpty) {
      definitions.add(DictionaryDefinition(pos: '', meanings: simple));
    }
  }

  final examples = <DictionaryExample>[];
  // 新版例句：sen_en（逐词 <a> 拼接）+ sen_cn。
  for (final m in RegExp(
          r'class="sen_en[^"]*"[^>]*>(.*?)</div>\s*<div class="sen_cn[^"]*"[^>]*>(.*?)</div>',
          dotAll: true)
      .allMatches(html)) {
    final text = _stripTags(m.group(1) ?? '').trim();
    final ch = _stripTags(m.group(2) ?? '').trim();
    if (text.isEmpty) continue;
    examples.add(DictionaryExample(
        text: text, translation: ch.isEmpty ? null : ch));
    if (examples.length >= 5) break;
  }
  // 老版形态兜底。
  if (examples.isEmpty) {
    final exRe = RegExp(
      r'class="sen_eg"[^>]*>(.*?)</b>.*?class="sen_ch"[^>]*>(.*?)</b>',
      dotAll: true,
    );
    for (final m in exRe.allMatches(html)) {
      final text = _stripTags(m.group(1) ?? '').trim();
      final ch = _stripTags(m.group(2) ?? '').trim();
      if (text.isEmpty) continue;
      examples.add(DictionaryExample(
          text: text, translation: ch.isEmpty ? null : ch));
      if (examples.length >= 5) break;
    }
  }

  // 整词发音：hd_prUS/hd_prUK 之外的普通音标块。
  String? pronunciation;
  final pr = RegExp(r'class="hd_tf_lh"[^>]*>([^<]*)<').firstMatch(html) ??
      RegExp(r'class="b_prCN"[^>]*>([^<]*)<').firstMatch(html);
  if (pr != null) {
    final value = _cleanPhonetic(pr.group(1) ?? '');
    if (value.isNotEmpty) pronunciation = value;
  }
  if (pronunciation == null && phonetics.isNotEmpty) {
    pronunciation = phonetics.first.value;
  }

  // 发音 mp3：词头区 `bigaud_us`/`bigaud_uk` 锚点的 `data-mp3link`
  // （相对路径 `/dict/mediamp3?...`，按抓到页面的主机解析为绝对 URL）。
  final audioBase = audioBaseForAudio ?? DictionaryClient.defaultBase;
  final usAudio = _audioLink(html, 'bigaud_us', audioBase);
  final ukAudio = _audioLink(html, 'bigaud_uk', audioBase);

  return DictionaryEntry(
    word: word,
    pronunciation: pronunciation,
    phonetics: phonetics,
    definitions: definitions,
    examples: examples,
    usAudioUrl: usAudio,
    ukAudioUrl: ukAudio,
  );
}

/// 提取指定发音锚点的 `data-mp3link` 并解析为绝对 URL。
String? _audioLink(String html, String anchorId, String base) {
  final m = RegExp('id="$anchorId"[^>]*data-mp3link="([^"]*)"')
          .firstMatch(html) ??
      RegExp('data-mp3link="([^"]*)"[^>]*id="$anchorId"').firstMatch(html);
  if (m == null) return null;
  final raw = _decodeEntities(m.group(1) ?? '').trim();
  if (raw.isEmpty) return null;
  return raw.startsWith('http') ? raw : '$base$raw';
}

/// 同词性的词义合并进同一条（老版多 li / 新版拆分后的多条）。
void _appendDefinition(
    List<DictionaryDefinition> definitions, String pos, List<String> meanings) {
  final last = definitions.isEmpty ? null : definitions.last;
  if (last != null && last.pos == pos) {
    definitions[definitions.length - 1] = DictionaryDefinition(
        pos: pos, meanings: [...last.meanings, ...meanings]);
  } else {
    definitions.add(DictionaryDefinition(pos: pos, meanings: meanings));
  }
}

/// Bing 恒以 UTF-8 返回（响应头常缺 charset，`Response.body` 会退 latin1）。
String _decodeBody(http.Response res) =>
    utf8.decode(res.bodyBytes, allowMalformed: true);

/// 数字实体（`&#230;` → æ）与常用命名实体。音标里常见 `&#230;`/`&#240;`。
String _decodeEntities(String raw) => raw
    .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final cp = int.tryParse(m.group(1)!);
      if (cp == null || cp < 0 || cp > 0x10FFFF) return m.group(0)!;
      return String.fromCharCode(cp);
    })
    .replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);'), (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      if (cp == null || cp < 0 || cp > 0x10FFFF) return m.group(0)!;
      return String.fromCharCode(cp);
    })
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'");

/// 去掉音标串里的斜杠、实体、语言前缀与多余空白。
String _cleanPhonetic(String raw) => _decodeEntities(raw)
    .replaceAll(RegExp(r'[/\[\]]'), '')
    .replaceFirst(RegExp(r'^\s*(美国|美国英语|英国|英式|美|英|US|UK|American|British)\s*'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 粗粒度去标签 + 实体反转义。
String _stripTags(String html) =>
    _decodeEntities(html.replaceAll(RegExp(r'<[^>]*>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
