/// Matroska/MKV 内封字幕索引（纯 Dart EBML 解析）—— 对应原版
/// `playback/subtitle_index/mkv_subtitle_index.dart`（AOT 证据：
/// `MkvSubtitleTrackr`、`_embeddedSubtitleTracks`、
/// `Reading subtitle cues from the subtitle index`、
/// `Failed to sample subtitle cues from the index`）。
///
/// 职责：
/// 1. **轨枚举**：`Segment > Tracks > TrackEntry`，筛 `TrackType==17`（subtitle），
///    记录 CodecID/Language/Name/Default/Forced —— 与 mpv 的轨列表一一对应；
/// 2. **cue 采样**（原生库不可用时的兜底）：顺序扫 Cluster 的
///    SimpleBlock/BlockGroup，取文本块载荷转 cue（UTF8 直解、ASS/SSA 拼回
///    `Dialogue:` 行、WEBVTT 直取文本）。
///
/// 与原生提取的分工（与原版同构）：原生 `vz_subtitle_extract` 是主路径
/// （能正确处理字幕解码与样式），本索引用于「原生库不可用」与「轨元信息枚举」。
///
/// 已知限制（D5，明确不做）：EBML lacing 块（flags & 0x06 != 0，字幕轨几乎不用）
/// 直接跳过；未知长度的非 Segment 主元素不展开；多 Segment 文件只处理第一个。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../subtitles/subtitle_parsers.dart' as parsers;
import '../../subtitles/subtitle_parsers.dart' show SubtitleCue;
import 'indexed_subtitle_cues.dart';

/// EBML 元素 ID（只列用到的）。
abstract final class _Ebml {
  static const ebmlHeader = 0x1A45DFA3;
  static const segment = 0x18538067;
  static const tracks = 0x1654AE6B;
  static const trackEntry = 0xAE;
  static const trackNumber = 0xD7;
  static const trackType = 0x83;
  static const flagDefault = 0x88;
  static const flagForced = 0x55AA;
  static const name = 0x536E;
  static const language = 0x22B59C;
  static const languageIetf = 0x22B59D;
  static const codecId = 0x86;
  static const cluster = 0x1F43B675;
  static const simpleBlock = 0xA3;
  static const blockGroup = 0xA0;
  static const block = 0xA1;

  /// Matroska TrackType 里的 subtitle。
  static const trackTypeSubtitle = 17;
}

/// 索引读取/解析异常。
class MkvSubtitleIndexException implements Exception {
  const MkvSubtitleIndexException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一份 MKV 的字幕轨索引。
class MkvSubtitleIndex {
  MkvSubtitleIndex._(this.path, this.tracks);

  /// 源文件路径（采样时再次顺序扫描用）。
  final String path;

  /// 文本字幕轨（TrackEntry 顺序，即 avformat 的字幕流顺序）。
  final List<IndexedSubtitleTrack> tracks;

  /// 打开并解析轨信息。不是 Matroska（无 EBML 头/无 Segment）抛
  /// [MkvSubtitleIndexException]；没有字幕轨时 [tracks] 为空。
  static Future<MkvSubtitleIndex> open(String path) async {
    final reader = await _EbmlStreamReader.open(path);
    try {
      // 文件头必须是 EBML。
      final id = await reader.readId();
      if (id != _Ebml.ebmlHeader) {
        throw const MkvSubtitleIndexException('not a matroska file');
      }
      final headerSize = await reader.readSize();
      await reader.skip(headerSize);

      final tracks = <IndexedSubtitleTrack>[];
      var segments = 0;
      while (!reader.isEof) {
        final el = await reader.readId();
        if (el < 0) break; // 截断/垃圾尾部
        final size = await reader.readSize();
        if (el == _Ebml.segment) {
          segments++;
          if (segments > 1) break; // 只处理第一个 Segment（D5 注明）
          await _walkSegment(reader, size, tracks);
          break;
        }
        await reader.skip(size);
      }
      return MkvSubtitleIndex._(path, tracks);
    } finally {
      await reader.close();
    }
  }

  /// Segment 内部：找 Tracks；随后调用方继续扫 Cluster。
  static Future<void> _walkSegment(
    _EbmlStreamReader reader,
    int segmentSize,
    List<IndexedSubtitleTrack> tracks,
  ) async {
    final end = segmentSize < 0 ? -1 : reader.position + segmentSize;
    var tracksSeen = false;
    while (!reader.isEof && (end < 0 || reader.position < end)) {
      final el = await reader.readId();
      if (el < 0) break;
      final size = await reader.readSize();
      if (el == _Ebml.tracks) {
        tracks.addAll(await _parseTracks(reader, size));
        tracksSeen = true;
        continue;
      }
      if (el == _Ebml.cluster && tracksSeen) {
        // Tracks 在 Cluster 前（规范写入顺序）：拿到轨表后即可停。
        break;
      }
      await reader.skip(size);
    }
  }

