import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/bif_file.dart';

/// 按规范构造一个最小 BIF 文件:64 字节头 + (n+1) 条索引(含终结符) + 数据区。
Uint8List buildBif({
  int version = 0,
  int timescale = 1000,
  int interval = 10000,
  required List<int> frameSizes,
}) {
  final n = frameSizes.length;
  const headerBytes = 64;
  final indexBytes = (n + 1) * 12;
  final dataBytes = frameSizes.fold<int>(0, (a, b) => a + b);
  final bytes = Uint8List(headerBytes + indexBytes + dataBytes);
  final bd = ByteData.sublistView(bytes);
  bytes[0] = 0x42; // 'B'
  bytes[1] = 0x49; // 'I'
  bytes[2] = 0x46; // 'F'
  bytes[3] = 0xFF;
  bd.setUint32(4, version, Endian.little);
  bd.setUint32(8, n, Endian.little);
  bd.setUint32(12, timescale, Endian.little);
  bd.setUint32(16, interval, Endian.little);
  var off = headerBytes + indexBytes;
  var p = headerBytes;
  for (var i = 0; i < n; i++) {
    bd.setUint32(p, i * interval, Endian.little); // timestamp(timescale 单位)
    bd.setUint64(p + 4, off, Endian.little);
    for (var k = 0; k < frameSizes[i]; k++) {
      bytes[off + k] = (i * 31 + k) & 0xFF;
    }
    off += frameSizes[i];
    p += 12;
  }
  bd.setUint32(p, 0xFFFFFFFF, Endian.little); // 索引终结符
  return bytes;
}

void main() {
  group('BifFile.parse(对应原版 bif_file.dart)', () {
    test('头部字段与索引/数据切分', () {
      final bif = BifFile.parse(buildBif(
        version: 0,
        timescale: 1000,
        interval: 10000,
        frameSizes: [10, 20, 30],
      ));
      expect(bif.version, 0);
      expect(bif.timescale, 1000);
      expect(bif.intervalMs, 10000);
      expect(bif.entries.length, 3);
      expect(bif.entries[0].timestampMs, 0);
      expect(bif.entries[1].timestampMs, 10000);
      expect(bif.entries[2].timestampMs, 20000);
      // 数据块按「自身 offset → 下一条 offset」切分
      expect(bif.entries[0].jpeg.length, 10);
      expect(bif.entries[1].jpeg.length, 20);
      expect(bif.entries[2].jpeg.length, 30); // 末帧到文件尾
      expect(bif.entries[0].jpeg[0], 0);
      expect(bif.entries[1].jpeg[0], 31);
      expect(bif.entries[2].jpeg[0], 62);
    });

    test('nearest 向下取最近帧;早于首帧回落到首帧', () {
      final bif = BifFile.parse(buildBif(frameSizes: [4, 4, 4]));
      expect(bif.nearest(0), same(bif.entries[0]));
      expect(bif.nearest(9999), same(bif.entries[0]));
      expect(bif.nearest(10000), same(bif.entries[1]));
      expect(bif.nearest(15000), same(bif.entries[1]));
      expect(bif.nearest(999999), same(bif.entries[2]));
      // timescale ≠ 1000:时间戳换算
      final b2 = BifFile.parse(buildBif(timescale: 10000, interval: 10000, frameSizes: [4, 4]));
      expect(b2.entries[1].timestampMs, 1000); // ts=10000,timescale=10000 → 1000ms
    });

    test('坏魔数 / 文件过短抛 FormatException', () {
      final bad = Uint8List(200);
      bad.setAll(0, [0x00, 0x01, 0x02, 0x03]);
      expect(() => BifFile.parse(bad), throwsFormatException);
      expect(() => BifFile.parse(Uint8List(10)), throwsFormatException);
    });
  });
}
