import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 回归守卫：`lexinema/text_encoding` 的原生解码依赖 CoreFoundation 的
/// `CFStringConvertIANACharSetNameToEncoding`。真实 C 原型是**单参数**
/// `CFStringEncoding CFStringConvertIANACharSetNameToEncoding(CFStringRef)`。
///
/// 曾经误写成「双参数 + DarwinBoolean 返回值」：out 参数永远不被写，`cfEnc`
/// 保持 0（kCFStringEncodingMacRoman），GBK/Big5 字幕全按 MacRoman 单字节解码，
/// 真机表现为学习条乱码。Dart 侧无法直接调原生通道，故在此锁住声明形态。
void main() {
  test('原生文本解码使用真实的单参数 CF 原型', () {
    final src =
        File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
    final decl = RegExp(
      r'@_silgen_name\("CFStringConvertIANACharSetNameToEncoding"\)\s*\n'
      r'func\s+\w+\(([^)]*)\)\s*->\s*(\w+)',
      multiLine: true,
    ).firstMatch(src);
    expect(decl, isNotNull, reason: '找不到 @_silgen_name 声明');
    final params = decl!.group(1)!.trim();
    expect(params.split(',').length, 1,
        reason: 'CFStringConvertIANACharSetNameToEncoding 只有一个 CFString 参数');
    expect(decl.group(2), 'CFStringEncoding');
    // 旧错误形态（out 指针 + DarwinBoolean）不得复活。
    expect(src, isNot(contains('UnsafeMutablePointer<CFStringEncoding>')));
  });
}
