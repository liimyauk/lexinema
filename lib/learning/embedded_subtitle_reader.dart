/// 内封字幕读取（学习条入口）—— 对应原版
/// `learning/embedded_subtitle_reader.dart`（AOT 证据：
/// `EmbeddedSubtitleReader`、`EmbeddedSubtitleException`、
/// `Reading subtitle cues from the subtitle index`、
/// `Loaded subtitle cues count=`、`Failed to load subtitle cues`、
/// `Failed to sample subtitle cues from the index`、
/// `Failed to read subtitle track flags`）。
///
/// 路径与原版同构：
/// 1. 媒体是 Matroska → `mkv_subtitle_index` 枚举文本字幕轨（拿轨号/语言/名字）；
/// 2. 原生库可用 → `vz_subtitle_extract(path, null, subtitleOrdinal, timeout)`
///    拿整轨 ASS 文本（`Reading subtitle cues from the subtitle index`）；
/// 3. 原生库不可用（或非 MKV 容器没法枚举轨）→ 纯 Dart 索引采样兜底
///    （MKV 才可行；其他容器直接按失败处理）。
///
/// 日志落在 `lexinema.subtitles`（契约子系统，原版「字幕索引」行族的归属）。
library;

// 供上层窄面使用（player 只 import 这一个文件即可拿到轨模型）。
export '../playback/subtitle_index/indexed_subtitle_cues.dart'
    show IndexedSubtitleCues, IndexedSubtitleTrack;
export '../playback/subtitle_index/mkv_subtitle_index.dart'
    show MkvSubtitleIndex;

import 'dart:ffi' as ffi;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../playback/frame_grabber_bindings.dart';
import '../playback/subtitle_index/indexed_subtitle_cues.dart';
import '../playback/subtitle_index/mkv_subtitle_index.dart';
import '../playback/subtitle_preference.dart';
import '../services/logging/app_log.dart';

/// 子系统：字幕索引行（契约 `lexinema.subtitles`）。
const String kSubtitleSubsystem = 'lexinema.subtitles';

/// 内封字幕读取失败（文案取契约错误串）。
class EmbeddedSubtitleException implements Exception {
  EmbeddedSubtitleException(this.message);

  final String message;

  @override
  String toString() => message;

  /// 没有可用的内封字幕（不算错误，调用方静默跳过）。
  static EmbeddedSubtitleException none() =>
      EmbeddedSubtitleException('no embedded subtitle track');
}

/// 内封字幕读取器。
class EmbeddedSubtitleReader {
  EmbeddedSubtitleReader({FrameGrabberLibrary? library, this.timeoutMs = 10000})
      : _externalLibrary = library;

  final FrameGrabberLibrary? _externalLibrary;
  final int timeoutMs;

  bool _libraryFailed = false;

  /// 读取首选内封字幕轨的全部 cue。
  ///
  /// [preferredLanguage] 形如 `zh-CN`/`en`（BCP-47 或 ISO639-2 皆可匹配）；
  /// 没有匹配轨时取默认轨/第一条文本轨。没有内封字幕轨抛
  /// [EmbeddedSubtitleException.none()]。
  Future<IndexedSubtitleCues> read(String mediaPath,
      {String? preferredLanguage,
      Future<Map<int, List<String>>> Function(MkvSubtitleIndex index)?
          resolveTrackLanguages}) async {
    final index = await _openIndex(mediaPath);
    if (index != null && index.tracks.isEmpty) {
      throw EmbeddedSubtitleException.none();
    }
    Map<int, List<String>>? detected;
    if (index != null && resolveTrackLanguages != null) {
      try {
        detected = await resolveTrackLanguages(index);
      } catch (e) {
        // 语言检测失败不影响字幕读取（原版同样按尽力而为）。
        AppLog.w(kSubtitleSubsystem,
            'Failed to detect subtitle track languages: $e');
      }
    }
    final track = index == null
        ? null
        : _pickTrack(index.tracks, preferredLanguage, detected);
    AppLog.i(kSubtitleSubsystem, 'Reading subtitle cues from the subtitle index');

    // 1) 原生提取（能正确解码字幕包，含样式与换行）。
    // 注入假库（测试路径）仍在当前 isolate 执行；默认原生路径放进后台 Isolate，
    // 避免最长 10s 的同步 C FFI 冻结 UI。
    final externalLib = _externalLibrary;
    if (externalLib != null) {
      final err = malloc<ffi.Int32>();
      try {
        final text = externalLib.subtitleExtract(
            mediaPath,
            null,
            track?.subtitleOrdinal ?? 0,
            timeoutMs,
            err);
        final code = err.value;
        if (text != null && code == 0) {
          final cues = IndexedSubtitleCues.fromAss(
              track ?? _syntheticTrack, text);
          if (!cues.isEmpty) {
            AppLog.i(kSubtitleSubsystem,
                'Loaded subtitle cues count=${cues.cues.length}');
            return cues;
          }
        }
        if (code != 0) {
          AppLog.w(kSubtitleSubsystem,
              'Failed to load subtitle cues (${FrameGrabberErrors.describe(code)})');
        }
      } catch (e) {
        AppLog.w(kSubtitleSubsystem, 'Failed to load subtitle cues: $e');
      } finally {
        malloc.free(err);
      }
    } else if (!_libraryFailed) {
      final targetTrack = track ?? _syntheticTrack;
      final ordinal = track?.subtitleOrdinal ?? 0;
      final timeout = timeoutMs;
      final res = await Isolate.run(
        () => _extractNativeSubtitleInIsolate(
          mediaPath,
          targetTrack,
          ordinal,
          timeout,
        ),
      );
      if (res.libraryUnavailable) {
        _libraryFailed = true;
      } else if (res.cues != null && !res.cues!.isEmpty) {
        AppLog.i(kSubtitleSubsystem,
            'Loaded subtitle cues count=${res.cues!.cues.length}');
        return res.cues!;
      } else if (res.code != 0) {
        AppLog.w(kSubtitleSubsystem,
            'Failed to load subtitle cues (${FrameGrabberErrors.describe(res.code)})');
      } else if (res.error != null) {
        AppLog.w(
            kSubtitleSubsystem, 'Failed to load subtitle cues: ${res.error}');
      }
    }

    // 2) 纯 Dart 索引采样兜底（仅 Matroska）。
    if (index != null && track != null) {
      try {
        final cues = await index.sampleCues(track);
        if (!cues.isEmpty) {
          AppLog.i(kSubtitleSubsystem,
              'Loaded subtitle cues count=${cues.cues.length}');
          return cues;
        }
        AppLog.w(
            kSubtitleSubsystem, 'Failed to sample subtitle cues from the index');
      } catch (e) {
        AppLog.w(kSubtitleSubsystem,
            'Failed to sample subtitle cues from the index: $e');
      }
    }
    throw EmbeddedSubtitleException('Failed to load subtitle cues');
  }

