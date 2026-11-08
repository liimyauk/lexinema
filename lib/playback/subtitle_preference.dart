import 'package:media_kit/media_kit.dart';

import '../models/app_settings.dart';

/// 音轨 / 字幕轨的选择规则（对应原版 `playback/subtitle_preference.dart` +
/// `db/track_selections_repository.dart` 的读取侧）。
///
/// 原版设置里有两个相关项：
/// - `settings.player.showAutoTracks` —— 是否自动选轨（原版实测落盘 `0`）；
/// - `settings.subtitles.preferredLanguage` —— 字幕偏好语言，
///   UI 说明文案是「未手动选择字幕时，根据偏好语言自动选择字幕」。
///
/// 手动选过的轨记在 `track_selections` 表里（优先于偏好语言），
/// 这里只负责"给定轨道列表 + 偏好语言 → 选哪条"的纯逻辑，便于契约测试。
class SubtitleChoice {
  const SubtitleChoice({required this.track, required this.ordinal});

  /// 选中的轨道。
  final SubtitleTrack track;

  /// 该轨道在**真实字幕轨列表**里的下标（落库用的 `subtitle_ordinal`）。
  final int ordinal;
}

/// 去掉 media_kit 固定塞在列表头部的 `auto` / `no` 两条伪轨。
List<AudioTrack> realAudioTracks(Tracks tracks) => tracks.audio
    .where((track) => track.id != 'auto' && track.id != 'no')
    .toList(growable: false);

/// 同上，字幕轨。
List<SubtitleTrack> realSubtitleTracks(Tracks tracks) => tracks.subtitle
    .where((track) => track.id != 'auto' && track.id != 'no')
    .toList(growable: false);

/// 按偏好语言选一条字幕轨；`自动` 或没有可匹配的轨时返回 null（不干预 mpv）。
///
/// [cachedLanguages] 用于容器字幕轨没有语言标签的情形：
/// `subtitle_track_languages` 里存过一次检测结果，命中就直接用。
SubtitleChoice? pickSubtitleTrack({
  required List<SubtitleTrack> tracks,
  required SubtitleLanguage preferred,
  List<String> Function(SubtitleTrack track)? cachedLanguages,
}) {
  if (preferred == SubtitleLanguage.auto || tracks.isEmpty) return null;

  final preferredCode = preferred.wire; // zh-CN / zh-TW / en / ja / ko
  final family = languageFamily(preferredCode);
  final script = languageScript(preferredCode);

  // 第一轮：语言族 + 文字/地区都对得上（zh-CN ↔ zh-Hans、zh-TW ↔ zh-Hant）。
  for (var i = 0; i < tracks.length; i++) {
    for (final tag in _tagsOf(tracks[i], cachedLanguages)) {
      if (languageFamily(tag) == family &&
          languageScript(tag) == script &&
          script != null) {
        return SubtitleChoice(track: tracks[i], ordinal: i);
      }
    }
  }
  // 第二轮：只要求语言族一致（zh 族内简繁不分的轨道也算命中）。
  for (var i = 0; i < tracks.length; i++) {
    for (final tag in _tagsOf(tracks[i], cachedLanguages)) {
      if (languageFamily(tag) == family) {
        return SubtitleChoice(track: tracks[i], ordinal: i);
      }
    }
  }
  return null;
}

/// 从语言标签里取"语言族"：`zh-Hans-CN`/`zh_TW` → `zh`，`en-US` → `en`。
String? languageFamily(String? tag) {
  if (tag == null) return null;
  final normalized = _normalize(tag);
  if (normalized.isEmpty) return null;
  final primary = normalized.split('-').first;
  return switch (primary) {
    'zh' || 'chi' => 'zh',
    'en' || 'eng' => 'en',
    'ja' || 'jp' || 'jpn' => 'ja',
    'ko' || 'kr' || 'kor' => 'ko',
    _ => primary,
  };
}

/// 中文字幕的文字/地区标记：`zh-Hans`/`zh-CN` → `hans`，`zh-Hant`/`zh-TW`/`zh-HK` → `hant`。
/// 其他语言返回 null（不做第二轮区分）。
String? languageScript(String? tag) {
  if (tag == null) return null;
  if (languageFamily(tag) != 'zh') return null;
  final normalized = _normalize(tag);
  final parts = normalized.split('-');
  for (final part in parts.skip(1)) {
    switch (part) {
      case 'hans' || 'cn' || 'sg' || 'chs':
        return 'hans';
      case 'hant' || 'tw' || 'hk' || 'mo' || 'cht':
        return 'hant';
    }
  }
  return null;
}

/// 轨道上可用于匹配的标签：mpv 的 `language` + 缓存里的检测结果。
///
/// 轨道没有 `language` 时，mpv 会把标题塞在 `title`；标题里的
/// `中文`/`简体`/`繁體`/`English`/`日本語`/`한국어` 这类字样当作**检测线索**，
/// 由 [detectLanguagesFromTitle] 提取后与语言缓存同样使用。
List<String> _tagsOf(
  SubtitleTrack track,
  List<String> Function(SubtitleTrack track)? cachedLanguages,
) {
  final tags = <String>[];
  final language = track.language;
  if (language != null && language.trim().isNotEmpty) tags.add(language);
  final cached = cachedLanguages?.call(track);
  if (cached != null) tags.addAll(cached);
  if (tags.isEmpty) tags.addAll(detectLanguagesFromTitle(track.title));
  return tags;
}

/// 容器字幕轨没有语言标签时的一次性检测（原版用真实的文本语言检测；
/// 克隆目前只读外挂字幕文本，故退化为标题线索匹配，见进度文档 D5）。
List<String> detectLanguagesFromTitle(String? title) {
  if (title == null) return const <String>[];
  final text = title.toLowerCase();
  final hits = <String>[];
  // 只用**不歧义**的线索：`中文` 这种泛化词会把繁体轨误判成简体，故不收录。
  const rules = <String, List<String>>{
    'zh-CN': ['简体', '简中', 'chs', 'chi', 'zh-cn', 'zh-hans'],
    'zh-TW': ['繁體', '繁体', '繁中', 'cht', 'zh-tw', 'zh-hant'],
    'en': ['english', 'eng', '英文', '英语', 'en-us', 'en-gb'],
    'ja': ['日本語', '日语', 'jpn', 'japanese', 'ja-jp'],
    'ko': ['한국어', '韩语', '韓語', 'kor', 'korean', 'ko-kr'],
  };
  rules.forEach((wire, keywords) {
    if (keywords.any((keyword) => text.contains(keyword))) hits.add(wire);
  });
  return hits;
}

String _normalize(String tag) =>
    tag.trim().toLowerCase().replaceAll('_', '-').replaceAll(' ', '');