  static Future<List<IndexedSubtitleTrack>> _parseTracks(
    _EbmlStreamReader reader,
    int tracksSize,
  ) async {
    final result = <IndexedSubtitleTrack>[];
    final end = reader.position + tracksSize;
    final pending = <_TrackDraft>[];
    while (reader.position < end) {
      final el = await reader.readId();
      if (el < 0) break;
      final size = await reader.readSize();
      if (el == _Ebml.trackEntry) {
        final draft = await _parseTrackEntry(reader, size);
        if (draft != null) pending.add(draft);
        continue;
      }
      await reader.skip(size);
    }
    // 文本字幕轨的序号只在全部 TrackEntry 收完后才能定。
    var ordinal = 0;
    for (final d in pending) {
      if (d.trackType != _Ebml.trackTypeSubtitle || d.codecId == null) continue;
      final codec = d.codecId!;
      final isText = codec == IndexedSubtitleTrack.utf8Codec ||
          codec == IndexedSubtitleTrack.assCodec ||
          codec == IndexedSubtitleTrack.ssaCodec ||
          codec == IndexedSubtitleTrack.webvttCodec;
      if (!isText) continue;
      result.add(IndexedSubtitleTrack(
        trackNumber: d.trackNumber,
        subtitleOrdinal: ordinal++,
        codecId: codec,
        language: d.language,
        languageIetf: d.languageIetf,
        name: d.name,
        isDefault: d.isDefault,
        isForced: d.isForced,
      ));
    }
    return result;
  }

  static Future<_TrackDraft?> _parseTrackEntry(
    _EbmlStreamReader reader,
    int entrySize,
  ) async {
    final end = reader.position + entrySize;
    final draft = _TrackDraft();
    while (reader.position < end) {
      final el = await reader.readId();
      if (el < 0) break;
      final size = await reader.readSize();
      switch (el) {
        case _Ebml.trackNumber:
          draft.trackNumber = await reader.readUint(size);
        case _Ebml.trackType:
          draft.trackType = await reader.readUint(size);
        case _Ebml.flagDefault:
          draft.isDefault = await reader.readUint(size) == 1;
        case _Ebml.flagForced:
          draft.isForced = await reader.readUint(size) == 1;
        case _Ebml.codecId:
          draft.codecId = await reader.readAscii(size);
        case _Ebml.name:
          draft.name = await reader.readUtf8(size);
        case _Ebml.language:
          draft.language = await reader.readAscii(size);
        case _Ebml.languageIetf:
          draft.languageIetf = await reader.readUtf8(size);
        default:
          await reader.skip(size);
      }
    }
    if (draft.trackNumber <= 0) return null;
    return draft;
  }

  /// 采样某条轨的全部 cue（第二次顺序扫描 Cluster）。
  /// [maxCues] > 0 时凑够即停（语言检测只需要少量样本，避免大文件全量扫描；
  /// 默认 0 = 全量，保持既有行为）。
  Future<IndexedSubtitleCues> sampleCues(IndexedSubtitleTrack track,
      {int maxCues = 0}) async {
    final reader = await _EbmlStreamReader.open(path);
    try {
      final cues = <SubtitleCue>[];
      // 快进到第一个 Segment。
      final firstId = await reader.readId();
      if (firstId != _Ebml.ebmlHeader) {
        throw const MkvSubtitleIndexException('not a matroska file');
      }
      await reader.skip(await reader.readSize());
      while (!reader.isEof) {
        final el = await reader.readId();
        if (el < 0) break;
        final size = await reader.readSize();
        if (el == _Ebml.cluster) {
          await _collectCluster(reader, size, track, cues, maxCues);
          if (maxCues > 0 && cues.length >= maxCues) break;
          continue;
        }
        // Segment 不跳（直接扫它的子元素）；其余顶层元素整体跳过。
        if (el == _Ebml.segment) continue;
        await reader.skip(size);
      }
      return IndexedSubtitleCues.sampled(track, cues);
    } finally {
      await reader.close();
    }
  }

