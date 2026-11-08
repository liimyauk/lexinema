import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/language_detector_channel.dart';
import 'package:lexinema/services/logging/app_log.dart';

/// P10 · `lexinema/language_detector` 通道契约。
///
/// 通道名/类名/方法名/失败文案均来自原版 AOT 串池：
/// `lexinema/language_detector`、`LanguageDetectorChannel`、`detect`、
/// `Language detection failed`。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vz_lang_test');
    AppLog.start(dir, clock: () => DateTime(2026, 10, 18, 20, 0, 0, 0));
    addTearDown(() => AppLog.instance?.dispose());
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel(kLanguageDetectorChannelName), null);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String logText() {
    final file = File('${dir.path}/logs/lexinema-2026-10-18.log');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  void mockDetect(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(kLanguageDetectorChannelName),
            (call) => handler(call));
  }

  group('标签归一化（与 subtitle_preference 兼容）', () {
    test('NLLanguage 原始值 → 应用标签', () {
      expect(normalizeDetectedLanguage('zh-Hans'), 'zh-CN');
      expect(normalizeDetectedLanguage('zh-Hans-CN'), 'zh-CN');
      expect(normalizeDetectedLanguage('zh-Hant'), 'zh-TW');
      expect(normalizeDetectedLanguage('zh-TW'), 'zh-TW');
      expect(normalizeDetectedLanguage('en-US'), 'en');
      expect(normalizeDetectedLanguage('ja-JP'), 'ja');
      expect(normalizeDetectedLanguage('ko-KR'), 'ko');
      expect(normalizeDetectedLanguage('fr'), 'fr');
      expect(normalizeDetectedLanguage(null), isNull);
      expect(normalizeDetectedLanguage('  '), isNull);
    });

    test('ISO 639-2/B（Matroska 旧码）别名', () {
      expect(normalizeDetectedLanguage('chi'), 'zh-CN');
      expect(normalizeDetectedLanguage('eng'), 'en');
      expect(normalizeDetectedLanguage('jpn'), 'ja');
      expect(normalizeDetectedLanguage('kor'), 'ko');
      expect(normalizeDetectedLanguage('ger'), 'de');
    });

    test('extractLanguage 兼容 String / Map 两种返回形态', () {
      expect(extractLanguage('en'), 'en');
      expect(extractLanguage({'language': 'zh-Hans'}), 'zh-Hans');
      expect(extractLanguage({'languageCode': 'ja'}), 'ja');
      expect(extractLanguage(null), isNull);
      expect(extractLanguage(42), isNull);
    });
  });

  group('脚本启发式兜底', () {
    test('英文/中文/日文/韩文/俄文', () {
      expect(heuristicLanguage('Practice makes perfect every single day.'),
          'en');
      expect(heuristicLanguage('这是 GBK 编码的字幕'), 'zh-CN');
      expect(heuristicLanguage('こんにちは、世界。'), 'ja');
      expect(heuristicLanguage('안녕하세요 반갑습니다'), 'ko');
      expect(heuristicLanguage('Привет, мир'), 'ru');
    });

    test('纯符号/空文本返回 null', () {
      expect(heuristicLanguage(''), isNull);
      expect(heuristicLanguage('--- ... !!!'), isNull);
    });
  });

  group('原生通道', () {
    test('detect 返回 Map → 归一化；参数是 text', () async {
      Map<Object?, Object?>? args;
      mockDetect((call) async {
        expect(call.method, 'detect');
        args = call.arguments as Map<Object?, Object?>?;
        return {'language': 'zh-Hans', 'confidence': 0.91};
      });
      final detector = LanguageDetectorChannel();
      expect(await detector.detect('这是一行中文字幕'), 'zh-CN');
      expect(args?['text'], '这是一行中文字幕');
      expect(detector.detectCalls, 1);
    });

    test('detect 返回 String → 归一化', () async {
      mockDetect((call) async => 'en-US');
      final detector = LanguageDetectorChannel();
      expect(await detector.detect('hello world'), 'en');
    });

    test('空文本不调通道', () async {
      var called = 0;
      mockDetect((call) async {
        called++;
        return 'en';
      });
      final detector = LanguageDetectorChannel();
      expect(await detector.detect('   '), isNull);
      expect(called, 0);
    });

    test('原生失败 → 契约日志 + 启发式兜底', () async {
      mockDetect((call) async => throw PlatformException(
          code: 'no-language', message: 'Language detection failed'));
      final detector = LanguageDetectorChannel();
      expect(await detector.detect('这是中文'), 'zh-CN');
      expect(logText(), contains('[lexinema.learning]'));
      expect(logText(), contains('Language detection failed'));
    });

    test('无原生通道（MissingPlugin）→ 静默启发式', () async {
      // 不注册 handler 即为 MissingPluginException。
      final detector = LanguageDetectorChannel();
      expect(await detector.detect('hello world'), 'en');
    });
  });
}
