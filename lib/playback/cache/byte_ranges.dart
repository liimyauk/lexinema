/// Range 头解析 —— 对应原版 `playback/cache/byte_ranges.dart`。
///
/// mpv（以及 ffmpeg 的 http 协议）对本地缓存端点发的是标准 HTTP Range：
///
/// ```
/// bytes=0-          从头到尾
/// bytes=1048576-    从偏移到末尾（分块缓存最常用）
/// bytes=-65536      末尾 65536 字节（mkv 读 Cues/SeekHead 时常见）
/// bytes=0-1023      闭区间
/// ```
///
/// 原版把这套语义单独拆成文件，是因为缓存服务要按"块号"处理区间，
/// 而不是把 `start-end` 直接透传给上游。
library;

/// 一段请求区间（左闭右闭）。[start] 为 null 表示"后缀写法"（只给了长度）。
class ByteRange {
  const ByteRange({this.start, this.end, this.suffixLength});

  /// 起点（含）。null = 未指定（后缀写法）。
  final int? start;

  /// 终点（含）。null = 到文件末尾。
  final int? end;

  /// `bytes=-N` 形式的长度。
  final int? suffixLength;

  bool get isSuffix => start == null && suffixLength != null;

  /// 解析 `Range: bytes=…`；格式不合法或不是单区间时返回 null（按整文件处理）。
  ///
  /// 多区间（`bytes=0-99,200-299`）在本缓存层不支持：mpv 播放时不发多区间，
  /// 真收到就退回整文件，避免半对半错。
  static ByteRange? parse(String? header) {
    if (header == null) return null;
    final value = header.trim();
    if (!value.toLowerCase().startsWith('bytes=')) return null;
    final spec = value.substring('bytes='.length).trim();
    if (spec.isEmpty || spec.contains(',')) return null;
    final dash = spec.indexOf('-');
    if (dash < 0) return null;
    final left = spec.substring(0, dash).trim();
    final right = spec.substring(dash + 1).trim();
    if (left.isEmpty) {
      final length = int.tryParse(right);
      if (length == null || length <= 0) return null;
      return ByteRange(suffixLength: length);
    }
    final start = int.tryParse(left);
    if (start == null || start < 0) return null;
    if (right.isEmpty) return ByteRange(start: start);
    final end = int.tryParse(right);
    if (end == null || end < start) return null;
    return ByteRange(start: start, end: end);
  }

  /// 结合总长度把区间规整成 `[start, end]`（闭区间，均在 `0..total-1` 内）。
  ///
  /// [total] 未知（上游不给 Content-Length）时返回 null，由调用方决定怎么处理。
  ({int start, int end})? resolve(int total) {
    if (total <= 0) return null;
    if (isSuffix) {
      final length = suffixLength!.clamp(0, total);
      return (start: total - length, end: total - 1);
    }
    final s = (start ?? 0).clamp(0, total - 1);
    final e = (end ?? total - 1).clamp(s, total - 1);
    return (start: s, end: e);
  }

  /// `bytes start-end/total`（Content-Range 值）。
  static String contentRange(int start, int end, int total) =>
      'bytes $start-$end/$total';
}

/// 把闭区间按块大小切成块号区间，供 [BlockStore] 逐块读取。
///
/// 原版缓存按块落盘，因此一次 Range 请求会被拆成若干整块 + 首尾两块的部分切片。
List<({int index, int from, int to})> blocksFor(
  int start,
  int end,
  int blockSize,
) {
  if (blockSize <= 0 || end < start) return const [];
  final out = <({int index, int from, int to})>[];
  var pos = start;
  while (pos <= end) {
    final index = pos ~/ blockSize;
    final blockStart = index * blockSize;
    final from = pos - blockStart;
    final to = (end - blockStart).clamp(0, blockSize - 1);
    out.add((index: index, from: from, to: to));
    pos = blockStart + to + 1;
  }
  return out;
}
