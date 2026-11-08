import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/ui/favorites_screen.dart';

/// P12 · 收藏页筛选（原版展开态 tab：全部/电影/节目/剧集/文件）。
///
/// 分类规则：`entryKind`（movie/series/episode）+ `sourceType`
/// （文件型源 → 文件；服务器型 → 电影/节目/剧集）。
QueueItem item({String? kind, String? sourceType, String key = 'db:1'}) =>
    QueueItem(
      key: key,
      title: 't',
      target: const StreamTarget(),
      entryKind: kind,
      sourceType: sourceType,
    );

void main() {
  test('电影：服务器/刮削电影；本地电影只进「文件」', () {
    final server = item(kind: 'movie', sourceType: 'emby');
    final local = item(kind: 'movie', sourceType: 'local');
    expect(favoriteMatches(FavoriteTab.movies, server), isTrue);
    expect(favoriteMatches(FavoriteTab.files, server), isFalse);
    expect(favoriteMatches(FavoriteTab.movies, local), isFalse);
    expect(favoriteMatches(FavoriteTab.files, local), isTrue);
  });

  test('节目 / 剧集 / 文件 分类', () {
    final show = item(kind: 'series', key: 'dbseries:1');
    final episode = item(kind: 'episode', sourceType: 'jellyfin');
    final smbMovie = item(kind: 'movie', sourceType: 'smb');
    expect(favoriteMatches(FavoriteTab.shows, show), isTrue);
    expect(favoriteMatches(FavoriteTab.episodes, episode), isTrue);
    expect(favoriteMatches(FavoriteTab.files, smbMovie), isTrue);
    expect(favoriteMatches(FavoriteTab.movies, smbMovie), isFalse);
  });

  test('全部：任何条目都命中；无元数据条目不会误入具体分类', () {
    final unknown = QueueItem(
        key: 'x', title: 'x', target: const StreamTarget());
    expect(favoriteMatches(FavoriteTab.all, unknown), isTrue);
    expect(favoriteMatches(FavoriteTab.movies, unknown), isFalse);
    expect(favoriteMatches(FavoriteTab.shows, unknown), isFalse);
    expect(favoriteMatches(FavoriteTab.episodes, unknown), isFalse);
    expect(favoriteMatches(FavoriteTab.files, unknown), isFalse);
  });

  test('tab 标签顺序与文案（与原版一致）', () {
    expect(favoriteTabLabels(), ['全部', '电影', '节目', '剧集', '文件']);
  });
}
