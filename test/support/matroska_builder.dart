/// 测试用极简 Matroska 构建器：手写 EBML（无 ffmpeg 依赖），与 C 探针
/// `/tmp/make_mkv.py` 同构——`vz_subtitle_extract` 实测能正确解析其字幕轨
/// （进度文档「实证探针」一节）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// VINT 长度编码（去 marker 位；元素 ID 用 `_idBytes`）。
List<int> _vint(int value) {
  for (var n = 1; n <= 8; n++) {
    if (value < (1 << (7 * n)) - 1) {
      final out = ByteData(n);
      final marked = (1 << (7 * n)) | value;
      for (var i = 0; i < n; i++) {
        out.setUint8(i, (marked >> (8 * (n - 1 - i))) & 0xFF);
      }
      return out.buffer.asUint8List();
    }
  }
  throw ArgumentError('vint too large');
}

List<int> _uint(int value) {
  var n = 1;
  while (value >= (1 << (8 * n))) {
    n++;
  }
  final out = ByteData(n);
  for (var i = 0; i < n; i++) {
    out.setUint8(i, (value >> (8 * (n - 1 - i))) & 0xFF);
  }
  return out.buffer.asUint8List();
}

List<int> _uintFixed(int value, int n) {
  final out = ByteData(n);
  for (var i = 0; i < n; i++) {
    out.setUint8(i, (value >> (8 * (n - 1 - i))) & 0xFF);
  }
  return out.buffer.asUint8List();
}

/// 元素 ID 编码：ID 常量自带 marker 位，按自然字节长原样大端输出。
List<int> _idBytes(int id) {
  final n = (id.bitLength + 7) ~/ 8;
  final out = ByteData(n);
  for (var i = 0; i < n; i++) {
    out.setUint8(i, (id >> (8 * (n - 1 - i))) & 0xFF);
  }
  return out.buffer.asUint8List();
}

List<int> el(int id, List<int> payload) =>
    [..._idBytes(id), ..._vint(payload.length), ...payload];

/// 主元素：子元素先各自编码再拼接（避免嵌套字面量被推断成 `List<int>`）。
List<int> els(int id, List<List<int>> children) =>
    el(id, [for (final c in children) ...c]);

List<int> _u(int id, int value) => el(id, _uint(value));

List<int> _s(int id, String text) => el(id, utf8.encode(text));

/// 一条 cue：`(相对簇时戳 ms, 文本)`。
typedef MkvCue = (int, String);

final class MkvTrackSpec {
  MkvTrackSpec({
    required this.number,
    required this.codecId,
    this.cues = const <MkvCue>[],
    this.name,
    this.language,
  });

  final int number;
  final String codecId;
  final List<MkvCue> cues;
  final String? name;
  final String? language;
}

List<int> buildMatroska({required List<MkvTrackSpec> tracks,
    int durationMs = 6000}) {
  final header = els(0x1A45DFA3, [
    _u(0x4286, 1),
    _u(0x42F7, 1),
    _u(0x42F2, 4),
    _u(0x42F3, 8),
    _s(0x4282, 'matroska'),
    _u(0x4287, 4),
    _u(0x4285, 2),
  ]);

  final info = els(0x1549A966, [
    _u(0x2AD7B1, 1000000), // TimecodeScale → 1ms
    el(0x4489, (ByteData(4)..setFloat32(0, durationMs / 1000))
        .buffer
        .asUint8List()), // Duration(秒)
    _s(0x4D80, 'vzm'),
    _s(0x5741, 'vzm'),
  ]);

  final trackEntries = <List<int>>[];
  for (final t in tracks) {
    final entry = <List<int>>[
      _u(0xD7, t.number), // TrackNumber
      _u(0x73C5, t.number), // TrackUID
      _u(0x83, 17), // TrackType = subtitle
      _s(0x86, t.codecId),
      // Video 子元素（占位宽高，avformat 不需要但保持结构真实）
      els(0xE0, [_u(0xB0, 320), _u(0xBA, 240)]),
    ];
    if (t.name != null) entry.add(_s(0x536E, t.name!));
    if (t.language != null) entry.add(_s(0x22B59C, t.language!));
    trackEntries.add(el(0xAE, entry.expand((e) => e).toList()));
  }
  final tracksEl = el(0x1654AE6B, [for (final t in trackEntries) ...t]);

  final clusterChildren = <int>[..._u(0xE7, 0)];
  for (final t in tracks) {
    for (final (tc, text) in t.cues) {
      // SimpleBlock: 轨 VINT(带 marker) + int16 相对时戳 + flags + 文本
      final payload = [
        ..._uintFixed(0x80 | t.number, 1),
        ..._uintFixed(tc, 2),
        0x80, // keyframe
        ...utf8.encode(text),
      ];
      clusterChildren.addAll(el(0xA3, payload));
    }
  }
  final cluster = el(0x1F43B675, clusterChildren);

  final segment = el(0x18538067, [...info, ...tracksEl, ...cluster]);
  return [...header, ...segment];
}

Future<File> writeMatroska(String path, List<MkvTrackSpec> tracks) async {
  final f = File(path);
  await f.parent.create(recursive: true);
  await f.writeAsBytes(buildMatroska(tracks: tracks));
  return f;
}
