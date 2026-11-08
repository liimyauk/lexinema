import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 文本编码嗅探 —— 对应原版 `services/text_encoding_channel.dart`。
///
/// 原版用 **uchardet**（`Uchardet.framework`，克隆逐字节复用同一框架）做字符集
/// 检测；克隆的原生侧 `dlopen` 框架并走它的 C API（`uchardet_new` /
/// `handle_data` / `data_end` / `get_charset`），解码用 CoreFoundation 的
/// IANA 字符集名转换（GB18030/Big5/Shift_JIS/EUC-KR/Windows-125x… 都能接）。
///
/// 用途：外挂字幕文件（`_loadSidecar` / 手动选字幕）常见非 UTF-8 编码，
/// 按「嗅探 → 原生解码 → 失败退回 UTF-8 宽容解码」读取。
class TextEncodingChannel {
  TextEncodingChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('lexinema/text_encoding');

  final MethodChannel _channel;

  bool _broken = false;

  /// 嗅探字符集（IANA 名）；通道不可用或无法判断返回 null。
  Future<String?> detect(Uint8List bytes) async {
    if (_broken) return null;
    try {
      final charset = await _channel.invokeMethod<String>(
          'detect', <String, Object?>{'bytes': bytes});
      return (charset == null || charset.isEmpty) ? null : charset;
    } on PlatformException {
      _broken = true;
      return null;
    } on MissingPluginException {
      _broken = true;
      return null;
    }
  }

  /// 解码文本：嗅探 → 原生解码；任何一步失败退回 UTF-8 宽容解码
  ///（`allowMalformed` 不会抛异常，坏字节变 U+FFFD）。
  Future<String> decodeText(Uint8List bytes) async {
    final charset = await detect(bytes);
    if (charset != null && charset.toLowerCase() != 'utf-8') {
      try {
        final text = await _channel.invokeMethod<String>(
            'decode', <String, Object?>{'bytes': bytes, 'charset': charset});
        if (text != null) return text;
      } on PlatformException {
        _broken = true;
      } on MissingPluginException {
        _broken = true;
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 读一个文本文件（字幕）：字节级读取 + 编码嗅探解码。
  Future<String> readTextFile(String path) =>
      decodeText(File(path).readAsBytesSync());
}
