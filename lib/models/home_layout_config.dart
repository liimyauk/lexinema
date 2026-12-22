import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../l10n/app_strings.dart';

/// 首页顶部 Hero 轮播内容来源。
enum HomeHeroSource {
  featured('featured'),
  upNext('upNext'),
  random('random'),
  off('off');

  const HomeHeroSource(this.wire);

  final String wire;

  String get label => switch (this) {
        featured => S.locale.languageCode == 'zh' ? '精选推荐' : 'Featured',
        upNext => S.locale.languageCode == 'zh' ? '待看优先' : 'Up Next',
        random => S.locale.languageCode == 'zh' ? '随机发现' : 'Random',
        off => S.locale.languageCode == 'zh' ? '关闭' : 'Off',
      };

  static HomeHeroSource fromWire(String? value) => values.firstWhere(
        (e) => e.wire == value,
        orElse: () => HomeHeroSource.featured,
      );
}

/// 首页「我的媒体」库入口展示形态。
enum HomeLibraryStyle {
  chips('chips'),
  cards('cards');

  const HomeLibraryStyle(this.wire);

  final String wire;

  String get label => switch (this) {
        chips => S.locale.languageCode == 'zh' ? '紧凑胶囊' : 'Compact Chips',
        cards => S.locale.languageCode == 'zh' ? '封面大卡' : 'Cover Cards',
      };

  static HomeLibraryStyle fromWire(String? value) => values.firstWhere(
        (e) => e.wire == value,
        orElse: () => HomeLibraryStyle.chips,
      );
}

/// 首页卡片密度。
enum HomeCardDensity {
  compact('compact'),
  standard('standard'),
  comfortable('comfortable');

  const HomeCardDensity(this.wire);

  final String wire;

  String get label => switch (this) {
        compact => S.locale.languageCode == 'zh' ? '紧凑' : 'Compact',
        standard => S.locale.languageCode == 'zh' ? '标准' : 'Standard',
        comfortable => S.locale.languageCode == 'zh' ? '宽松' : 'Comfortable',
      };

  /// 16:9 横版「待看 / 继续观看 / 接下来」卡片宽度。
  double get landscapeWidth => switch (this) {
        compact => 224.0,
        standard => 264.0,
        comfortable => 306.0,
      };

  /// 16:9 横版栏目架高度（含图片 + 标题/副标题留白）。
  double get landscapeShelfHeight => landscapeWidth * 9 / 16 + 60.0;

  /// 2:3 竖版海报卡片宽度。
  double get posterWidth => switch (this) {
        compact => 116.0,
        standard => 136.0,
        comfortable => 158.0,
      };

  /// 2:3 竖版栏目架高度（含图片 + 标题/年份评分留白）。
  double get posterShelfHeight => posterWidth * 1.5 + 52.0;

  static HomeCardDensity fromWire(String? value) => values.firstWhere(
        (e) => e.wire == value,
        orElse: () => HomeCardDensity.standard,
      );
}

/// 首页可编排的模块 ID。
enum HomeSectionId {
  libraries('libraries'),
  upNext('upNext'),
  latest('latest'),
  becauseYouWatched('becauseYouWatched'),
  topRatedUnwatched('topRatedUnwatched'),
  collections('collections'),
  randomPicks('randomPicks'),
  favorites('favorites'),
  learning('learning');

  const HomeSectionId(this.wire);

  final String wire;

  String get label => switch (this) {
        libraries => S.myMedia,
        upNext => S.locale.languageCode == 'zh' ? '待看 / 继续观看' : 'Up Next',
        latest => S.tabRecent,
        becauseYouWatched =>
          S.locale.languageCode == 'zh' ? '因为你看过' : 'Because You Watched',
        topRatedUnwatched =>
          S.locale.languageCode == 'zh' ? '高分未看' : 'Top Rated Unwatched',
        collections => S.locale.languageCode == 'zh' ? '合集与片单' : 'Collections',
        randomPicks => S.locale.languageCode == 'zh' ? '今天看什么' : 'Discover',
        favorites => S.favorites,
        learning =>
          S.locale.languageCode == 'zh' ? '精听与生词' : 'Vocabulary & Learning',
      };

  static HomeSectionId? tryFromWire(String? value) {
    if (value == null) return null;
    for (final e in values) {
      if (e.wire == value) return e;
    }
    return null;
  }
}

/// 首页布局偏好配置（JSON 单键持久化到 `settings.home.layout`）。
@immutable
class HomeLayoutConfig {
  const HomeLayoutConfig({
    this.heroSource = HomeHeroSource.featured,
    this.libraryStyle = HomeLibraryStyle.chips,
    this.density = HomeCardDensity.standard,
    this.mergeUpNext = true,
    this.groupLatestByLibrary = true,
    this.sectionOrder = HomeSectionId.values,
    this.hiddenSections = const {},
  });

