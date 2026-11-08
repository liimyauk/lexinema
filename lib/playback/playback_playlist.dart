import 'package:media_kit/media_kit.dart';

import '../models/app_settings.dart';
import '../models/queue_item.dart';

/// 播放模式 → mpv 播放列表行为（对应原版
/// `playback/playback_playlist.dart` + `models/playback_mode.dart`）。
///
/// 原版四种模式（文案取自 AOT 字符串池：`顺序播放`/`列表循环`/`单个循环`/`单个播放`，
/// 落键 `settings.player.playbackMode`，默认 `sequential`）：
///
/// | 模式 | wire（原版实测） | 队列前进 | mpv 列表模式 |
/// |---|---|---|---|
/// | 顺序播放 | `sequential` | 播完继续下一项，末尾停止 | `none` |
/// | 列表循环 | `repeatAll` | 播完回到第一项 | `loop` |
/// | 单个循环 | `repeatOne` | 当前项反复 | `single` |
/// | 单个播放 | `single` | 播完停止 | `none` + **列表里只放当前项** |
///
/// 「单个播放」不能靠 `PlaylistMode` 表达（`single` 是循环），
/// 所以打开媒体时要把播放列表裁成一项——这正是 [playlistIndices] 的职责。
PlaylistMode playlistModeFor(PlaybackMode mode) => switch (mode) {
      PlaybackMode.sequential => PlaylistMode.none,
      PlaybackMode.listLoop => PlaylistMode.loop,
      PlaybackMode.singleLoop => PlaylistMode.single,
      PlaybackMode.singleOnce => PlaylistMode.none,
    };

/// 交给 mpv 的队列索引列表（值为队列下标）。
List<int> playlistIndices({
  required int length,
  required int index,
  required PlaybackMode mode,
}) {
  if (length <= 0) return const <int>[];
  final current = index.clamp(0, length - 1);
  if (mode == PlaybackMode.singleOnce) return <int>[current];
  return <int>[for (var i = 0; i < length; i++) i];
}

/// 播放列表内的起始索引（「单个播放」只有一项，恒为 0）。
int playlistStartIndex({
  required int index,
  required PlaybackMode mode,
}) =>
    mode == PlaybackMode.singleOnce ? 0 : index;

/// mpv 播放列表里的第 [playlistIndex] 项 → 队列下标。
///
/// 播放器用 `stream.playlist` 的 `index` 同步 `AppState.queueIndex`；
/// 「单个播放」时两者不相等（列表只有 1 项），必须走这层映射。
int queueIndexFor({
  required List<int> queueIndices,
  required int playlistIndex,
  required int fallback,
}) {
  if (playlistIndex < 0 || playlistIndex >= queueIndices.length) {
    return fallback;
  }
  return queueIndices[playlistIndex];
}

/// 按播放模式构造交给 mpv 的 `Playlist`。
Playlist buildPlaybackPlaylist({
  required List<QueueItem> queue,
  required int index,
  required PlaybackMode mode,
}) {
  final indices = playlistIndices(
    length: queue.length,
    index: index,
    mode: mode,
  );
  return Playlist(
    [
      for (final i in indices)
        Media(
          queue[i].target.localPath ?? queue[i].target.url ?? '',
          httpHeaders: queue[i].target.headers,
        ),
    ],
    index: playlistStartIndex(index: index, mode: mode),
  );
}
