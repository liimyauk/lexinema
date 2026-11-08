import '../db/subtitle_track_languages_repository.dart';
import '../playback/subtitle_index/indexed_subtitle_cues.dart';
import '../playback/subtitle_index/mkv_subtitle_index.dart';
import '../playback/subtitle_preference.dart';
import '../services/language_detector_channel.dart';
import '../services/logging/app_log.dart';

/// 内封字幕轨语言检测 —— 对应原版 `learning/subtitle_language.dart` +
/// `_detectRemainingSubtitleLanguages` / `detectTrackLanguages` 一族。
///
/// 原版行为（AOT 串池证据）：
/// * 容器字幕轨经常**没有语言标签**，原版采样字幕文本后走
///   `lexinema/language_detector` 识别语言；
/// * 结果按 `(source_id, remote_key, track_key)` 存 `subtitle_track_languages`
///   （`detected_at` 时间戳），下次播放直接命中，不重复检测；
/// * 日志：`Detected subtitle languages …`、
///   `Learning plan refined after language detection`（部分轨已有标签时是
///   `…after remaining language detection`）。
///
/// 克隆的 `track_key` 对**内封轨**用 `embedded:<Matroska 轨号>` 前缀，
/// 避免与 media_kit 的 `track.id`（"1"/"2"…）撞键（原版精确键形态属 D5）。
class DetectedSubtitleLanguages {
  const DetectedSubtitleLanguages({
    required this.byTrackNumber,
    required this.detectedCount,
    required this.remainingCount,
    required this.hadKnownLanguages,
  });

  /// Matroska 轨号 → 语言标签列表。
  final Map<int, List<String>> byTrackNumber;

  /// 本次真正跑检测的轨数。
  final int detectedCount;

  /// 采样/检测失败、仍缺语言的轨数。
  final int remainingCount;

  /// 进入检测前已有语言（元数据或缓存）的轨数。
  final bool hadKnownLanguages;
}

/// 内封轨的缓存键（带前缀，见类注释）。
String embeddedTrackKey(int trackNumber) => 'embedded:$trackNumber';

/// 采样 → 检测 → 落缓存，返回每个轨号的语言列表。
///
/// [learningEnabled] 为真时按原版补一行 "Learning plan refined …" 日志
/// （学习模式要靠它决定用哪条字幕轨）。
Future<DetectedSubtitleLanguages> detectSubtitleTrackLanguages({
  required MkvSubtitleIndex index,
  required LanguageDetectorChannel detector,
  required SubtitleTrackLanguagesRepository cache,
  required int sourceId,
  required String remoteKey,
  bool learningEnabled = false,
  int maxCues = 12,
  int maxChars = 1200,
}) async {
  final result = <int, List<String>>{};
  var detectedCount = 0;
  var remaining = 0;
  var hadKnown = false;

  for (final track in index.tracks) {
    final key = embeddedTrackKey(track.trackNumber);
    final known = _knownLanguages(track);
    if (known.isNotEmpty) {
      result[track.trackNumber] = known;
      hadKnown = true;
      continue;
    }
    final cached = cache.languages(sourceId, remoteKey, key);
    if (cached != null && cached.isNotEmpty) {
      result[track.trackNumber] = cached;
      hadKnown = true;
      continue;
    }

    final text = await _sampleText(index, track, maxCues, maxChars);
    var languages = <String>[];
    if (text.trim().isNotEmpty) {
      final detected = await detector.detect(text);
      if (detected != null && detected.isNotEmpty) languages = [detected];
    }
    if (languages.isEmpty) {
      // 文本采样失败时退回标题线索（原版也会读轨名做辅助判断）。
      languages = detectLanguagesFromTitle(track.name ?? '');
    }
    if (languages.isEmpty) {
      remaining++;
      continue;
    }
    result[track.trackNumber] = languages;
    detectedCount++;
    try {
      cache.save(sourceId, remoteKey, key, languages);
    } catch (e) {
      AppLog.w(kLanguageDetectorSubsystem,
          '$kLanguageDetectionFailed: cache save failed: $e');
    }
  }

  if (detectedCount > 0) {
    AppLog.i(
      kLanguageDetectorSubsystem,
      'Detected subtitle languages '
      '${result.map((k, v) => MapEntry(k, v))}',
    );
    if (learningEnabled) {
      // 之前有轨已有语言（元数据/缓存）时，原版文案是 "remaining"。
      final refined = hadKnown || remaining > 0
          ? 'Learning plan refined after remaining language detection'
          : 'Learning plan refined after language detection';
      AppLog.i(kLanguageDetectorSubsystem, refined);
    }
  }
  return DetectedSubtitleLanguages(
    byTrackNumber: result,
    detectedCount: detectedCount,
    remainingCount: remaining,
    hadKnownLanguages: hadKnown,
  );
}

/// 轨的元数据语言（Matroska `Language` / `LanguageIETF`）归一化。
List<String> _knownLanguages(IndexedSubtitleTrack track) {
  for (final raw in [track.languageIetf, track.language]) {
    final normalized = normalizeDetectedLanguage(raw);
    if (normalized != null) return [normalized];
  }
  return const <String>[];
}

/// 采样若干 cue 文本；失败返回空串（由调用方退回标题线索）。
Future<String> _sampleText(
  MkvSubtitleIndex index,
  IndexedSubtitleTrack track,
  int maxCues,
  int maxChars,
) async {
  try {
    final cues = await index.sampleCues(track, maxCues: maxCues);
    final buffer = StringBuffer();
    for (final cue in cues.cues.take(maxCues)) {
      if (buffer.length >= maxChars) break;
      buffer.writeln(cue.text);
    }
    final text = buffer.toString();
    return text.length <= maxChars ? text : text.substring(0, maxChars);
  } catch (e) {
    AppLog.w(kLanguageDetectorSubsystem,
        'Failed to sample subtitle cues from the index: $e');
    return '';
  }
}
