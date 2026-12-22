import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:media_kit/media_kit.dart';

import '../services/logging/app_log.dart';

/// Microsoft Edge TTS —— 对应原版 `learning/microsoft_tts.dart`。
///
/// 协议细节全部来自原版 AOT 二进制取证（`analysis/原版应用包` 字符串池）：
/// * 端点：`wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1`
///   + `TrustedClientToken=6A5AA1D4EAFF4E9FB37E23D68491D6F4`（逐字）；
/// * `&Sec-MS-GEC=` + `&Sec-MS-GEC-Version=1-`，版本号 `143.0.3650.75`（池中唯一
///   形如 `N.N.N.N` 的浏览器版本串）；
/// * speech.config 载荷（逐字）：
///   `{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}`；
/// * ssml 报文骨架（逐字，见 `buildSsmlMessage` 的模板实现）。
/// * 请求头串：`X-RequestId:`、`\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:`、
///   `\r\nPath:ssml\r\n\r\n`；
///
/// ```text
/// <speak version='1.0' xmlns='…' xml:lang='…'><voice name='…'>
///   <prosody rate='-10%'>…</prosody></voice></speak>
/// ```
/// * 语音：`en-US-AriaNeural`（英）/ `zh-CN-XiaoxiaoNeural`(中)。
///
/// 响应按 Edge TTS 服务端协议处理（`Path:audio` 帧 = 文本头 + MP3 字节，
/// `Path:turn.end` 终止）；该侧解析在 AOT 中不可恢复，属 D5，按公开协议实现。
class MicrosoftTts {
  MicrosoftTts({
    AppLog? log,
    this.cacheMaxBytes = defaultCacheMaxBytes,
    Future<WebSocket> Function(Uri url)? wsConnect,
  })  : _log = log,
        _wsConnect = wsConnect ?? ((Uri url) => WebSocket.connect(url.toString()));

  static const String subsystem = 'lexinema.learning';

  /// 契约错误文案（`contract/errors.txt`）。
  static const String failedToSynthesize = 'Failed to synthesize speech';
  static const String failedToPlay = 'Failed to play speech';
  static const String failedToClearCache = 'Failed to clear speech cache';

  static const String endpoint =
      'wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1';
  static const String trustedClientToken =
      '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
  static const String clientVersion = '143.0.3650.75';
  static const String ssmlNamespace = 'http://www.w3.org/2001/10/synthesis';

  /// 输出格式（speech.config 载荷逐字）。
  static const String speechConfigJson =
      '{"context":{"synthesis":{"audio":{"metadataoptions":'
      '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
      '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}';

  static const String defaultEnglishVoice = 'en-US-AriaNeural';
  static const String defaultChineseVoice = 'zh-CN-XiaoxiaoNeural';

  /// 语速（SSML 骨架逐字：`rate='-10%'`）。
  static const String prosodyRate = '-10%';

  /// 合成结果内存缓存上限（原版「speech cache」的落盘形态属 D5，
  /// 这里按内存 LRU 语义实现，`clearCache()` 对应契约错误文案的来源）。
  static const int defaultCacheMaxBytes = 4 * 1024 * 1024;

  final AppLog? _log;
  final int cacheMaxBytes;

  /// WS 连接工厂（测试注入本地服务器）。
  final Future<WebSocket> Function(Uri url) _wsConnect;

  final Map<String, Uint8List> _cache = {};
  final Map<String, int> _cacheOrder = {};
  int _cacheBytes = 0;

  Player? _player;

  /// 完整 WS URL（含 Sec-MS-GEC DRM 参数）。
  static Uri endpointUrl({DateTime? now}) {
    final gec = secMsGec(now: now);
    return Uri.parse(
        '$endpoint?TrustedClientToken=$trustedClientToken'
        '&Sec-MS-GEC=$gec'
        '&Sec-MS-GEC-Version=1-$clientVersion');
  }

