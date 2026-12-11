import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/ui/widgets/infuse_widgets.dart';

void main() {
  testWidgets('InfuseHeroBanner 渲染片名/徽章/简介并响应播放与详情回调', (tester) async {
    var played = false;
    var openedDetails = false;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1000,
          height: 500,
          child: InfuseHeroBanner(
            autoPlayInterval: null,
            slides: [
              InfuseHeroSlide(
                title: 'Dune: Part Two',
                subtitle: '2024 · Sci-Fi',
                overview: 'Paul Atreides unites with the Fremen.',
                badges: const ['2024', '4K HDR'],
                playLabel: '播放',
                detailsLabel: '查看详情',
                progress: 0.35,
                onPlay: () => played = true,
                onDetails: () => openedDetails = true,
              ),
              InfuseHeroSlide(
                title: 'Interstellar',
                onPlay: () {},
              ),
            ],
          ),
        ),
      ),
    ));

    expect(find.text('Dune: Part Two'), findsOneWidget);
    expect(find.text('2024'), findsOneWidget);
    expect(find.text('4K HDR'), findsOneWidget);
    expect(find.text('Paul Atreides unites with the Fremen.'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.tap(find.text('播放'));
    await tester.tap(find.text('查看详情'));
    expect(played, isTrue);
    expect(openedDetails, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('InfuseLandscapeCard 显示 16:9 剧照卡、集号徽章、剩余时长与进度条',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            height: 220,
            child: InfuseLandscapeCard(
              title: 'Severance',
              subtitle: 'Good News About Hell',
              badge: 'S01E01',
              remainingText: '剩余 18 分钟',
              progress: 0.6,
              onTap: () => tapped = true,
            ),
          ),
        ),
      ),
    ));

    expect(find.text('Severance'), findsOneWidget);
    expect(find.text('Good News About Hell'), findsOneWidget);
    expect(find.text('S01E01'), findsOneWidget);
    expect(find.text('剩余 18 分钟'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.tap(find.text('Severance'));
    expect(tapped, isTrue);
  });

  testWidgets('InfuseShelf 渲染标题、查看全部回调与横向列表项', (tester) async {
    var viewAll = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InfuseShelf(
          title: '继续观看',
          height: 204,
          itemCount: 3,
          onViewAll: () => viewAll = true,
          itemBuilder: (_, i) => InfuseLandscapeCard(
            title: 'Item $i',
            onTap: () {},
          ),
        ),
      ),
    ));

    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('Item 0'), findsOneWidget);
    await tester.tap(find.byType(TextButton));
    expect(viewAll, isTrue);
  });

  testWidgets('InfuseSegmentedControl 渲染标签并响应切换回调', (tester) async {
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: InfuseSegmentedControl(
            labels: const ['全部', '继续观看', '最近添加'],
            selectedIndex: selected,
            onChanged: (i) => selected = i,
          ),
        ),
      ),
    ));

    expect(find.text('全部'), findsOneWidget);
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('最近添加'), findsOneWidget);

    await tester.tap(find.text('最近添加'));
    expect(selected, 2);
  });

  testWidgets('InfuseEmptyState 显示图标、主文案与操作按钮', (tester) async {
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InfuseEmptyState(
          icon: Icons.dns_outlined,
          title: '暂无媒体服务器',
          subtitle: '添加 Emby、Jellyfin 或 Plex 开始观看',
          action: FilledButton(
            onPressed: () => tapped = true,
            child: const Text('添加'),
          ),
        ),
      ),
    ));

    expect(find.byIcon(Icons.dns_outlined), findsOneWidget);
    expect(find.text('暂无媒体服务器'), findsOneWidget);
    expect(find.text('添加 Emby、Jellyfin 或 Plex 开始观看'), findsOneWidget);
    await tester.tap(find.text('添加'));
    expect(tapped, isTrue);
  });
}