  static const _syntheticTrack = IndexedSubtitleTrack(
    trackNumber: 0,
    subtitleOrdinal: 0,
    codecId: IndexedSubtitleTrack.utf8Codec,
  );

  /// MKV → 索引；非 Matroska 文件返回 null（原生路径仍可试）。
  Future<MkvSubtitleIndex?> _openIndex(String mediaPath) async {
    final lower = mediaPath.toLowerCase();
    if (!(lower.endsWith('.mkv') ||
        lower.endsWith('.mka') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.mks'))) {
      return null;
    }
    try {
      return await MkvSubtitleIndex.open(mediaPath);
    } catch (e) {
      AppLog.w(kSubtitleSubsystem, 'Failed to read subtitle track flags: $e');
      return null;
    }
  }

  /// 选轨：偏好语言（族 + 简繁/地区）> 默认轨 > 第一条。
  ///
  /// [detected] 是语言检测服务的结果（Matroska 轨号 → 语言），
  /// 与轨元数据合并后再匹配——没语言标签的轨也能按偏好选中。
  IndexedSubtitleTrack _pickTrack(
    List<IndexedSubtitleTrack> tracks,
    String? preferredLanguage,
    Map<int, List<String>>? detected,
  ) {
    if (preferredLanguage == null || preferredLanguage.isEmpty) {
      return tracks.first;
    }
    final family = languageFamily(preferredLanguage);
    final script = languageScript(preferredLanguage);
    if (family == null) return tracks.first;

    List<String> tagsOf(IndexedSubtitleTrack t) => [
          if (t.languageIetf != null && t.languageIetf!.trim().isNotEmpty)
            t.languageIetf!.trim(),
          if (t.language != null && t.language!.trim().isNotEmpty)
            t.language!.trim(),
          ...?detected?[t.trackNumber],
        ];

    bool matchesFamily(IndexedSubtitleTrack t) =>
        tagsOf(t).any((tag) => languageFamily(tag) == family);
    bool matchesScript(IndexedSubtitleTrack t) =>
        script == null ||
        tagsOf(t).any((tag) =>
            languageFamily(tag) == family && languageScript(tag) == script);

    for (final t in tracks) {
      if (matchesFamily(t) && matchesScript(t)) return t;
    }
    for (final t in tracks) {
      if (matchesFamily(t)) return t;
    }
    for (final t in tracks) {
      if (t.isDefault) return t;
    }
    return tracks.first;
  }
}

({
  IndexedSubtitleCues? cues,
  int code,
  bool libraryUnavailable,
  String? error,
}) _extractNativeSubtitleInIsolate(
  String mediaPath,
  IndexedSubtitleTrack track,
  int ordinal,
  int timeoutMs,
) {
  final FrameGrabberLibrary lib;
  try {
    lib = FrameGrabberLibrary.open();
  } catch (_) {
    return (cues: null, code: 0, libraryUnavailable: true, error: null);
  }
  final err = malloc<ffi.Int32>();
  try {
    final text = lib.subtitleExtract(mediaPath, null, ordinal, timeoutMs, err);
    final code = err.value;
    if (text != null && code == 0) {
      final cues = IndexedSubtitleCues.fromAss(track, text);
      if (!cues.isEmpty) {
        return (cues: cues, code: 0, libraryUnavailable: false, error: null);
      }
    }
    return (cues: null, code: code, libraryUnavailable: false, error: null);
  } catch (e) {
    return (
      cues: null,
      code: 0,
      libraryUnavailable: false,
      error: '$e',
    );
  } finally {
    malloc.free(err);
  }
}

