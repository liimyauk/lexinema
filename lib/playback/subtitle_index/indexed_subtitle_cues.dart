/// 内封字幕索引的轨与 cue 集合 —— 对应原版
/// `playback/subtitle_index/indexed_subtitle_cues.dart`（AOT 证据：
/// `IndexedSubtitleCues`、`SubtitleCueEmbedded`、
/// `Failed to sample subtitle cues from the index`）。
///
/// cue 文本解析复用 `subtitles/subtitle_parsers.dart`（SRT/ASS 解析与
/// `cueAt` 查找），保证与外挂字幕同一套语义。
library;

import '../../subtitles/subtitle_parsers.dart' as parsers;
import '../../subtitles/subtitle_parsers.dart' show SubtitleCue;
import '../../l10n/app_strings.dart';

/// 一条内封字幕轨的元信息（Matroska TrackEntry）。
class IndexedSubtitleTrack {
  const IndexedSubtitleTrack({
    required this.trackNumber,
    required this.subtitleOrdinal,
    required this.codecId,
    this.language,
    this.languageIetf,
    this.name,
    this.isDefault = false,
    this.isForced = false,
  });

  /// Matroska 轨号（对应块头里的 VINT 轨 ID）。
  final int trackNumber;

  /// 在全部**文本**字幕轨中的序号（0 起）——`vz_subtitle_extract` 的
  /// `track_index` 参数就是它。
  final int subtitleOrdinal;

  /// CodecID：`S_TEXT/UTF8`、`S_TEXT/ASS`、`S_TEXT/SSA`、`S_TEXT/WEBVTT`。
  final String codecId;

  /// 旧式语言码（`chi`/`eng`…，Matroska Language 元素）。
  final String? language;

  /// BCP-47（LanguageIETF 元素）。
  final String? languageIetf;

  /// 轨名（Name 元素）。
  final String? name;

  final bool isDefault;
  final bool isForced;

  /// 展示名：轨名/语言优先后退回 `字幕 N`。
  String get label {
    final parts = [
      if (name != null && name!.trim().isNotEmpty) name!.trim(),
      if (languageIetf != null && languageIetf!.trim().isNotEmpty)
        languageIetf!.trim()
      else if (language != null && language!.trim().isNotEmpty)
        language!.trim(),
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    return S.subtitleTrackN('${subtitleOrdinal + 1}');
  }

  static const utf8Codec = 'S_TEXT/UTF8';
  static const assCodec = 'S_TEXT/ASS';
  static const ssaCodec = 'S_TEXT/SSA';
  static const webvttCodec = 'S_TEXT/WEBVTT';
}

/// 从索引采出来的整轨 cue 集合。
class IndexedSubtitleCues {
  IndexedSubtitleCues({required this.track, required List<SubtitleCue> cues})
      : cues = _sorted(cues);

  final IndexedSubtitleTrack track;
  final List<SubtitleCue> cues;

  static List<SubtitleCue> _sorted(List<SubtitleCue> cues) {
    final list = List<SubtitleCue>.of(cues)
      ..sort((a, b) => a.start.compareTo(b.start));
    return list;
  }

  /// 原生提取结果（ASS 文本，`vz_subtitle_extract` 的输出格式）。
  factory IndexedSubtitleCues.fromAss(
      IndexedSubtitleTrack track, String assText) {
    return IndexedSubtitleCues(track: track, cues: parsers.parseAss(assText));
  }

  /// 纯 Dart 索引采样结果（Matroska 文本块直接转 cue）。
  factory IndexedSubtitleCues.sampled(
      IndexedSubtitleTrack track, List<SubtitleCue> parsed) {
    return IndexedSubtitleCues(track: track, cues: parsed);
  }

  /// 当前播放位置所在 cue。
  SubtitleCue? at(Duration position) => parsers.cueAt(cues, position);

  /// cue 数为空 = 索引里没有可采的文本块。
  bool get isEmpty => cues.isEmpty;
}