  static Future<void> _collectCluster(
    _EbmlStreamReader reader,
    int clusterSize,
    IndexedSubtitleTrack track,
    List<SubtitleCue> cues, [
    int maxCues = 0,
  ]) async {
    final end = clusterSize < 0 ? -1 : reader.position + clusterSize;
    var clusterBaseMs = 0;
    while (!reader.isEof && (end < 0 || reader.position < end)) {
      final el = await reader.readId();
      if (el < 0) break;
      final size = await reader.readSize();
      if (el == _Ebml.simpleBlock) {
        final cue = await _parseBlock(reader, size, track, clusterBaseMs,
            isSimple: true);
        if (cue != null) {
          cues.add(cue);
          if (maxCues > 0 && cues.length >= maxCues) return;
        }
        continue;
      }
      if (el == _Ebml.blockGroup) {
        final cue = await _parseBlockGroup(reader, size, track, clusterBaseMs);
        if (cue != null) {
          cues.add(cue);
          if (maxCues > 0 && cues.length >= maxCues) return;
        }
        continue;
      }
      if (el == 0xE7) {
        // Cluster Timecode（单位毫秒，TimecodeScale 默认 1ms）。
        final tc = await reader.readUint(size);
        clusterBaseMs = tc;
        continue;
      }
      await reader.skip(size);
    }
  }

  static Future<SubtitleCue?> _parseBlock(
    _EbmlStreamReader reader,
    int blockSize,
    IndexedSubtitleTrack track,
    int clusterBaseMs, {
    required bool isSimple,
  }) async {
    final payload = await reader.readBytes(blockSize);
    return _blockToCue(payload, track, clusterBaseMs,
        allowKeyframeFlag: isSimple);
  }

  static Future<SubtitleCue?> _parseBlockGroup(
    _EbmlStreamReader reader,
    int groupSize,
    IndexedSubtitleTrack track,
    int clusterBaseMs,
  ) async {
    final end = reader.position + groupSize;
    while (reader.position < end) {
      final el = await reader.readId();
      if (el < 0) break;
      final size = await reader.readSize();
      if (el == _Ebml.block) {
        final payload = await reader.readBytes(size);
        return _blockToCue(payload, track, clusterBaseMs,
            allowKeyframeFlag: false);
      }
      await reader.skip(size);
    }
    return null;
  }

  /// Matroska Block 载荷：轨 VINT + int16(相对簇时戳) + flags + 文本。
  static SubtitleCue? _blockToCue(
    Uint8List payload,
    IndexedSubtitleTrack track,
    int clusterBaseMs, {
    required bool allowKeyframeFlag,
  }) {
    if (payload.isEmpty) return null;
    // 轨号 VINT（保持 marker 位）。
    final first = payload[0];
    var idLen = 0;
    for (var i = 0; i < 8; i++) {
      if (first & (0x80 >> i) != 0) {
        idLen = i + 1;
        break;
      }
    }
    if (idLen == 0 || payload.length < idLen + 3) return null;
    var trackId = 0;
    for (var i = 0; i < idLen; i++) {
      trackId = (trackId << 8) | payload[i];
    }
    if (trackId != _blockTrackId(track.trackNumber)) return null;
    final p = idLen;
    final rawRel = (payload[p] << 8) | payload[p + 1];
    final relMs = rawRel >= 0x8000 ? rawRel - 0x10000 : rawRel;
    final flags = payload[p + 2];
    if (allowKeyframeFlag == false && (flags & 0x80) != 0) {
      // BlockGroup 的 Block 没有关键帧位；出现了按垃圾处理。
      return null;
    }
    if (flags & 0x06 != 0) {
      // lacing（字幕轨几乎不用）：跳过（见文件头 D5 注明）。
      return null;
    }
    final textBytes = Uint8List.sublistView(payload, p + 3);
    final startMs = clusterBaseMs + relMs < 0 ? 0 : clusterBaseMs + relMs;
    final text = utf8.decode(textBytes, allowMalformed: true).trim();
    if (text.isEmpty) return null;
    return _cueFromBlockText(track, startMs, text);
  }

  /// 块文本 → cue。ASS/SSA 的块文本是 `Layer,Style,Name,mL,mR,mV,Effect,Text`
  /// （时戳在块头），拼回 `Dialogue:` 行复用统一解析。
  static SubtitleCue? _cueFromBlockText(
      IndexedSubtitleTrack track, int startMs, String text) {
    if (track.codecId == IndexedSubtitleTrack.assCodec ||
        track.codecId == IndexedSubtitleTrack.ssaCodec) {
      final fields = text.split(',');
      if (fields.length < 8) return null;
      final line = 'Dialogue: 0,${_assTime(startMs)},${_assTime(startMs + 2000)},'
          '${fields.sublist(1).join(',')}';
      final cues = parsers.parseAss(line);
      if (cues.isEmpty) return null;
      return cues.first;
    }
    // UTF8 / WEBVTT：直接文本（可含多行）。
    return SubtitleCue(
      start: Duration(milliseconds: startMs),
      end: Duration(milliseconds: startMs + 2500),
      text: text,
    );
  }

  static String _assTime(int ms) {
    final h = ms ~/ 3600000;
    final m = (ms % 3600000) ~/ 60000;
    final s = (ms % 60000) ~/ 1000;
    final cs = (ms % 1000) ~/ 10;
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.'
        '${cs.toString().padLeft(2, '0')}';
  }

