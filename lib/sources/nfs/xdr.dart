import 'dart:convert';
import 'dart:typed_data';

/// XDR 编解码 —— 对应原版 `sources/nfs/xdr.dart`（ONC RPC 的表示层）。
///
/// 规则（RFC 4506）：一切按 4 字节对齐；整数大端；变长 opaque/string 前缀
/// 4 字节长度再补 0 到 4 的倍数；`bool` 是 0/1 的 u32；`uint64` 高字在前。
class XdrWriter {
  final BytesBuilder _out = BytesBuilder();

  int get length => _out.length;

  void u32(int value) {
    final b = ByteData(4)..setUint32(0, value & 0xFFFFFFFF);
    _out.add(b.buffer.asUint8List());
  }

  void i32(int value) => u32(value);

  void u64(int value) {
    final b = ByteData(8)..setUint64(0, value & 0xFFFFFFFFFFFFFFFF);
    _out.add(b.buffer.asUint8List());
  }

  void i64(int value) => u64(value);

  void boolean(bool value) => u32(value ? 1 : 0);

  /// 定长 opaque（补 0 到 4 字节，无长度前缀）。
  void fixedOpaque(List<int> bytes) {
    _out.add(bytes);
    final pad = (4 - (bytes.length % 4)) % 4;
    if (pad > 0) _out.add(List<int>.filled(pad, 0));
  }

  /// 变长 opaque：u32 长度 + 数据 + 补 0。
  void opaque(List<int> bytes) {
    u32(bytes.length);
    fixedOpaque(bytes);
  }

  /// 字符串（UTF-8 的变长 opaque）。
  void string(String value) => opaque(utf8.encode(value));

  /// 变长数组：u32 长度 + 各元素。
  void array<T>(List<T> items, void Function(T item) write) {
    u32(items.length);
    for (final item in items) {
      write(item);
    }
  }

  List<int> takeBytes() => _out.takeBytes();
  Uint8List takeUint8List() => _out.takeBytes();
}

/// XDR 读取器。
class XdrReader {
  XdrReader(this._bytes, [this._offset = 0]);

  final Uint8List _bytes;
  int _offset;

  int get offset => _offset;
  int get remaining => _bytes.length - _offset;
  bool get atEnd => remaining <= 0;

  void _need(int n) {
    if (remaining < n) {
      throw XdrException('XDR 数据不足：需要 $n 字节，只剩 $remaining');
    }
  }

  int u32() {
    _need(4);
    final value = ByteData.sublistView(_bytes, _offset, _offset + 4).getUint32(0);
    _offset += 4;
    return value;
  }

  int i32() {
    final value = u32();
    return value >= 0x80000000 ? value - 0x100000000 : value;
  }

  int u64() {
    _need(8);
    final value =
        ByteData.sublistView(_bytes, _offset, _offset + 8).getUint64(0);
    _offset += 8;
    return value;
  }

  int i64() => u64();

  bool boolean() => u32() != 0;

  Uint8List fixedOpaque(int length) {
    _need(length);
    final out = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    final pad = (4 - (length % 4)) % 4;
    if (pad > 0) {
      _need(pad);
      _offset += pad;
    }
    return out;
  }

  Uint8List opaque() => fixedOpaque(u32());

  String string() => utf8.decode(opaque());

  List<T> array<T>(T Function() read) {
    final count = u32();
    return List<T>.generate(count, (_) => read());
  }

  /// 剩余字节（复制）。
  Uint8List rest() {
    final out = Uint8List.fromList(
        Uint8List.sublistView(_bytes, _offset, _bytes.length));
    _offset = _bytes.length;
    return out;
  }
}

/// XDR 解析错误。
class XdrException implements Exception {
  const XdrException(this.message);

  final String message;

  @override
  String toString() => 'XdrException: $message';
}