  static const HomeLayoutConfig defaults = HomeLayoutConfig();

  final HomeHeroSource heroSource;
  final HomeLibraryStyle libraryStyle;
  final HomeCardDensity density;
  final bool mergeUpNext;
  final bool groupLatestByLibrary;
  final List<HomeSectionId> sectionOrder;
  final Set<HomeSectionId> hiddenSections;

  bool isSectionVisible(HomeSectionId id) => !hiddenSections.contains(id);

  List<HomeSectionId> get visibleSections => [
        for (final id in normalizedOrder)
          if (!hiddenSections.contains(id)) id,
      ];

  /// 去重并补齐未来可能新增的模块，保证渲染与排序列表永远完整。
  List<HomeSectionId> get normalizedOrder {
    final seen = <HomeSectionId>{};
    final out = <HomeSectionId>[];
    for (final id in sectionOrder) {
      if (seen.add(id)) out.add(id);
    }
    for (final id in HomeSectionId.values) {
      if (seen.add(id)) out.add(id);
    }
    return out;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'heroSource': heroSource.wire,
        'libraryStyle': libraryStyle.wire,
        'density': density.wire,
        'mergeUpNext': mergeUpNext,
        'groupLatestByLibrary': groupLatestByLibrary,
        'sectionOrder': [for (final id in normalizedOrder) id.wire],
        'hiddenSections': [
          for (final id in HomeSectionId.values)
            if (hiddenSections.contains(id)) id.wire,
        ],
      };

  String encode() => jsonEncode(toJson());

  static HomeLayoutConfig decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return defaults;
      final orderRaw = decoded['sectionOrder'];
      final seen = <HomeSectionId>{};
      final order = <HomeSectionId>[];
      if (orderRaw is List) {
        for (final entry in orderRaw) {
          final id = HomeSectionId.tryFromWire(entry?.toString());
          if (id != null && seen.add(id)) order.add(id);
        }
      }
      for (final id in HomeSectionId.values) {
        if (seen.add(id)) order.add(id);
      }

      final hiddenRaw = decoded['hiddenSections'];
      final hidden = <HomeSectionId>{};
      if (hiddenRaw is List) {
        for (final entry in hiddenRaw) {
          final id = HomeSectionId.tryFromWire(entry?.toString());
          if (id != null) hidden.add(id);
        }
      }

      return HomeLayoutConfig(
        heroSource: HomeHeroSource.fromWire(decoded['heroSource']?.toString()),
        libraryStyle:
            HomeLibraryStyle.fromWire(decoded['libraryStyle']?.toString()),
        density: HomeCardDensity.fromWire(decoded['density']?.toString()),
        mergeUpNext: decoded['mergeUpNext'] is bool
            ? decoded['mergeUpNext'] as bool
            : true,
        groupLatestByLibrary: decoded['groupLatestByLibrary'] is bool
            ? decoded['groupLatestByLibrary'] as bool
            : true,
        sectionOrder: List<HomeSectionId>.unmodifiable(order),
        hiddenSections: Set<HomeSectionId>.unmodifiable(hidden),
      );
    } catch (_) {
      return defaults;
    }
  }

  HomeLayoutConfig copyWith({
    HomeHeroSource? heroSource,
    HomeLibraryStyle? libraryStyle,
    HomeCardDensity? density,
    bool? mergeUpNext,
    bool? groupLatestByLibrary,
    List<HomeSectionId>? sectionOrder,
    Set<HomeSectionId>? hiddenSections,
  }) {
    return HomeLayoutConfig(
      heroSource: heroSource ?? this.heroSource,
      libraryStyle: libraryStyle ?? this.libraryStyle,
      density: density ?? this.density,
      mergeUpNext: mergeUpNext ?? this.mergeUpNext,
      groupLatestByLibrary: groupLatestByLibrary ?? this.groupLatestByLibrary,
      sectionOrder: sectionOrder ?? this.sectionOrder,
      hiddenSections: hiddenSections ?? this.hiddenSections,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HomeLayoutConfig &&
      other.heroSource == heroSource &&
      other.libraryStyle == libraryStyle &&
      other.density == density &&
      other.mergeUpNext == mergeUpNext &&
      other.groupLatestByLibrary == groupLatestByLibrary &&
      listEquals(other.normalizedOrder, normalizedOrder) &&
      setEquals(other.hiddenSections, hiddenSections);

  @override
  int get hashCode => Object.hash(
        heroSource,
        libraryStyle,
        density,
        mergeUpNext,
        groupLatestByLibrary,
        Object.hashAll(normalizedOrder),
        Object.hashAll([
          for (final id in HomeSectionId.values)
            if (hiddenSections.contains(id)) id,
        ]),
      );
}
