import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:lexinema/models/app_settings.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/playback/playback_playlist.dart';
import 'package:lexinema/sources/media_source.dart';

/// 播放模式的契约：`settings.player.playbackMode` 的四个 wire 值
/// （原版实测默认 `sequential`，文案 `顺序播放`/`列表循环`/`单个循环`/`单个播放`）
/// 必须映射到正确的 mpv 列表行为。
///
/// 关键点是「单个播放」：`PlaylistMode` 只有 none/single/loop 三种，
/// `single` 是**循环**，所以单个播放只能靠"列表里只放当前项"表达。
void main() {
  QueueItem item(String key) => QueueItem(
        key: key,
        title: key,
        target: StreamTarget(localPath: '/tmp/$key.mp4'),
      );

  group('playlistModeFor', () {
    test('顺序播放 → none（播完列表停止）', () {
      expect(playlistModeFor(PlaybackMode.sequential), PlaylistMode.none);
    });

    test('列表循环 → loop', () {
      expect(playlistModeFor(PlaybackMode.listLoop), PlaylistMode.loop);
    });

    test('单个循环 → single（mpv 只循环当前项）', () {
      expect(playlistModeFor(PlaybackMode.singleLoop), PlaylistMode.single);
    });

    test('单个播放 → none + 列表只有一项（loop 语义不能复用 single）', () {
      expect(playlistModeFor(PlaybackMode.singleOnce), PlaylistMode.none);
    });
  });

  group('playlistIndices', () {
    test('非单个播放：整条队列都在 mpv 列表里', () {
      for (final mode in [
        PlaybackMode.sequential,
        PlaybackMode.listLoop,
        PlaybackMode.singleLoop,
      ]) {
        expect(
          playlistIndices(length: 4, index: 2, mode: mode),
          [0, 1, 2, 3],
          reason: '$mode',
        );
      }
    });

    test('单个播放：只把当前项交给 mpv', () {
      expect(
        playlistIndices(length: 4, index: 2, mode: PlaybackMode.singleOnce),
        [2],
      );
    });

    test('越界/空队列兜底', () {
      expect(playlistIndices(length: 3, index: 99, mode: PlaybackMode.sequential),
          [0, 1, 2]);
      expect(playlistIndices(length: 3, index: 99, mode: PlaybackMode.singleOnce),
          [2]);
      expect(playlistIndices(length: 0, index: 0, mode: PlaybackMode.sequential),
          isEmpty);
      expect(playlistIndices(length: 2, index: -5, mode: PlaybackMode.singleOnce),
          [0]);
    });
  });

  test('playlistStartIndex：单个播放恒为 0，其余跟随队列下标', () {
    expect(playlistStartIndex(index: 2, mode: PlaybackMode.singleOnce), 0);
    expect(playlistStartIndex(index: 2, mode: PlaybackMode.sequential), 2);
  });

  group('queueIndexFor（列表下标 → 队列下标）', () {
    test('列表＝队列时是恒等映射', () {
      final indices = playlistIndices(
          length: 3, index: 0, mode: PlaybackMode.sequential);
      expect(queueIndexFor(queueIndices: indices, playlistIndex: 2, fallback: 0),
          2);
    });

    test('单个播放：列表下标 0 要映射回真实队列下标', () {
      final indices = playlistIndices(
          length: 5, index: 3, mode: PlaybackMode.singleOnce);
      expect(queueIndexFor(queueIndices: indices, playlistIndex: 0, fallback: 3),
          3);
    });

    test('越界回落 fallback', () {
      expect(queueIndexFor(queueIndices: const [2], playlistIndex: 1, fallback: 7),
          7);
      expect(queueIndexFor(queueIndices: const [], playlistIndex: 0, fallback: 7),
          7);
    });
  });

  group('buildPlaybackPlaylist', () {
    test('顺序播放：整条队列 + 起始下标', () {
      final queue = [item('a'), item('b'), item('c')];
      final playlist = buildPlaybackPlaylist(
          queue: queue, index: 1, mode: PlaybackMode.sequential);
      expect(playlist.medias.length, 3);
      expect(playlist.index, 1);
      expect(playlist.medias.map((m) => m.uri),
          ['/tmp/a.mp4', '/tmp/b.mp4', '/tmp/c.mp4']);
    });

    test('单个播放：只有当前项，起始下标 0', () {
      final queue = [item('a'), item('b'), item('c')];
      final playlist = buildPlaybackPlaylist(
          queue: queue, index: 2, mode: PlaybackMode.singleOnce);
      expect(playlist.medias.length, 1);
      expect(playlist.index, 0);
      expect(playlist.medias.single.uri, '/tmp/c.mp4');
    });

    test('远端条目用 URL 与授权头', () {
      final item = QueueItem(
        key: 'remote',
        title: 'remote',
        target: StreamTarget(
          url: 'http://127.0.0.1:1/lexinema_mpv_cache/abc',
          headers: const {'Authorization': 'Bearer t'},
        ),
      );
      final playlist = buildPlaybackPlaylist(
          queue: [item], index: 0, mode: PlaybackMode.sequential);
      expect(playlist.medias.single.uri, 'http://127.0.0.1:1/lexinema_mpv_cache/abc');
      expect(playlist.medias.single.httpHeaders, {'Authorization': 'Bearer t'});
    });
  });
}