  /// `Sec-MS-GEC`：SHA-256(令牌 + 5 分钟对齐的 Windows FILETIME ticks) 大写十六进制。
  ///
  /// 对齐粒度 3000000000（100ns 单位 × 300 秒）；属公开客户端协议，D5 标注。
  static String secMsGec({DateTime? now}) {
    final utc = (now ?? DateTime.now()).toUtc();
    final epoch1600 = DateTime.utc(1601, 1, 1);
    var ticks = utc.difference(epoch1600).inMilliseconds * 10000;
    ticks -= ticks % 3000000000;
    final material = '$trustedClientToken$ticks';
    return crypto.sha256.convert(utf8.encode(material)).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  /// 组装 ssml 报文（逐字对拍二进制骨架）。
  static Uint8List buildSsmlMessage({
    required String text,
    required String voice,
    required String lang,
    required String requestId,
    required String timestamp,
  }) {
    final message = 'X-RequestId:$requestId'
        '\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:$timestamp'
        '\r\nPath:ssml\r\n\r\n'
        "<speak version='1.0' xmlns='$ssmlNamespace' xml:lang='$lang'>"
        "<voice name='$voice'>"
        "<prosody rate='$prosodyRate'>"
        '${_escape(text)}'
        '</prosody></voice></speak>';
    return utf8.encode(message);
  }

  /// 组装 speech.config 报文（连接后第一条）。
  static Uint8List buildSpeechConfigMessage(String timestamp) => utf8.encode(
      'X-Timestamp:$timestamp'
      '\r\nContent-Type:application/json; charset=utf-8'
      '\r\nPath:speech.config\r\n\r\n$speechConfigJson');

  /// 合成一段语音，返回 MP3 字节（`audio-24khz-48kbitrate-mono-mp3`）。
  Future<Uint8List> synthesize(
    String text, {
    bool chinese = false,
    String? voice,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return Uint8List(0);
    final key = _cacheKey(trimmed, chinese, voice);
    final cached = _cache[key];
    if (cached != null) return cached;

    try {
      final audio = await _synthesizeOverWs(
        trimmed,
        voice: voice ??
            (chinese ? defaultChineseVoice : defaultEnglishVoice),
        lang: chinese ? 'zh-CN' : 'en-US',
      );
      _cachePut(key, audio);
      return audio;
    } on TtsException {
      rethrow;
    } catch (e) {
      _log?.warn(subsystem, '$failedToSynthesize: $e');
      throw TtsException(failedToSynthesize);
    }
  }

  /// 合成并播放（打断上一段）。
  Future<void> speak(String text,
      {bool chinese = false, String? voice}) async {
    final Uint8List audio;
    try {
      audio = await synthesize(text, chinese: chinese, voice: voice);
    } catch (_) {
      // synthesize 已落日志，这里只把「播放失败」留给下方。
      rethrow;
    }
    if (audio.isEmpty) return;
    try {
      await stop();
      final player = _player ??= Player();
      // media_kit 支持内存字节源；等价于原版播放合成的 MP3 流。
      await player.open(Media(await _tempFile(audio)));
      await player.play();
    } catch (e) {
      _log?.warn(subsystem, '$failedToPlay: $e');
      throw TtsException(failedToPlay);
    }
  }

  Future<void> stop() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
  }

  /// 直接播放一个音频 URL —— 词典发音 mp3（页面 `data-mp3link` 链接）。
  /// 复用 TTS 的播放器实例；失败文案与播放合成语音同一条契约行。
  Future<void> playUrl(String url) async {
    try {
      await stop();
      final player = _player ??= Player();
      await player.open(Media(url));
      await player.play();
    } catch (e) {
      _log?.warn(subsystem, '$failedToPlay: $e');
      throw TtsException(failedToPlay);
    }
  }

  /// 清空语音缓存（设置入口；契约文案 `Failed to clear speech cache`）。
  void clearCache() {
    try {
      _cache.clear();
      _cacheOrder.clear();
      _cacheBytes = 0;
    } catch (e) {
      _log?.warn(subsystem, '$failedToClearCache: $e');
      throw TtsException(failedToClearCache);
    }
  }

  /// 缓存占用（设置页统计）。
  int get cacheBytes => _cacheBytes;
  int get cacheCount => _cache.length;

  // ---------- WS 合成 ----------

  Future<Uint8List> _synthesizeOverWs(
    String text, {
    required String voice,
    required String lang,
  }) async {
    final WebSocket socket;
    try {
      socket = await _wsConnect(endpointUrl());
    } catch (e) {
      _log?.warn(subsystem, '$failedToSynthesize: connect: $e');
      throw TtsException(failedToSynthesize);
    }
    final audio = BytesBuilder(copy: false);
    final done = Completer<void>();
    final requestId = _guid();
    final timestamp = _timestamp();

    late final StreamSubscription<dynamic> sub;
    sub = socket.listen(
      (data) {
        if (data is List<int>) {
          // 二进制帧：文本头 + `\r\nPath:audio\r\n\r\n` + MP3 字节。
          final marker = utf8.encode('\r\nPath:audio\r\n\r\n');
          final index = _indexOf(Uint8List.fromList(data), marker);
          if (index >= 0) {
            audio.add(data.sublist(index + marker.length));
          }
        } else if (data is String) {
          if (data.contains('Path:turn.end')) {
            if (!done.isCompleted) done.complete();
          }
        }
      },
      onError: (Object e) {
        if (!done.isCompleted) done.completeError(e);
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );

    try {
      // Edge TTS 的请求报文是 TEXT 帧（头 + body 都是文本）。
      socket.add(utf8.decode(buildSpeechConfigMessage(timestamp)));
      socket.add(utf8.decode(buildSsmlMessage(
        text: text,
        voice: voice,
        lang: lang,
        requestId: requestId,
        timestamp: timestamp,
      )));
      await done.future.timeout(const Duration(seconds: 20));
    } finally {
      await sub.cancel();
      await socket.close();
    }

    final bytes = audio.takeBytes();
    if (bytes.isEmpty) {
      _log?.warn(subsystem, '$failedToSynthesize: no audio returned');
      throw TtsException(failedToSynthesize);
    }
    return bytes;
  }

  // ---------- 缓存与小工具 ----------

  void _cachePut(String key, Uint8List audio) {
    final existing = _cache[key];
    if (existing != null) _cacheBytes -= existing.length;
    _cache[key] = audio;
    _cacheOrder[key] = DateTime.now().millisecondsSinceEpoch;
    _cacheBytes += audio.length;
    // 超预算按最旧驱逐。
    final keys = _cacheOrder.keys.toList()
      ..sort((a, b) => (_cacheOrder[a] ?? 0).compareTo(_cacheOrder[b] ?? 0));
    var guard = 0;
    while (_cacheBytes > cacheMaxBytes && _cacheOrder.length > 1 && guard++ < 100) {
      final oldest = keys.removeAt(0);
      if (oldest == key) continue;
      final removed = _cache.remove(oldest);
      _cacheOrder.remove(oldest);
      if (removed != null) _cacheBytes -= removed.length;
    }
  }

  static String _cacheKey(String text, bool chinese, String? voice) =>
      '${voice ?? (chinese ? defaultChineseVoice : defaultEnglishVoice)}::$text';

  static String _guid() {
    final rng = Random.secure();
    final bytes = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      bytes[i] = rng.nextInt(256);
    }
    bytes[6] = (bytes[6] & 0x0F) | 0x40; // v4
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  }

  /// Edge TTS 的 `X-Timestamp`（公开客户端格式；精确形态属 D5）。
  static String _timestamp() {
    final now = DateTime.now().toUtc();
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final day = days[now.weekday - 1];
    final month = months[now.month - 1];
    final dd = now.day.toString().padLeft(2, '0');
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    return '$day $month $dd ${now.year} $hh:$mm:$ss GMT+0000 (Coordinated Universal Time)Z';
  }

  static String _escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll("'", '&apos;')
      .replaceAll('"', '&quot;');

  static int _indexOf(Uint8List haystack, List<int> needle) {
    if (needle.isEmpty || haystack.length < needle.length) return -1;
    outer:
    for (var i = 0; i <= haystack.length - needle.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  Directory? _tempDir;
  File? _lastTempFile;
  int _tempSeq = 0;

  /// 释放内置播放器并清理临时语音目录。
  Future<void> dispose() async {
    final player = _player;
    _player = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
    final dir = _tempDir;
    _tempDir = null;
    _lastTempFile = null;
    if (dir != null) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// 合成结果落临时文件（media_kit 播放入口），复用单目录并清理旧文件。
  Future<String> _tempFile(Uint8List audio) async {
    final dir = _tempDir ??=
        await Directory.systemTemp.createTemp('lexinema_tts');
    final file = File('${dir.path}/speech_${_tempSeq++}.mp3');
    await file.writeAsBytes(audio, flush: true);
    final prev = _lastTempFile;
    _lastTempFile = file;
    if (prev != null) {
      try {
        if (await prev.exists()) await prev.delete();
      } catch (_) {}
    }
    return file.path;
  }
}

/// TTS 错误（消息为契约文案）。
class TtsException implements Exception {
  const TtsException(this.message);

  final String message;

  @override
  String toString() => message;
}
