/// 视频尺寸回填 —— 对应原版 `services/video_size_backfill.dart`
/// （类名 `VideoSizeBackfill` / `versionsMissingVideoSize` /
/// `setVersionVideoSize` 取自 AOT 串池）。
///
/// 找 `media_versions` 里缺宽高的行 → 解析播放目标 → 探测 → 回填。
/// 契约错误文案（`contract/errors.txt` 逐字）：
/// * `Failed to resolve playback for the size probe sourceId=`
/// * `Failed to release the size probe source`
library;

import '../db/media_repository.dart';
import '../services/logging/app_log.dart';
import 'video_size_probe.dart';

/// 解析出的可探测目标（远端源经文件桥/直链，本地源即路径）。
class SizeProbeTarget {
  const SizeProbeTarget({required this.url, this.release});

  final String url;

  /// 用完释放（如桥上注册的读取器）；失败要落
  /// `Failed to release the size probe source`。
  final Future<void> Function()? release;
}

/// `sources` 行 id + `remote_key` → 可播放目标；解析不了返回 null。
typedef SizeProbeResolver =
    Future<SizeProbeTarget?> Function(int sourceId, String remoteKey);

class VideoSizeBackfill {
  VideoSizeBackfill({
    required this.media,
    required this.probe,
    required this.resolve,
  });

  final MediaRepository media;
  final VideoSizeProbe probe;
  final SizeProbeResolver resolve;

  /// 回填一批；返回回填成功的行数。
  Future<int> runOnce({int limit = 20}) async {
    var filled = 0;
    for (final version in media.versionsMissingVideoSize(limit: limit)) {
      final id = version.id;
      if (id == null) continue;
      SizeProbeTarget? target;
      try {
        target = await resolve(version.sourceId, version.remoteKey);
      } catch (_) {
        target = null;
      }
      if (target == null) {
        AppLog.w('lexinema.scrape',
            'Failed to resolve playback for the size probe sourceId=${version.sourceId}');
        continue;
      }
      try {
        final size = await probe.probe(target.url);
        if (size == null) continue;
        media.setVersionSize(id, width: size.width, height: size.height);
        filled++;
      } finally {
        if (target.release != null) {
          try {
            await target.release!();
          } catch (_) {
            AppLog.w('lexinema.scrape',
                'Failed to release the size probe source');
          }
        }
      }
    }
    return filled;
  }
}