  /// Matroska 块头里的轨 ID = 轨号的 VINT 编码（带 marker 位）。
  static int _blockTrackId(int trackNumber) {
    for (var n = 1; n <= 8; n++) {
      if (trackNumber < (1 << (7 * n)) - 1) {
        return (1 << (7 * n)) | trackNumber;
      }
    }
    return trackNumber;
  }
}

class _TrackDraft {
  int trackNumber = 0;
  int trackType = 0;
  bool isDefault = false;
  bool isForced = false;
  String? codecId;
  String? language;
  String? languageIetf;
  String? name;
}

/// 流式 EBML 读取器（只 pull 需要的字节，内存占用与文件大小无关）。
class _EbmlStreamReader {
  _EbmlStreamReader._(this._stream);

  final Stream<List<int>> _stream;
  final List<int> _buf = [];
  int _bufPos = 0;
  int _consumed = 0;
  bool _eof = false;
  StreamIterator<List<int>>? _iterator;

  static Future<_EbmlStreamReader> open(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw MkvSubtitleIndexException('file not found: $path');
    }
    return _EbmlStreamReader._(file.openRead());
  }

  int get position => _consumed;

  bool get isEof => _eof && _buf.length - _bufPos <= 0;

  Future<bool> _fill(int need) async {
    while (_buf.length - _bufPos < need) {
      if (_eof) return false;
      _iterator ??= StreamIterator(_stream);
      if (!await _iterator!.moveNext()) {
        _eof = true;
        return _buf.length - _bufPos >= need;
      }
      _buf.addAll(_iterator!.current);
    }
    return true;
  }

  void _compact() {
    if (_bufPos == 0) return;
    _buf.removeRange(0, _bufPos);
    _bufPos = 0;
  }

  /// 元素 ID（VINT，保留 marker 位）；EOF 返回 -1。
  Future<int> readId() async {
    if (!await _peekAvailable(1)) return -1;
    final first = _buf[_bufPos];
    var len = 0;
    for (var i = 0; i < 8; i++) {
      if (first & (0x80 >> i) != 0) {
        len = i + 1;
        break;
      }
    }
    if (len == 0 || !await _fill(len)) return -1;
    var v = 0;
    for (var i = 0; i < len; i++) {
      v = (v << 8) | _buf[_bufPos + i];
    }
    _bufPos += len;
    _consumed += len;
    _compact();
    return v;
  }

  /// 元素长度（VINT 去 marker）；unknown（全 1）返回 -1。
  Future<int> readSize() async {
    if (!await _peekAvailable(1)) return -2;
    final first = _buf[_bufPos];
    var len = 0;
    for (var i = 0; i < 8; i++) {
      if (first & (0x80 >> i) != 0) {
        len = i + 1;
        break;
      }
    }
    if (len == 0 || !await _fill(len)) return -2;
    var v = first & (0xFF >> len);
    var unknown = v == (0xFF >> len);
    for (var i = 1; i < len; i++) {
      final b = _buf[_bufPos + i];
      if (b != 0xFF) unknown = false;
      v = (v << 8) | b;
    }
    _bufPos += len;
    _consumed += len;
    _compact();
    return unknown ? -1 : v;
  }

  Future<bool> _peekAvailable(int n) => _fill(n);

  Future<int> readUint(int size) async {
    if (size <= 0 || size > 8 || !await _fill(size)) return 0;
    var v = 0;
    for (var i = 0; i < size; i++) {
      v = (v << 8) | _buf[_bufPos + i];
    }
    _bufPos += size;
    _consumed += size;
    _compact();
    return v;
  }

  Future<String> readAscii(int size) async {
    final bytes = await readBytes(size);
    return ascii.decode(bytes, allowInvalid: true);
  }

  Future<String> readUtf8(int size) async {
    final bytes = await readBytes(size);
    return utf8.decode(bytes, allowMalformed: true);
  }

  Future<Uint8List> readBytes(int size) async {
    if (size < 0) return Uint8List(0);
    if (!await _fill(size)) return Uint8List(0);
    final out = Uint8List.fromList(_buf.sublist(_bufPos, _bufPos + size));
    _bufPos += size;
    _consumed += size;
    _compact();
    return out;
  }

  Future<void> skip(int size) async {
    if (size <= 0) return;
    // 跳过也要走缓冲（流式没有 seek）。
    const chunk = 64 * 1024;
    var left = size;
    while (left > 0) {
      final take = left > chunk ? chunk : left;
      if (!await _fill(take)) return;
      _bufPos += take;
      _consumed += take;
      left -= take;
      _compact();
    }
  }

  Future<void> close() async {
    await _iterator?.cancel();
  }
}
