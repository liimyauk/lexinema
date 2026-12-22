import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/learning_cache_repository.dart';
import 'package:lexinema/learning/vocab_store.dart';
import 'package:lexinema/models/home_layout_config.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/services/settings_store.dart';
import 'package:lexinema/sources/jellyfin/jellyfin_api_gateway.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/ui/home_aggregator.dart';
import 'package:lexinema/ui/vocab_screen.dart';
import 'package:lexinema/ui/widgets/catalog_card.dart';
import 'package:lexinema/ui/widgets/home_components.dart';
import 'package:lexinema/ui/widgets/infuse_widgets.dart';
import 'package:provider/provider.dart';

void main() {
  group('HomeLayoutConfig', () {
    test('默认值与 JSON 编解码往返一致', () {
      const cfg = HomeLayoutConfig.defaults;
      expect(cfg.heroSource, HomeHeroSource.featured);
      expect(cfg.libraryStyle, HomeLibraryStyle.chips);
      expect(cfg.density, HomeCardDensity.standard);
      expect(cfg.mergeUpNext, isTrue);
      expect(cfg.groupLatestByLibrary, isTrue);
      expect(cfg.visibleSections, HomeSectionId.values);

      final custom = cfg.copyWith(
        heroSource: HomeHeroSource.upNext,
        libraryStyle: HomeLibraryStyle.cards,
        density: HomeCardDensity.comfortable,
        mergeUpNext: false,
        groupLatestByLibrary: false,
        sectionOrder: const [
          HomeSectionId.upNext,
          HomeSectionId.libraries,
          HomeSectionId.favorites,
        ],
        hiddenSections: const {HomeSectionId.learning},
      );
      final decoded = HomeLayoutConfig.decode(custom.encode());
      expect(decoded.heroSource, HomeHeroSource.upNext);
      expect(decoded.libraryStyle, HomeLibraryStyle.cards);
      expect(decoded.density, HomeCardDensity.comfortable);
      expect(decoded.mergeUpNext, isFalse);
      expect(decoded.groupLatestByLibrary, isFalse);
      // 缺失的模块自动补齐，无重复
      expect(decoded.normalizedOrder.length, HomeSectionId.values.length);
      expect(decoded.normalizedOrder.take(3).toList(), const [
        HomeSectionId.upNext,
        HomeSectionId.libraries,
        HomeSectionId.favorites,
      ]);
      expect(decoded.isSectionVisible(HomeSectionId.learning), isFalse);
    });

    test('损坏 JSON 或重复模块安全回退并去重', () {
      expect(HomeLayoutConfig.decode('{bad json'), HomeLayoutConfig.defaults);
      expect(HomeLayoutConfig.decode('[]'), HomeLayoutConfig.defaults);
      final decoded = HomeLayoutConfig.decode(jsonEncode({
        'sectionOrder': ['latest', 'latest', 'unknown', 'upNext'],
        'hiddenSections': ['learning', 'unknown'],
      }));
      expect(decoded.normalizedOrder.first, HomeSectionId.latest);
      expect(decoded.normalizedOrder[1], HomeSectionId.upNext);
      expect(decoded.normalizedOrder.length, HomeSectionId.values.length);
      expect(decoded.hiddenSections, const {HomeSectionId.learning});
      expect(
        decoded.normalizedOrder,
        containsAll([
          HomeSectionId.becauseYouWatched,
          HomeSectionId.topRatedUnwatched,
        ]),
      );
    });
  });

  group('SettingsStore 首页偏好与契约守卫', () {
    test('homeLayout / homeScope 持久化并与 showServerCarousel 双向同步', () async {
      final store = SettingsStore(MemoryPrefs());
      await store.load();

      expect(SettingsStore.keys.length, 57);
      expect(store.homeScope, 'all');
      expect(store.homeLayout, HomeLayoutConfig.defaults);

      await store.setHomeScope('srv-1');
      expect(store.homeScope, 'srv-1');

      final offCfg = HomeLayoutConfig.defaults.copyWith(
        heroSource: HomeHeroSource.off,
        libraryStyle: HomeLibraryStyle.cards,
      );
      await store.setHomeLayout(offCfg);
      expect(store.showServerCarousel, isFalse);
      expect(store.homeLayout.heroSource, HomeHeroSource.off);
      expect(store.homeLayout.libraryStyle, HomeLibraryStyle.cards);

      // 从设置页重新开启轮播 → homeLayout 自动切回 featured
      await store.setShowServerCarousel(true);
      expect(store.homeLayout.heroSource, HomeHeroSource.featured);

      // 从设置页关闭轮播 → homeLayout 自动同步为 off
      await store.setShowServerCarousel(false);
      expect(store.homeLayout.heroSource, HomeHeroSource.off);
    });
  });

  group('JellyfinApiGateway 新增字段解析', () {
    test('itemFromJson 解析 UnplayedItemCount 与 LastPlayedDate', () {
      final d = JellyfinApiGateway.itemFromJson({
        'Id': 's1',
        'Name': 'Severance',
        'Type': 'Series',
        'UserData': {
          'Played': false,
          'IsFavorite': true,
          'UnplayedItemCount': 12,
          'LastPlayedDate': '2026-12-20T10:30:00Z',
        },
      });
      expect(d.unplayedItemCount, 12);
      expect(d.lastPlayedDate, '2026-12-20T10:30:00Z');
      expect(d.favorite, isTrue);
    });

    test('views() 解析 ChildCount', () async {
      final client = MockClient((req) async {
        expect(req.url.path, '/Users/u1/Views');
        return http.Response(
          jsonEncode({
            'Items': [
              {
                'Id': 'v1',
                'Name': '电影',
                'CollectionType': 'movies',
                'ChildCount': 248,
                'ImageTags': {'Primary': 'img1'},
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final gw = JellyfinApiGateway(
        baseUrl: 'http://emby.test',
        sourceId: 'srv1',
        client: client,
      )..session = const JellyfinSession(
          accessToken: 'tok',
          userId: 'u1',
          userName: 'demo',
          isAdministrator: false,
        );

      final views = await gw.views();
      expect(views, hasLength(1));
      expect(views.first.childCount, 248);
    });
  });

  group('Home Aggregator 纯函数逻辑', () {
    ScopedCatalogItem scoped(String src, String id,
        {String type = 'Episode',
        String? seriesId,
        String? lastPlayed,
        String? backdropUrl,
        String? title}) {
      return ScopedCatalogItem(
        sourceId: src,
        sourceName: 'Srv $src',
        sourceKind: SourceKind.emby,
        item: CatalogItem(
          id: id,
          title: title ?? 'Item $id',
          streamRef: 'http://srv/$id',
          type: type,
          seriesId: seriesId,
          lastPlayedDate: lastPlayed,
          backdropUrl: backdropUrl,
        ),
      );
    }

    test('mergeUpNextItems 按最近播放排序并跨源/本地去重', () {
      final resume = [
        scoped('s1', 'ep1',
            seriesId: 'show1', lastPlayed: '2026-12-10T00:00:00Z'),
        scoped('s2', 'ep2',
            seriesId: 'show2', lastPlayed: '2026-12-20T00:00:00Z'),
      ];
      final nextUp = [
        // 同源同剧集 → 应被去重
        scoped('s1', 'ep1-next', seriesId: 'show1'),
        // 不同源同剧集 ID → 应保留
        scoped('s2', 'ep3-next', seriesId: 'show1'),
        // 同源同 ID → 应被去重
        scoped('s2', 'ep2', seriesId: 'show2'),
      ];
      final local = [
        // 与远端 s1:ep1 同来源同条目 → 应被去重
        QueueItem(
          key: 'db:1',
          title: 'Dup Remote',
          target: const StreamTarget(),
          sourceId: 's1',
          remoteItemId: 'ep1',
        ),
        QueueItem(
          key: 'db:2',
          title: 'Local Movie',
          target: const StreamTarget(localPath: '/tmp/a.mp4'),
        ),
      ];

      final merged = mergeUpNextItems(
        remoteResume: resume,
        remoteNextUp: nextUp,
        localWatching: local,
        showSourceBadge: true,
      );

      expect(merged.map((e) => e.id).toList(), [
        'r:s2:ep2',
        'r:s1:ep1',
        'l:db:2',
        'r:s2:ep3-next',
      ]);
      expect(merged.first.isNextUp, isFalse);
      expect(merged.last.isNextUp, isTrue);
      expect(merged.first.sourceBadge, 'Srv s2');
    });

    test('buildHeroPool 支持 off / featured 交替与横图优先 / upNext / random', () {
      final latest = [
        scoped('s1', 'm1', type: 'Movie'), // 无横图
        scoped('s1', 'm2',
            type: 'Movie', backdropUrl: 'http://img/m2.jpg'), // 有横图
        scoped('s1', 't1',
            type: 'Series', backdropUrl: 'http://img/t1.jpg'),
      ];
      final resume = [scoped('s1', 'r1', type: 'Movie')];
      final random = [scoped('s1', 'rand1', type: 'Movie')];

      expect(
        buildHeroPool(
          mode: HomeHeroSource.off,
          latest: latest,
          resume: resume,
          nextUp: const [],
          randomPicks: random,
          localResume: const [],
          localRecent: const [],
        ),
        isEmpty,
      );

      final featured = buildHeroPool(
        mode: HomeHeroSource.featured,
        latest: latest,
        resume: resume,
        nextUp: const [],
        randomPicks: random,
        localResume: const [],
        localRecent: const [],
      );
      expect(featured.first.remote?.item.id, 'm2');
      expect(featured[1].remote?.item.id, 't1');

      final upNext = buildHeroPool(
        mode: HomeHeroSource.upNext,
        latest: latest,
        resume: resume,
        nextUp: const [],
        randomPicks: random,
        localResume: const [],
        localRecent: const [],
      );
      expect(upNext.first.remote?.item.id, 'r1');

      final rand = buildHeroPool(
        mode: HomeHeroSource.random,
        latest: latest,
        resume: resume,
        nextUp: const [],
        randomPicks: random,
        localResume: const [],
        localRecent: const [],
      );
      expect(rand.first.remote?.item.id, 'rand1');
    });

    test('collectSimilarSeeds 按优先级收集、归并单集到剧集并去重', () {
      ScopedCatalogItem item(
        String src,
        String id, {
        String type = 'Movie',
        String title = '',
        String? seriesId,
        String? seriesName,
        String? lastPlayed,
      }) =>
          ScopedCatalogItem(
            sourceId: src,
            sourceName: 'Srv $src',
            sourceKind: SourceKind.emby,
            item: CatalogItem(
              id: id,
              title: title.isEmpty ? id : title,
              streamRef: 'http://srv/$id',
              type: type,
              seriesId: seriesId,
              seriesName: seriesName,
              lastPlayedDate: lastPlayed,
            ),
          );

      final seeds = collectSimilarSeeds(
        recentlyPlayed: [
          item('s1', 'm-old', lastPlayed: '2026-12-01T00:00:00Z'),
          item('s1', 'm-new', lastPlayed: '2026-12-15T00:00:00Z'),
          // 非 Movie/Series 应忽略
          item('s1', 'ep-ignored', type: 'Episode'),
        ],
        resume: [
          // 与 recentlyPlayed 同 ID 应去重
          item('s1', 'm-new'),
          // 单集归并至所属剧集
          item(
            's2',
            'ep-1',
            type: 'Episode',
            seriesId: 'show-a',
            seriesName: 'Severance',
          ),
        ],
        favorites: [
          item('s1', 'fav-1', type: 'Series', title: 'Andor'),
          item('s2', 'show-a', type: 'Series', title: 'Severance'),
        ],
      );

      expect(seeds.map((e) => e.uniqueKey).toList(), [
        's1:m-new',
        's1:m-old',
        's2:show-a',
        's1:fav-1',
      ]);
      expect(seeds[2].title, 'Severance');
    });

    test('sortTopRatedItems 按评分降序且无评分排在最后', () {
      ScopedCatalogItem rated(String id, double? rating) => ScopedCatalogItem(
            sourceId: 's1',
            sourceName: 'Emby',
            sourceKind: SourceKind.emby,
            item: CatalogItem(
              id: id,
              title: id,
              streamRef: '',
              communityRating: rating,
            ),
          );

      final sorted = sortTopRatedItems([
        rated('none-1', null),
        rated('low', 7.2),
        rated('high-1', 9.1),
        rated('zero', 0),
        rated('high-2', 9.1),
        rated('mid', 8.4),
      ]);
      expect(sorted.map((e) => e.item.id).toList(), [
        'high-1',
        'high-2',
        'mid',
        'low',
        'none-1',
        'zero',
      ]);
    });
  });

  group('首页新组件 Widget 测试', () {
    testWidgets('InfuseHeroBanner 展示来源标签、规格徽章、收藏切换并支持 Crossfade 切换',
        (tester) async {
      var favToggled = false;
      int? changedTo;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1000,
            height: 460,
            child: InfuseHeroBanner(
              autoPlayInterval: null,
              onSlideChanged: (i) => changedTo = i,
              slides: [
                InfuseHeroSlide(
                  title: 'Blade Runner 2049',
                  sourceLabel: 'Emby NAS',
                  qualityBadge: '4K',
                  isFavorite: true,
                  onPlay: () {},
                  onToggleFavorite: () => favToggled = true,
                ),
                InfuseHeroSlide(
                  title: 'Arrival',
                  onPlay: () {},
                ),
              ],
            ),
          ),
        ),
      ));

      expect(find.text('Emby NAS'), findsOneWidget);
      expect(find.text('4K'), findsOneWidget);
      expect(find.text('Blade Runner 2049'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.favorite_rounded));
      expect(favToggled, isTrue);

      // 点击指示点切换到第二张
      await tester.tap(find.byType(GestureDetector).last);
      await tester.pumpAndSettle();
      expect(changedTo, 1);
      expect(find.text('Arrival'), findsOneWidget);
    });

    testWidgets('CatalogCard 渲染未看集数角标（含 99+）、来源标签与评分', (tester) async {
      const series = CatalogItem(
        id: 's1',
        title: 'Test Show',
        streamRef: '',
        type: 'Series',
        year: 2024,
        communityRating: 8.7,
        unplayedItemCount: 120,
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 140,
            height: 240,
            child: CatalogCard(
              item: series,
              sourceBadge: 'NAS',
              onOpen: () {},
              onToggleFavorite: () {},
              onTogglePlayed: () {},
            ),
          ),
        ),
      ));

      expect(find.text('99+'), findsOneWidget);
      expect(find.text('NAS'), findsOneWidget);
      expect(find.text('2024'), findsOneWidget);
      expect(find.text('8.7'), findsOneWidget);
    });

    testWidgets('HomeLibrariesBar 支持紧凑胶囊与封面大卡两种形态', (tester) async {
      HomeLibraryEntry? tapped;
      const entries = [
        HomeLibraryEntry(
          sourceId: 'srv1',
          sourceName: 'Emby',
          sourceKind: SourceKind.emby,
          view: CatalogView(
            id: 'v1',
            name: '电影',
            collectionType: 'movies',
            childCount: 88,
          ),
        ),
      ];

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HomeLibrariesBar(
            entries: entries,
            style: HomeLibraryStyle.chips,
            onTapLibrary: (e) => tapped = e,
          ),
        ),
      ));
      expect(find.text('电影'), findsOneWidget);
      expect(find.text('88'), findsOneWidget);
      await tester.tap(find.text('电影'));
      expect(tapped?.view.id, 'v1');

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HomeLibrariesBar(
            entries: entries,
            style: HomeLibraryStyle.cards,
            onTapLibrary: (e) => tapped = e,
          ),
        ),
      ));
      expect(find.text('我的媒体'), findsOneWidget);
      expect(find.text('电影'), findsOneWidget);
    });

    testWidgets('HomeLayoutDialog 可切换布局选项并返回更新结果', (tester) async {
      HomeLayoutDialogResult? result;

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<HomeLayoutDialogResult>(
                  context: context,
                  builder: (_) => const HomeLayoutDialog(
                    initialLayout: HomeLayoutConfig.defaults,
                    libraryGroups: [
                      HomeServerLibraryGroup(
                        sourceId: 'srv1',
                        sourceName: 'Emby NAS',
                        views: [
                          CatalogView(id: 'v1', name: '电影', childCount: 42),
                        ],
                        prefs: ServerLibraryPrefs(),
                      ),
                    ],
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('封面大卡'));
      await tester.tap(find.text('宽松'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.layout.libraryStyle, HomeLibraryStyle.cards);
      expect(result!.layout.density, HomeCardDensity.comfortable);
    });

    testWidgets('VocabScreen(showBackButton: true) 显示返回按钮并可 pop 返回',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('lexinema_vocab_test_');
      final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
      final vocab = VocabStore(LearningCacheRepository(db))..load();
      addTearDown(() {
        db.close();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      await tester.pumpWidget(ChangeNotifierProvider<VocabStore>.value(
        value: vocab,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(
                      body: VocabScreen(collapsed: true, showBackButton: true),
                    ),
                  ),
                ),
                child: const Text('OpenVocab'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('OpenVocab'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.text('OpenVocab'), findsOneWidget);
    });

    testWidgets('InfuseHeroBanner 在 resetToken 变更时回到第 0 张且收藏切换保持当前页',
        (tester) async {
      Widget buildBanner({
        required Object resetToken,
        required bool secondFav,
      }) =>
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 1000,
                height: 460,
                child: InfuseHeroBanner(
                  autoPlayInterval: null,
                  resetToken: resetToken,
                  slides: [
                    InfuseHeroSlide(title: 'First Slide', onPlay: () {}),
                    InfuseHeroSlide(
                      title: 'Second Slide',
                      isFavorite: secondFav,
                      onPlay: () {},
                      onToggleFavorite: () {},
                    ),
                  ],
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildBanner(resetToken: 'all', secondFav: false));
      expect(find.text('First Slide'), findsOneWidget);

      // 切换到第 2 张
      await tester.tap(find.byType(GestureDetector).last);
      await tester.pumpAndSettle();
      expect(find.text('Second Slide'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

      // 仅切换收藏态：停留在第 2 张且立即更新图标
      await tester.pumpWidget(buildBanner(resetToken: 'all', secondFav: true));
      await tester.pump();
      expect(find.text('Second Slide'), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);

      // 变更 resetToken：重置回第 1 张
      await tester.pumpWidget(buildBanner(resetToken: 'srv1', secondFav: true));
      await tester.pumpAndSettle();
      expect(find.text('First Slide'), findsOneWidget);
    });

    testWidgets('CatalogCard 与 InfuseLandscapeCard 渲染超长来源角标不溢出',
        (tester) async {
      const longSource = 'Very Long Media Server Name 1234567890 Emby NAS';
      const item = CatalogItem(
        id: 'm1',
        title: 'Overflow Check Movie',
        streamRef: '',
        type: 'Movie',
        year: 2025,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 136,
                height: 220,
                child: CatalogCard(
                  item: item,
                  sourceBadge: longSource,
                  onOpen: () {},
                  onToggleFavorite: () {},
                  onTogglePlayed: () {},
                ),
              ),
              const SizedBox(width: 16),
              InfuseLandscapeCard(
                width: 240,
                title: 'Overflow Check Episode',
                badge: 'S01E01',
                sourceBadge: longSource,
                played: true,
                onTap: () {},
              ),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text(longSource), findsNWidgets(2));
    });
  });
}
