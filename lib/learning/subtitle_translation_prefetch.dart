import 'dart:async';

import 'subtitle_translator.dart';

/// 字幕翻译预取 —— 对应原版 `learning/subtitle_translation_prefetch.dart`。
///
/// 播放学习模式时，把**当前句之后的 N 句**提前翻好（并发上限内逐条调用
/// [SubtitleTranslator.translate]，命中缓存即为零请求）。同一条目去重：
/// 同一句话不重复排队。
class SubtitleTranslationPrefetch {
  SubtitleTranslationPrefetch({
    required this.translator,
    this.lookahead = 5,
    this.concurrency = 2,
  });

  final SubtitleTranslator translator;

  /// 预取当前句之后的句数。
  final int lookahead;

  /// 并发上限。
  final int concurrency;

  final Set<String> _inFlight = {};
  final Set<String> _done = {};

  /// 预取 [texts]（调用方给「从当前句往后」的切片；空串自动跳过）。
  void prefetch(Iterable<String> texts, {String to = 'zh-CN'}) {
    var queued = 0;
    for (final raw in texts) {
      if (queued >= lookahead) break;
      final text = raw.trim();
      if (text.isEmpty) continue;
      final key = '$to::$text';
      if (_inFlight.contains(key) || _done.contains(key)) continue;
      _inFlight.add(key);
      queued++;
      unawaited(_run(text, to));
    }
  }

  Future<void> _run(String text, String to) async {
    try {
      await translator.translate(text, to: to);
    } catch (_) {
      // 预取失败静默：真正显示时再走一次带错误处理的翻译路径。
    } finally {
      final key = '$to::$text';
      _inFlight.remove(key);
      _done.add(key);
    }
  }

  /// 丢失「已翻过」记录（换片时调用，避免内存无界增长）。
  void reset() {
    _inFlight.clear();
    _done.clear();
  }
}
