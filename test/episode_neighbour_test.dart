import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/playback/episode_neighbour.dart';
import 'package:lexinema/sources/media_source.dart';

/// 播放器「上一集 / 下一集」（原版桌面键 `player_previous_episode` /
/// `player_next_episode`，1.1.1 起存在）。
///
/// 判定口径：同 `seriesId` 内按 `episodeNumber ± 1` 找；缺剧集信息退化为队列相邻。
QueueItem item({
  required String key,
  String? seriesId,
  int? episode,
  String? title,
}) =>
    QueueItem(
      key: key,
      title: title ?? key,
      target: StreamTarget(url: 'http://srv/$key'),
      seriesId: seriesId,
      episodeNumber: episode,
    );

void main() {
  group('同剧集按集号相邻', () {
    final queue = <QueueItem>[
      item(key: 'e1', seriesId: 's1', episode: 1),
      item(key: 'e2', seriesId: 's1', episode: 2),
      item(key: 'e3', seriesId: 's1', episode: 3),
    ];

    test('中间集：前后都有', () {
      expect(previousEpisodeIndex(queue, 1), 0);
      expect(nextEpisodeIndex(queue, 1), 2);
    });

    test('首集没有上一集，末集没有下一集', () {
      expect(previousEpisodeIndex(queue, 0), isNull);
      expect(nextEpisodeIndex(queue, 0), 1);
      expect(previousEpisodeIndex(queue, 2), 1);
      expect(nextEpisodeIndex(queue, 2), isNull);
    });

    test('队列顺序与集号顺序不一致时按集号找（不是按位置 ±1）', () {
      final shuffled = <QueueItem>[
        item(key: 'e3', seriesId: 's1', episode: 3),
        item(key: 'e1', seriesId: 's1', episode: 1),
        item(key: 'e2', seriesId: 's1', episode: 2),
      ];
      // 当前是第 1 集（下标 1），下一集应落在下标 2 的第 2 集。
      expect(nextEpisodeIndex(shuffled, 1), 2);
      // 上一集不存在（第 0 集不在队列里）。
      expect(previousEpisodeIndex(shuffled, 1), isNull);
    });

    test('跳过队内缺席的集号：第 1 集与第 3 集之间没有第 2 集', () {
      final gaps = <QueueItem>[
        item(key: 'e1', seriesId: 's1', episode: 1),
        item(key: 'e3', seriesId: 's1', episode: 3),
      ];
      expect(nextEpisodeIndex(gaps, 0), isNull);
      expect(previousEpisodeIndex(gaps, 1), isNull);
    });

    test('不跨剧集：另一部剧的同集号不算相邻', () {
      final mixed = <QueueItem>[
        item(key: 'a1', seriesId: 'sA', episode: 1),
        item(key: 'b1', seriesId: 'sB', episode: 1),
        item(key: 'a2', seriesId: 'sA', episode: 2),
      ];
      expect(nextEpisodeIndex(mixed, 0), 2);
      // sB 的第 1 集没有同剧邻居。
      expect(nextEpisodeIndex(mixed, 1), isNull);
      expect(previousEpisodeIndex(mixed, 1), isNull);
    });
  });

  group('缺剧集信息时退化为队列相邻', () {
    final files = <QueueItem>[
      item(key: 'f1'),
      item(key: 'f2'),
      item(key: 'f3'),
    ];

    test('首/中/末项', () {
      expect(previousEpisodeIndex(files, 0), isNull);
      expect(nextEpisodeIndex(files, 0), 1);
      expect(previousEpisodeIndex(files, 1), 0);
      expect(nextEpisodeIndex(files, 1), 2);
      expect(nextEpisodeIndex(files, 2), isNull);
    });

    test('空 seriesId 字符串等同缺失', () {
      final blank = <QueueItem>[
        item(key: 'x1', seriesId: '', episode: 1),
        item(key: 'x2', seriesId: '', episode: 2),
      ];
      // seriesId 为空 → 退化路径，按位置相邻。
      expect(nextEpisodeIndex(blank, 0), 1);
    });
  });

  group('边界', () {
    test('空队列 / 越界下标 / delta=0 全部 null', () {
      expect(previousEpisodeIndex(const <QueueItem>[], 0), isNull);
      expect(nextEpisodeIndex(const <QueueItem>[], 0), isNull);
      final queue = <QueueItem>[item(key: 'only')];
      expect(episodeNeighbourIndex(queue, -1, 1), isNull);
      expect(episodeNeighbourIndex(queue, 5, 1), isNull);
      expect(episodeNeighbourIndex(queue, 0, 0), isNull);
    });

    test('单条目队列两头都没有', () {
      final one = <QueueItem>[item(key: 'solo', seriesId: 's', episode: 1)];
      expect(previousEpisodeIndex(one, 0), isNull);
      expect(nextEpisodeIndex(one, 0), isNull);
    });
  });
}
