/// Trickplay 缩略图发现 —— 对应原版 `playback/trickplay_preview.dart` +
/// `sources/trickplay.dart`（AOT 证据：`attachTrickplay`、`getTrickplay`、
/// `_loadTrickplay`/`_loadBif`、路径片段 `/Trickplay/` 与 `/index.bif`、
/// `Failed to load trickplay images`）。
///
/// 原版把刮削产生的缩略图时间轴放在媒体旁边的 `Trickplay/` 目录
/// （`index.bif` + 帧文件）；本地手动场景还有与视频同名的 `<stem>.bif`。
/// 两处布局都找，命中即 BIF 悬停预览（`playback_preview.dart` 一级来源）。
library;

import 'dart:io';

import '../services/logging/app_log.dart';
import 'bif_file.dart';

/// 坏 BIF 的契约文案（1.1.1 真机日志逐字）。
const String malformedBifMessage = 'Trickplay BIF file is malformed';

class TrickplayPreview {
  TrickplayPreview._(this.bif, this.source);

  final BifFile bif;

  /// 命中的 BIF 文件路径。
  final String source;

  /// 按原版两处布局寻找并解析 BIF；没有/解析失败返回 null（不影响播放）。
  static Future<TrickplayPreview?> find(String mediaPath) async {
    final stem = mediaPath.contains('.')
        ? mediaPath.substring(0, mediaPath.lastIndexOf('.'))
        : mediaPath;
    final candidates = <String>[
      '$stem.bif',
      '${_dirOf(mediaPath)}/Trickplay/index.bif',
    ];
    var malformed = false;
    for (final path in candidates) {
      try {
        final f = File(path);
        if (!await f.exists()) continue;
        final bif = BifFile.parse(await f.readAsBytes());
        if (bif.entries.isNotEmpty) {
          return TrickplayPreview._(bif, path);
        }
        malformed = true;
      } catch (_) {
        malformed = true;
      }
    }
    // 原版逐字取证（1.1.1 真机日志）：
    // `WARN  [lexinema.playback.preview] Trickplay BIF file is malformed`
    // 文件在但解析不出来时才落这行（路径根本没有＝服务器没生成，静默）。
    if (malformed) {
      AppLog.w('lexinema.playback.preview', malformedBifMessage);
    }
    return null;
  }

  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i <= 0 ? '.' : path.substring(0, i);
  }
}
