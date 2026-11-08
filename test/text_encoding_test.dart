import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/text_encoding_channel.dart';

/// P5 文本编码嗅探：通道不可用时退回 UTF-8 宽容解码；通道可用时
/// 「嗅探 → 原生解码」。真实 GBK 嗅探由原生 Uchardet 在真机验证。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('通道不可用：decodeText 退回 UTF-8 宽容解码（不抛异常）', () async {
    final channel = TextEncodingChannel();
    final text = await channel.decodeText(utf8.encode('你好，字幕'));
    expect(text, '你好，字幕');

    // 坏字节变 U+FFFD，不抛。
    final broken = await channel.decodeText(Uint8List.fromList([0xFF, 0xFE]));
    expect(broken, contains('\u{FFFD}'));
    // 探测在不可用后返回 null（不再反复调用）。
    expect(await channel.detect(utf8.encode('x')), isNull);
  });

  test('通道可用：嗅探 gb18030 → 原生解码', () async {
    const raw = MethodChannel('lexinema/text_encoding');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(raw, (call) async {
      final args = (call.arguments as Map).cast<Object?, Object?>();
      final bytes = args['bytes'] as Uint8List;
      switch (call.method) {
        case 'detect':
          // GBK「字幕」两字的字节以 0xD7 0xD6 开头 → 简单判定为 gb18030。
          return bytes.length >= 2 && bytes[0] == 0xD7 && bytes[1] == 0xD6
              ? 'gb18030'
              : 'UTF-8';
        case 'decode':
          final charset = args['charset'] as String;
          return latin1.decode(bytes) == '' ? null : '解码($charset)';
        default:
          throw MissingPluginException();
      }
    });

    final channel = TextEncodingChannel();
    final gbkBytes = Uint8List.fromList([0xD7, 0xD6, 0x41]);
    expect(await channel.detect(gbkBytes), 'gb18030');
    expect(await channel.decodeText(gbkBytes), '解码(gb18030)');

    // 嗅探为 UTF-8 → 走本地宽容解码，不调用原生 decode。
    expect(await channel.decodeText(utf8.encode('plain')), 'plain');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(raw, null);
  });

  test('readTextFile：字节级读取 + 解码（不依赖 readAsString 的 UTF-8 假设）',
      () async {
    final dir = await Directory.systemTemp.createTemp('lexinema_enc_test');
    final file =
        File('${dir.path}/sub.txt');
    await file.writeAsBytes(utf8.encode('1\n00:00:01,000 --> 00:00:02,000\n字幕行\n'));
    final channel = TextEncodingChannel();
    expect(await channel.readTextFile(file.path), contains('字幕行'));
    await dir.delete(recursive: true);
  });
}
