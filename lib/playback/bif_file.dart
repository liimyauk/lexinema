import 'dart:typed_data';

/// BIF(Bookmark Interchange Format)trickplay 缩略图文件解析。
/// 对应原版 playback/bif_file.dart + lexinema_frame_grabber 原生库产出的
/// 拖动预览时间轴(README 残留未知 4 的补充实现)。
///
/// 格式(Netflix BIF,小端):
/// - 0..3   魔数 'B','I','F',0xFF
/// - 4..7   版本(uint32)
/// - 8..11  图片数(uint32)
/// - 12..15 timescale(通常 1000,即时间戳单位为毫秒)
/// - 16..19 建议呈现间隔(毫秒)
/// - 20..63 保留
/// - 之后是 N 条 12 字节索引:timestamp(uint32,0xFFFFFFFF 为终结符)+ offset(uint64,
///   绝对文件偏移);图片块从自身 offset 延伸到下一条 offset(末条到文件尾),内容为 JPEG。
class BifFile {
  BifFile._({
    required this.version,
    required this.timescale,
    required this.intervalMs,
    required this.entries,
  });

  final int version;

  /// 时间戳换算刻度(timestampMs = timestamp * 1000 / timescale)。
  final int timescale;

  /// 建议呈现间隔(相邻帧的目标间隔,毫秒)。
  final int intervalMs;

  /// 按 timestampMs 升序的帧列表。
  final List<BifEntry> entries;

  factory BifFile.parse(Uint8List bytes) {
    if (bytes.length < 64) {
      throw const FormatException('BIF 文件过短');
    }
    if (bytes[0] != 0x42 || bytes[1] != 0x49 || bytes[2] != 0x46 || bytes[3] != 0xFF) {
      throw const FormatException('BIF 魔数不符');
    }
    final b = ByteData.sublistView(bytes);
    final version = b.getUint32(4, Endian.little);
    final timescale = b.getUint32(12, Endian.little);
    final interval = b.getUint32(16, Endian.little);

    // 索引区:读到终结符为止;头部声明的图片数仅作参考,以实际索引为准。
    var p = 64;
    final index = <(int, int)>[]; // (timestamp, offset)
    while (p + 12 <= bytes.length) {
      final ts = b.getUint32(p, Endian.little);
      final off = b.getUint64(p + 4, Endian.little);
      p += 12;
      if (ts == 0xFFFFFFFF) break;
      index.add((ts, off));
    }

    final entries = <BifEntry>[];
    for (var i = 0; i < index.length; i++) {
      final (ts, off) = index[i];
      if (off < p || off >= bytes.length) continue; // 越界条目丢弃
      final end = i + 1 < index.length ? index[i + 1].$2 : bytes.length;
      final len = end.clamp(off + 1, bytes.length) - off;
      final tsMs = timescale > 0 ? ts * 1000 ~/ timescale : ts;
      entries.add(BifEntry(
        timestampMs: tsMs,
        offset: off,
        jpeg: Uint8List.sublistView(bytes, off, off + len),
      ));
    }
    return BifFile._(
      version: version,
      timescale: timescale,
      intervalMs: interval,
      entries: entries,
    );
  }

  /// 定位播放时刻的缩略图:取 timestampMs <= positionMs 的最近一帧。
  /// (BIF 帧通常落在 interval 网格上,等价于向下取整到网格。)
  BifEntry? nearest(int positionMs) {
    if (entries.isEmpty) return null;
    var lo = 0, hi = entries.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (entries[mid].timestampMs <= positionMs) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans < 0 ? entries.first : entries[ans];
  }
}

/// 单帧缩略图。
class BifEntry {
  const BifEntry({
    required this.timestampMs,
    required this.offset,
    required this.jpeg,
  });

  final int timestampMs;
  final int offset;
  final Uint8List jpeg;
}
