import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/ui/media_detail_screen.dart';
import 'package:lexinema/ui/person_detail_screen.dart';

/// 媒体详情页（P6 第二子阶段）：
/// * Series/Season 下钻（原有）：头部 + 按季分组 + 切季过滤 + 播放回调；
/// * Movie 详情：恢复播放/从头播放、收藏/已看切换、演职人员、更多类似；
/// * 人物页：参演条目网格与跳转。
void main() {
  const series = CatalogItem(
    id: 's9',
    title: '操控游戏',
    streamRef: '',
    type: 'Series',
    overview: '一部测试剧集。',
    year: 2026,
  );

  CatalogItem episode(String id, int season, int number,
          {bool played = false}) =>
      CatalogItem(
        id: id,
        title: '操控游戏 - S${season.toString().padLeft(2, '0')}'
            'E${number.toString().padLeft(2, '0')}',
        streamRef: 'http://srv/Videos/$id/stream',
        type: 'Episode',
        seasonNumber: season,
        episodeNumber: number,
        runTimeTicks: 2700000000,
        played: played,
      );

  Future<void> pump(WidgetTester tester,
      {CatalogItem item = series,
      List<CatalogItem> episodes = const [],
      CatalogItemDetail? detail,
      List<CatalogItem> similar = const [],
      Future<void> Function(CatalogItem, List<CatalogItem>)? onPlay,
      Future<void> Function(CatalogItem, bool)? onPlayMovie,
      Future<bool> Function(CatalogItem, bool)? onToggleFavorite,
      Future<bool> Function(CatalogItem, bool)? onTogglePlayed,
      void Function(BuildContext, CatalogPerson)? onOpenPerson}) async {
    await tester.pumpWidget(MaterialApp(
      home: MediaDetailScreen(
        sourceId: 'src',
        item: item,
        detailLoader: (_) async => detail,
        episodesLoader: (_) async => episodes,
        similarLoader: (_) async => similar,
        onPlayEpisode: onPlay ?? (_, __) async {},
        onPlayMovie: onPlayMovie ?? (_, __) async {},
        onToggleFavorite: onToggleFavorite ?? (_, __) async => true,
        onTogglePlayed: onTogglePlayed ?? (_, __) async => true,
        onOpenPerson: onOpenPerson ?? (_, __) {},
        coverBuilder: (_, __) => const ColoredBox(color: Colors.black),
      ),
    ));
    await tester.pumpAndSettle();
  }

  group('Series/Season 下钻（原有行为）', () {
    testWidgets('头部 + 按季分组 + 切季过滤', (tester) async {
      await pump(tester, episodes: [
        episode('e1', 1, 1),
        episode('e2', 1, 2, played: true),
        episode('e3', 2, 1),
      ]);

      expect(find.text('操控游戏'), findsWidgets);
      expect(find.text('一部测试剧集。'), findsOneWidget);
      expect(find.text('S01E01'), findsOneWidget);
      expect(find.text('S01E02'), findsOneWidget);
      expect(find.text('S02E01'), findsNothing);

      await tester.tap(find.text('第 2 季'));
      await tester.pumpAndSettle();
      expect(find.text('S02E01'), findsOneWidget);
      expect(find.text('S01E01'), findsNothing);
    });

    testWidgets('点击剧集回调带当前季列表（播放器按季排队）', (tester) async {
      CatalogItem? played;
      List<CatalogItem>? queue;
      await pump(
        tester,
        episodes: [episode('e1', 1, 1), episode('e2', 1, 2)],
        onPlay: (e, list) async {
          played = e;
          queue = list;
        },
      );

      await tester.tap(find.text('S01E02'));
      await tester.pumpAndSettle();
      expect(played?.id, 'e2');
      expect(queue?.map((e) => e.id), ['e1', 'e2']);
    });

    testWidgets('主窗口 720×520 下无布局溢出', (tester) async {
      tester.view.physicalSize = const Size(720, 520);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pump(tester, episodes: [episode('e1', 1, 1)]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('没有剧集时给空态', (tester) async {
      await pump(tester, episodes: const []);
      expect(find.text('这部剧集还没有可播放的剧集。'), findsOneWidget);
    });

    testWidgets('含特别篇（第 0 季）时默认展示第 1 季，特别篇排末尾且剧集按集号排序',
        (tester) async {
      CatalogItem? played;
      List<CatalogItem>? queue;
      await pump(
        tester,
        episodes: [
          episode('e0', 0, 1),
          episode('e10', 1, 10),
          episode('e2', 1, 2),
          episode('e1', 1, 1),
        ],
        onPlay: (e, list) async {
          played = e;
          queue = list;
        },
      );

      // 默认选中第 1 季，而非第 0 季；特别篇标签展示为「特别篇」。
      expect(find.text('S01E01'), findsOneWidget);
      expect(find.text('S00E01'), findsNothing);
      expect(find.text('特别篇'), findsOneWidget);

      // 点击剧集时队列按集号严格递增（E01 -> E02 -> E10）。
      await tester.tap(find.text('S01E02'));
      await tester.pumpAndSettle();
      expect(played?.id, 'e2');
      expect(queue?.map((e) => e.id), ['e1', 'e2', 'e10']);

      // 切到特别篇可正常看到 S00E01。
      await tester.tap(find.text('特别篇'));
      await tester.pumpAndSettle();
      expect(find.text('S00E01'), findsOneWidget);
    });
  });

  group('Movie 详情（新）', () {
    const movie = CatalogItem(
      id: 'm1',
      title: '731',
      streamRef: 'http://srv/Videos/m1/stream',
      type: 'Movie',
      overview: '一部电影。',
      year: 2025,
      runTimeTicks: 72000000000,
      positionTicks: 6000000000, // 已看 10 分钟 → 有续播进度
    );

    final movieDetail = CatalogItemDetail(
      item: movie,
      people: const [
        CatalogPerson(id: 'p1', name: '赵林山', type: 'Director'),
        CatalogPerson(
            id: 'p2', name: '姜武', type: 'Actor', role: 'Wang Yongzhang'),
      ],
      genres: const ['剧情', '战争'],
      communityRating: 4.2,
      officialRating: 'NR',
    );

    testWidgets('分区齐备：元信息/简介/演员/更多类似', (tester) async {
      await pump(
        tester,
        item: movie,
        detail: movieDetail,
        similar: const [
          CatalogItem(id: 'm2', title: '好东西', streamRef: '', type: 'Movie'),
        ],
      );

      expect(find.text('简介'), findsOneWidget);
      expect(find.text('演员'), findsOneWidget);
      expect(find.text('更多类似'), findsOneWidget);
      expect(find.text('一部电影。'), findsOneWidget);
      // 元信息行：年份 · 评分 · 分级 · 类型。
      expect(find.textContaining('2025'), findsOneWidget);
      expect(find.textContaining('4.2'), findsOneWidget);
      expect(find.textContaining('剧情 / 战争'), findsOneWidget);
      // 演员分区：人物与角色。
      expect(find.text('赵林山'), findsOneWidget);
      expect(find.text('导演'), findsWidgets);
      expect(find.text('姜武'), findsOneWidget);
      expect(find.text('Wang Yongzhang'), findsOneWidget);
      // 相似推荐卡片。
      expect(find.text('好东西'), findsOneWidget);
    });

    testWidgets('有进度时主按钮为「恢复播放」，并给「从头播放」', (tester) async {
      await pump(tester, item: movie, detail: movieDetail);
      expect(find.text('恢复播放'), findsOneWidget);
      expect(find.text('从头播放'), findsOneWidget);
    });

    testWidgets('无进度时只有「播放」', (tester) async {
      const fresh = CatalogItem(
        id: 'm1',
        title: '731',
        streamRef: 'http://srv/Videos/m1/stream',
        type: 'Movie',
      );
      await pump(tester, item: fresh);
      expect(find.text('播放'), findsOneWidget);
      expect(find.text('恢复播放'), findsNothing);
      expect(find.text('从头播放'), findsNothing);
    });

    testWidgets('恢复播放 / 从头播放 的回调参数', (tester) async {
      final calls = <(String, bool)>[];
      await pump(
        tester,
        item: movie,
        detail: movieDetail,
        onPlayMovie: (m, resume) async => calls.add(('play', resume)),
      );

      await tester.tap(find.text('恢复播放'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从头播放'));
      await tester.pumpAndSettle();
      expect(calls, [('play', true), ('play', false)]);
    });

    testWidgets('收藏/已看切换走回调并更新角标状态', (tester) async {
      final favCalls = <bool>[];
      final playedCalls = <bool>[];
      await pump(
        tester,
        item: movie,
        detail: movieDetail,
        onToggleFavorite: (_, favorite) async {
          favCalls.add(favorite);
          return true;
        },
        onTogglePlayed: (_, played) async {
          playedCalls.add(played);
          return true;
        },
      );

      expect(find.byIcon(Icons.favorite_border), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);

      await tester.tap(find.byIcon(Icons.favorite_border));
      await tester.pumpAndSettle();
      expect(favCalls, [true]);
      expect(find.byIcon(Icons.favorite), findsOneWidget);

      await tester.tap(find.byIcon(Icons.check_circle_outline));
      await tester.pumpAndSettle();
      expect(playedCalls, [true]);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
    });

    testWidgets('点头像进人物页（onOpenPerson）', (tester) async {
      CatalogPerson? opened;
      await pump(
        tester,
        item: movie,
        detail: movieDetail,
        onOpenPerson: (_, person) => opened = person,
      );
      await tester.tap(find.text('姜武'));
      await tester.pumpAndSettle();
      expect(opened?.id, 'p2');
    });

    testWidgets('720×520 无布局溢出（含全部分区）', (tester) async {
      tester.view.physicalSize = const Size(720, 520);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pump(
        tester,
        item: movie,
        detail: movieDetail,
        similar: const [
          CatalogItem(id: 'm2', title: '好东西', streamRef: '', type: 'Movie'),
        ],
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('人物详情页（PersonDetailScreen）', () {
    const person = CatalogPerson(
      id: 'p2',
      name: '姜武',
      type: 'Actor',
      role: 'Wang Yongzhang',
    );

    Future<void> pumpPerson(WidgetTester tester,
        {List<CatalogItem> items = const [],
        void Function(CatalogItem)? onOpenItem}) async {
      await tester.pumpWidget(MaterialApp(
        home: PersonDetailScreen(
          sourceId: 'src',
          person: person,
          itemsLoader: (_) async => items,
          onOpenItem: onOpenItem == null ? null : (_, i) => onOpenItem(i),
          coverBuilder: (_, __) => const ColoredBox(color: Colors.black),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('头部（姓名 + 角色）与参演网格', (tester) async {
      await pumpPerson(tester, items: const [
        CatalogItem(id: 'm1', title: '731', streamRef: '', type: 'Movie'),
        CatalogItem(id: 's9', title: '操控游戏', streamRef: '', type: 'Series'),
      ]);
      expect(find.text('姜武'), findsWidgets);
      expect(find.text('Wang Yongzhang'), findsOneWidget);
      expect(find.text('731'), findsOneWidget);
      expect(find.text('操控游戏'), findsOneWidget);
    });

    testWidgets('点条目回调（进媒体详情页）', (tester) async {
      CatalogItem? opened;
      await pumpPerson(
        tester,
        items: const [
          CatalogItem(id: 'm1', title: '731', streamRef: '', type: 'Movie'),
        ],
        onOpenItem: (i) => opened = i,
      );
      await tester.tap(find.text('731'));
      await tester.pumpAndSettle();
      expect(opened?.id, 'm1');
    });

    testWidgets('空态用契约文案「这里没有可播放的条目。」', (tester) async {
      await pumpPerson(tester);
      expect(find.text('这里没有可播放的条目。'), findsOneWidget);
    });
  });
}
