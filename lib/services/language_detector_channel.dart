import 'package:flutter/services.dart';

import 'logging/app_log.dart';

/// 语言检测通道 —— 对应原版 `services/language_detector_channel.dart`。
///
/// 契约证据（AOT 串池）：
/// * 通道名 **`lexinema/language_detector`**、类名 `LanguageDetectorChannel`；
/// * 方法名 `detect`（串池独立词）；失败文案 **`Language detection failed`**；
/// * 原版还带 `detectTrackLanguages` / `detectSubtitleLanguages` /
///   `_detectRemainingSubtitleLanguages` 等 Dart 侧符号，说明"检测字幕轨语言"
///   是它的主要用途。
///
/// 原生实现（macOS）用 `NLLanguageRecognizer`，返回：
/// `{language: "zh-Hans", confidence: 0.93, hypotheses: [...]}`。
/// Dart 侧归一化为本应用的 BCP-47 形态（`zh-CN` / `zh-TW` / `en` / `ja` / `ko`…），
/// 原生通道不可用（测试/无插件）时退回脚本启发式，绝不阻塞播放。
const String kLanguageDetectorChannelName = 'lexinema/language_detector';

/// 契约错误文案（`contract/errors.txt` 同族）。
const String kLanguageDetectionFailed = 'Language detection failed';

/// 语言检测日志归属（原版 `Detected subtitle languages` / `Learning plan refined`
/// 属学习层；子系统取 `lexinema.learning`）。
const String kLanguageDetectorSubsystem = 'lexinema.learning';

/// 检测一段文本的主语言。
///
/// 返回 `null` 表示无法判断（空文本/全符号）。返回值已归一化为
/// `zh-CN`、`zh-TW`、`en`、`ja`、`ko`… 这类与
/// `playback/subtitle_preference.dart` 兼容的标签。
class LanguageDetectorChannel {
  LanguageDetectorChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kLanguageDetectorChannelName);

  final MethodChannel _channel;

  /// 原生检测的次数/最近一次原始返回（测试与真机取证用）。
  int get detectCalls => _detectCalls;
  int _detectCalls = 0;

  Future<String?> detect(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    _detectCalls++;
    try {
      final raw = await _channel.invokeMethod<Object?>('detect', {'text': trimmed});
      final normalized = normalizeDetectedLanguage(extractLanguage(raw));
      if (normalized == null) {
        AppLog.w(kLanguageDetectorSubsystem, kLanguageDetectionFailed);
        return heuristicLanguage(trimmed);
      }
      return normalized;
    } on MissingPluginException {
      // 无原生通道（单测/无插件环境）：用脚本启发式，不记告警。
      return heuristicLanguage(trimmed);
    } on PlatformException catch (e) {
      AppLog.w(kLanguageDetectorSubsystem,
          '$kLanguageDetectionFailed: ${e.message ?? e.code}');
      return heuristicLanguage(trimmed);
    } on Object catch (e) {
      AppLog.w(kLanguageDetectorSubsystem, '$kLanguageDetectionFailed: $e');
      return heuristicLanguage(trimmed);
    }
  }
}

/// 从通道返回值里取语言串：兼容 `String` 与 `{language: ...}` 两种形态。
String? extractLanguage(Object? raw) {
  if (raw is String) return raw;
  if (raw is Map) {
    final value = raw['language'] ?? raw['languageCode'] ?? raw['tag'];
    if (value is String) return value;
  }
  return null;
}

/// 把原生/ISO 语言标签归一化为应用内标签。
String? normalizeDetectedLanguage(String? raw) {
  if (raw == null) return null;
  var value = raw.trim().toLowerCase().replaceAll('_', '-');
  if (value.isEmpty) return null;
  // ISO 639-2/B（Matroska 旧式码）先映射。
  const aliases = <String, String>{
    'eng': 'en',
    'chi': 'zh-CN',
    'zho': 'zh-CN',
    'jpn': 'ja',
    'kor': 'ko',
    'fra': 'fr',
    'fre': 'fr',
    'deu': 'de',
    'ger': 'de',
    'spa': 'es',
    'rus': 'ru',
    'por': 'pt',
    'ita': 'it',
    'ara': 'ar',
    'heb': 'he',
    'tha': 'th',
  };
  if (aliases.containsKey(value)) return aliases[value];
  if (value.startsWith('zh')) {
    final trad = value.contains('hant') ||
        value == 'zh-tw' ||
        value == 'zh-hk' ||
        value == 'zh-mo' ||
        value.contains('cht');
    return trad ? 'zh-TW' : 'zh-CN';
  }
  if (value.startsWith('en')) return 'en';
  if (value.startsWith('ja')) return 'ja';
  if (value.startsWith('ko')) return 'ko';
  final primary = value.split('-').first;
  return primary.isEmpty ? null : primary;
}

/// 脚本启发式兜底（原生通道不可用/调用失败时）。
///
/// 只做"哪种文字占主导"的判断：
/// * 有假名 → 日文；有谚文 → 韩文；有汉字且无假名 → 中文；
/// * 西里尔/阿拉伯/希伯来/泰文各自成族；
/// * 拉丁字母 → `en`（学习层只支持英文，宁可给 en 也不返回 null 丢掉轨道）。
String? heuristicLanguage(String text) {
  var han = 0, hira = 0, kata = 0, hangul = 0;
  var cyrillic = 0, arabic = 0, hebrew = 0, thai = 0, latin = 0;
  for (final rune in text.runes) {
    if (rune >= 0x4E00 && rune <= 0x9FFF) {
      han++;
    } else if (rune >= 0x3040 && rune <= 0x309F) {
      hira++;
    } else if (rune >= 0x30A0 && rune <= 0x30FF) {
      kata++;
    } else if (rune >= 0xAC00 && rune <= 0xD7AF) {
      hangul++;
    } else if (rune >= 0x0400 && rune <= 0x04FF) {
      cyrillic++;
    } else if (rune >= 0x0600 && rune <= 0x06FF) {
      arabic++;
    } else if (rune >= 0x0590 && rune <= 0x05FF) {
      hebrew++;
    } else if (rune >= 0x0E00 && rune <= 0x0E7F) {
      thai++;
    } else if ((rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        rune == 0xC0) {
      latin++;
    }
  }
  final kana = hira + kata;
  if (kana > 0 && kana >= (han * 0.1)) return 'ja';
  if (hangul > 0 && hangul >= han * 0.5) return 'ko';
  if (han > 0 && han >= kana) return 'zh-CN';
  if (cyrillic > latin) return 'ru';
  if (arabic > latin) return 'ar';
  if (hebrew > latin) return 'he';
  if (thai > latin) return 'th';
  if (latin > 0) return 'en';
  if (han > 0) return 'zh-CN';
  return null;
}
