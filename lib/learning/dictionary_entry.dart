import 'dart:convert';

import '../l10n/app_strings.dart';

/// 词典条目 —— 对应原版 `learning/dictionary_entry.dart`。
///
/// 结构取自原版符号表证据：`DictionaryPhonetic`、`phonetics`、
/// `_pronunciation@…`、`_examplesFromDefinitions@…`（definitions 里带例句）。
/// 序列化为 JSON 存进 `dictionary_cache.entry_json`。
class DictionaryEntry {
  const DictionaryEntry({
    required this.word,
    this.pronunciation,
    this.phonetics = const [],
    this.definitions = const [],
    this.examples = const [],
    this.usAudioUrl,
    this.ukAudioUrl,
  });

  /// 查询词。
  final String word;

  /// 整体发音（如 `wɜːd`），对应原版 `_pronunciation`。
  final String? pronunciation;

  /// 分源音标（`DictionaryPhonetic`：英式/美式等）。
  final List<DictionaryPhonetic> phonetics;

  /// 释义（词性 + 释义列表）。
  final List<DictionaryDefinition> definitions;

  /// 例句（词典页顶部的独立例句区）。
  final List<DictionaryExample> examples;

  /// 美式发音 mp3（页面 `id="bigaud_us"` 锚点的 `data-mp3link`，已解析为绝对 URL）。
  final String? usAudioUrl;

  /// 英式发音 mp3（`id="bigaud_uk"` 的 `data-mp3link`）。
  final String? ukAudioUrl;

  bool get isEmpty => word.isEmpty;

  String encode() => jsonEncode(toJson());

  static DictionaryEntry decode(String json, {String? fallbackWord}) {
    try {
      return fromJson((jsonDecode(json) as Map).cast<String, dynamic>());
    } catch (_) {
      return DictionaryEntry(word: fallbackWord ?? '');
    }
  }

  Map<String, dynamic> toJson() => {
        'word': word,
        if (pronunciation != null) 'pronunciation': pronunciation,
        'phonetics': [for (final p in phonetics) p.toJson()],
        'definitions': [for (final d in definitions) d.toJson()],
        'examples': [for (final e in examples) e.toJson()],
        if (usAudioUrl != null) 'usAudioUrl': usAudioUrl,
        if (ukAudioUrl != null) 'ukAudioUrl': ukAudioUrl,
      };

  static DictionaryEntry fromJson(Map<String, dynamic> j) => DictionaryEntry(
        word: (j['word'] ?? '') as String,
        pronunciation: j['pronunciation'] as String?,
        phonetics: [
          for (final p in (j['phonetics'] as List? ?? []))
            DictionaryPhonetic.fromJson((p as Map).cast<String, dynamic>()),
        ],
        definitions: [
          for (final d in (j['definitions'] as List? ?? []))
            DictionaryDefinition.fromJson((d as Map).cast<String, dynamic>()),
        ],
        examples: [
          for (final e in (j['examples'] as List? ?? []))
            DictionaryExample.fromJson((e as Map).cast<String, dynamic>()),
        ],
        usAudioUrl: j['usAudioUrl'] as String?,
        ukAudioUrl: j['ukAudioUrl'] as String?,
      );
}

/// 音标（原版 `DictionaryPhonetic`）。
class DictionaryPhonetic {
  const DictionaryPhonetic({required this.label, required this.value});

  /// 来源标签，如 `英` / `美`（Bing 词典的 b_bg / b_pn）。
  final String label;

  /// 音标文本（不含斜杠）。
  final String value;

  /// 展示用标签：内部仍存 Bing 的 `英` / `美`（解析与去重都依赖它），
  /// 界面按当前语言显示 UK / US（中文仍是 英 / 美）。
  String get displayLabel => switch (label) {
        '英' => S.phoneticUk,
        '美' => S.phoneticUs,
        _ => label,
      };

  Map<String, dynamic> toJson() => {'label': label, 'value': value};

  static DictionaryPhonetic fromJson(Map<String, dynamic> j) =>
      DictionaryPhonetic(
        label: (j['label'] ?? '') as String,
        value: (j['value'] ?? '') as String,
      );
}

/// 释义组（词性 + 释义）。
class DictionaryDefinition {
  const DictionaryDefinition({required this.pos, required this.meanings});

  /// 词性（`n.` / `v.` …）。
  final String pos;

  final List<String> meanings;

  Map<String, dynamic> toJson() =>
      {'pos': pos, 'meanings': meanings};

  static DictionaryDefinition fromJson(Map<String, dynamic> j) =>
      DictionaryDefinition(
        pos: (j['pos'] ?? '') as String,
        meanings: [
          for (final m in (j['meanings'] as List? ?? [])) m as String,
        ],
      );
}

/// 例句（原文 + 译文）。
class DictionaryExample {
  const DictionaryExample({required this.text, this.translation});

  final String text;
  final String? translation;

  Map<String, dynamic> toJson() => {
        'text': text,
        if (translation != null) 'translation': translation,
      };

  static DictionaryExample fromJson(Map<String, dynamic> j) =>
      DictionaryExample(
        text: (j['text'] ?? '') as String,
        translation: j['translation'] as String?,
      );
}
