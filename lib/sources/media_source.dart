
/// 媒体源抽象与公共模型。
/// 证据映射:sources/source_models.dart、source_type.dart、
/// source_factory.dart —— 原版枚举 local/smb/ftp/webdav/emby/jellyfin/plex。
library;

import '../l10n/app_strings.dart';

/// 源类型枚举 —— 对齐原版 `models/source_type.dart`。
///
/// 原版全集（由 `sources/*` 模块树 + 文案「本地文件、目录、WebDAV、SMB、NFS」
/// 与 `pref_keys.txt` 的 `source.plex` 佐证）：
/// `local / smb / ftp / webdav / nfs / emby / jellyfin / plex`，另有内部用的
/// `remote_files`（bridge，见 `sources/remote_files/`）。
enum SourceKind { local, smb, ftp, webdav, nfs, emby, jellyfin, plex, remoteFiles }

/// 落盘/落库用的类型字符串。多数与枚举名同名，`remoteFiles` 对齐原版的
/// `remote_files`（下划线），保证旧配置与差分报告可读。
String sourceKindWire(SourceKind kind) =>
    kind == SourceKind.remoteFiles ? 'remote_files' : kind.name;

SourceKind sourceKindFromString(String s) {
  if (s == 'remote_files' || s == 'remoteFiles' || s == 'bridge') {
    return SourceKind.remoteFiles;
  }
  return SourceKind.values.firstWhere(
    (k) => k.name == s,
    orElse: () => SourceKind.local,
  );
}

String sourceKindLabel(SourceKind k) => switch (k) {
      SourceKind.local => S.sourceKindLocal,
      SourceKind.smb => 'SMB',
      SourceKind.ftp => 'FTP',
      SourceKind.webdav => 'WebDAV',
      SourceKind.nfs => 'NFS',
      SourceKind.emby => 'Emby',
      SourceKind.jellyfin => 'Jellyfin',
      SourceKind.plex => 'Plex',
      SourceKind.remoteFiles => S.sourceKindRemoteFiles,
    };

/// 该类型是否为「服务器型」源（走 REST + WebSocket，有媒体库视图）。
bool isServerSourceKind(SourceKind k) =>
    k == SourceKind.emby || k == SourceKind.jellyfin || k == SourceKind.plex;

/// 该类型是否为「文件型」源（走文件树浏览）。
bool isFileSourceKind(SourceKind k) =>
    !isServerSourceKind(k) && k != SourceKind.remoteFiles;

/// 一个可浏览的条目(目录或文件)。
class RemoteEntry {
  const RemoteEntry({
    required this.path,
    required this.name,
    required this.isDir,
    this.size,
  });

  final String path;
  final String name;
  final bool isDir;
  final int? size;

  bool get playable {
    if (isDir) return false;
    const exts = {
      'mp4', 'mkv', 'avi', 'mov', 'webm', 'ts', 'm2ts', 'mts', 'flv',
      'wmv', 'mpg', 'mpeg', 'm4v', 'ogv', '3gp', 'rmvb', 'vob',
    };
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return exts.contains(name.substring(dot + 1).toLowerCase());
  }
}

/// openEntry 的结果:本地路径或带认证头的上游 URL。
class StreamTarget {
  const StreamTarget({this.localPath, this.url, this.headers = const {}});
  final String? localPath;
  final String? url;
  final Map<String, String> headers;

  bool get isLocal => localPath != null;
}

/// 源配置(持久化在 app.json)。
class SourceConfig {
  SourceConfig({
    required this.id,
    required this.kind,
    required this.name,
    required this.address,
    this.username = '',
    this.password = '',
    this.extra = const {},
  });

  final String id;
  final SourceKind kind;
  final String name;
  final String address; // 本地:目录;远程:主机/URL
  String username;
  String password;
  Map<String, dynamic> extra;

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': sourceKindWire(kind),
        'name': name,
        'address': address,
        'username': username,
        'password': password,
        'extra': extra,
      };

  static SourceConfig fromJson(Map<String, dynamic> j) => SourceConfig(
        id: j['id'] as String,
        kind: sourceKindFromString(j['kind'] as String),
        name: j['name'] as String,
        address: j['address'] as String,
        username: (j['username'] ?? '') as String,
        password: (j['password'] ?? '') as String,
        extra: ((j['extra'] ?? {}) as Map).cast<String, dynamic>(),
      );
}

/// 媒体源抽象。对应 sources/source_capabilities.dart 的能力面。
abstract class MediaSource {
  SourceConfig get config;
  SourceKind get kind => config.kind;
  String get id => config.id;
  String get displayName => config.name;

  /// 列出目录内容;根路径由实现解释('' 即根)。
  Future<List<RemoteEntry>> list(String path);

  /// 打开文件为播放目标。
  Future<StreamTarget> openEntry(RemoteEntry entry);

  /// Emby/Jellyfin 才有的库视图;其他源返回空。
  Future<List<CatalogView>> catalogViews() async => [];

  Future<List<CatalogItem>> catalogItems(String viewId) async => [];

  /// 剧集/季的下级条目（Emby/Jellyfin 的 Episode）；其他源返回空。
  ///
  /// [recursive] 对 Series 用 true（一次拉全季），对 Season 用 false。
  Future<List<CatalogItem>> catalogEpisodes(String parentId,
          {bool recursive = false}) async =>
      [];

  /// 条目详情（演职人员/类型/评分等）；其他源返回 null。
  Future<CatalogItemDetail?> itemDetail(String itemId) async => null;

  /// 相似推荐；其他源返回空。
  Future<List<CatalogItem>> similarItems(String itemId) async => [];

  /// 人物的参演条目；其他源返回空。
  Future<List<CatalogItem>> personItems(String personId) async => [];

  /// 「接下来」（Emby/Jellyfin 的 `/Shows/NextUp`）；其他源返回空。
  Future<List<CatalogItem>> nextUpItems({int limit = 20}) async => [];

  /// 排序/筛选/分页的目录查询（原版库详情页的数据面：服务端
  /// `SortBy`/`SortOrder`/`Filters`/`Genres`/`Years`/`OfficialRatings` +
  /// `StartIndex` 增量加载）；不支持的源返回 null。
  ///
  /// [recursive] 顶层库视图用 true（含整个库）；容器下钻用 false
  /// （只取直陈子项）。[includeItemTypes] 顶层默认 `Movie,Series`；
  /// 容器下钻传 `Movie,Series,Season,Episode,Video`。
  Future<CatalogPage?> catalogPage(
    String parentId,
    CatalogQuery query, {
    int startIndex = 0,
    int limit = 100,
    bool recursive = true,
    String includeItemTypes = 'Movie,Series',
  }) async =>
      null;
}

class CatalogView {
  const CatalogView({
    required this.id,
    required this.name,
    this.collectionType,
    this.primaryImageTag,
    this.childCount,
  });
  final String id;
  final String name;

  /// 库类型（`movies`/`tvshows`/`music`…；Emby `/Views` 的
  /// `CollectionType`，未知为 null）。
  final String? collectionType;

  /// 库卡封面 tag（`ImageTags.Primary`，「我的媒体」卡海报失效键）。
  final String? primaryImageTag;

  /// 库内条目总数（`ChildCount`，缺失时为 null）。
  final int? childCount;
}

/// 同一条目的多个视频版本（如 4K HDR / 1080p / 网盘直链 strm；1.2.2 详情页切换版本）。
class MediaVersion {
  const MediaVersion({
    required this.id,
    required this.name,
    required this.streamRef,
    this.container,
    this.videoCodec,
    this.width,
    this.height,
    this.bitrate,
    this.sizeBytes,
    this.isRemote = false,
    this.headers = const {},
  });

  final String id;
  final String name;
  final String streamRef;
  final String? container;
  final String? videoCodec;
  final int? width;
  final int? height;
  final int? bitrate;
  final int? sizeBytes;
  final bool isRemote;
  final Map<String, String> headers;

  /// 简短规格标签（如 `4K · HEVC · MKV`）。
  String get specLabel {
    final parts = <String>[];
    if (height != null && height! > 0) {
      if (height! >= 2100) {
        parts.add('4K');
      } else if (height! >= 1000) {
        parts.add('1080p');
      } else if (height! >= 700) {
        parts.add('720p');
      } else {
        parts.add('${height}p');
      }
    }
    if (videoCodec != null && videoCodec!.isNotEmpty) {
      parts.add(videoCodec!.toUpperCase());
    }
    if (container != null && container!.isNotEmpty) {
      parts.add(container!.toUpperCase());
    }
    return parts.join(' · ');
  }

  /// 面向下拉/选择器展示的名称。
  String get displayLabel {
    final spec = specLabel;
    if (name.isNotEmpty && spec.isNotEmpty && !name.contains(spec)) {
      return '$name ($spec)';
    }
    if (name.isNotEmpty) return name;
    return spec.isNotEmpty ? spec : id;
  }
}

class CatalogItem {
  const CatalogItem({
    required this.id,
    required this.title,
    required this.streamRef, // 播放引用(本地路径或 URL)
    this.posterUrl,
    this.stillUrl,
    this.backdropUrl,
    this.logoUrl,
    this.communityRating,
    this.officialRating,
    this.genres = const [],
    this.year,
    this.headers = const {},
    this.played = false,
    this.favorite = false,
    this.positionTicks,
    this.runTimeTicks,
    this.unplayedItemCount,
    this.lastPlayedDate,
    this.type = 'Video',
    this.seriesId,
    this.seriesName,
    this.seasonNumber,
    this.episodeNumber,
    this.overview,
    this.mediaVersions = const [],
  });
  final String id;
  final String title;
  final String streamRef;
  final String? posterUrl;

  /// 单集横版剧照地址（优先展示每集各自截图；缺省或加载失败时回退至剧集背景/海报）。
  final String? stillUrl;

  /// 16:9 背景大图（用于服务器首页轮播 Hero 与环境色扩散）。
  final String? backdropUrl;

  /// 透明片名 Logo 图（`Images/Logo`，用于 Vidzer 1.3.0+ 沉浸式 Hero）。
  final String? logoUrl;
  final double? communityRating;
  final String? officialRating;
  final List<String> genres;
  final int? year;
  final Map<String, String> headers;

  /// 服务端条目类型（`Movie` / `Series` / `Season` / `Episode` / `Video`…）。
  final String type;
  final String? seriesId;
  final String? seriesName;
  final int? seasonNumber;
  final int? episodeNumber;
  final String? overview;

  /// 同条目的多视频版本（Emby/Jellyfin `MediaSources`；空或单条时不显示切换器）。
  final List<MediaVersion> mediaVersions;

  bool get isSeries => type == 'Series';
  bool get isSeason => type == 'Season';
  bool get isEpisode => type == 'Episode';

  /// 需要下钻而不是直接播放的条目。
  bool get isFolder => isSeries || isSeason;

  /// 服务端用户态（P2：`UserData` 字段），用于「已看/收藏/续播」标记。
  final bool played;
  final bool favorite;
  final int? positionTicks;
  final int? runTimeTicks;

  /// 剧集未看集数（`UserData.UnplayedItemCount`）。
  final int? unplayedItemCount;

  /// 最近播放时间（`UserData.LastPlayedDate`，ISO-8601）。
  final String? lastPlayedDate;

  /// 是否有续播进度。
  bool get hasResume => (positionTicks ?? 0) > 0;

  /// 首个媒体版本的清晰度标签（`4K` / `1080p` / `720p`）。
  String? get primaryQualityBadge {
    if (mediaVersions.isEmpty) return null;
    final h = mediaVersions.first.height;
    if (h == null || h <= 0) return null;
    if (h >= 2100) return '4K';
    if (h >= 1000) return '1080p';
    if (h >= 700) return '720p';
    return null;
  }
}

/// 播放状态筛选（原版筛选抽屉「播放状态」的 已播放/未播放）。
enum CatalogPlayState { any, played, unplayed }

/// 服务器目录查询（P17：对齐原版库详情页的排序/筛选维度）。
///
/// [sortBy] 为服务端取值（`SortName`/`DateCreated`/`PremiereDate`/
/// `ProductionYear`/`CommunityRating`/`CriticRating`/`Runtime`/`Random`，
/// 对齐原版 8 个排序维度）。
class CatalogQuery {
  const CatalogQuery({
    this.sortBy = 'SortName',
    this.ascending = true,
    this.genres = const [],
    this.years = const [],
    this.officialRatings = const [],
    this.playState = CatalogPlayState.any,
    this.favoriteOnly = false,
  });

  final String sortBy;
  final bool ascending;
  final List<String> genres;
  final List<int> years;
  final List<String> officialRatings;
  final CatalogPlayState playState;
  final bool favoriteOnly;

  /// 服务端 `Filters` 参数（`IsPlayed`/`IsUnplayed`/`IsFavorite`，逗号分隔）。
  String get filtersWire => [
        if (playState == CatalogPlayState.played) 'IsPlayed',
        if (playState == CatalogPlayState.unplayed) 'IsUnplayed',
        if (favoriteOnly) 'IsFavorite',
      ].join(',');

  /// 服务端 `SortOrder` 取值。
  String get sortOrderWire => ascending ? 'Ascending' : 'Descending';

  /// 与 [CatalogQuery] 默认不同的维度数（UI 判断是否处于筛选态）。
  bool get isActive =>
      genres.isNotEmpty ||
      years.isNotEmpty ||
      officialRatings.isNotEmpty ||
      playState != CatalogPlayState.any ||
      favoriteOnly;
}

/// 单页目录结果（含服务端总数，增量加载判断是否还有更多）。
class CatalogPage {
  const CatalogPage({required this.items, required this.totalRecordCount});

  final List<CatalogItem> items;
  final int totalRecordCount;

  bool get hasMore => items.length < totalRecordCount;
}

/// 演职人员（对应原版 `widgets/cast_section.dart` 的数据面）。
class CatalogPerson {
  const CatalogPerson({
    required this.id,
    required this.name,
    required this.type,
    this.role,
    this.imageUrl,
  });

  final String id;
  final String name;

  /// `Actor` / `Director` / `Writer` / `Producer` / `GuestActor`…
  final String type;

  /// 饰演角色（Actor 才有）。
  final String? role;

  /// 人物头像（`/Items/{pid}/Images/Primary?tag=…`，无图时为 null）。
  final String? imageUrl;

  /// 契约文案（`contract/strings_zh.txt`）：导演/编剧/制片/演员/客串演员。
  String get typeLabel => switch (type) {
        'Director' => S.directorLabel,
        'Writer' => S.writerLabel,
        'Producer' => S.producerLabel,
        'GuestActor' => S.guestActorLabel,
        _ => S.actorLabel,
      };
}

/// 条目详情：基础条目 + 演职人员 + 类型 + 评分 + 剧照。
class CatalogItemDetail {
  const CatalogItemDetail({
    required this.item,
    this.people = const [],
    this.genres = const [],
    this.backdropUrls = const [],
    this.communityRating,
    this.officialRating,
  });

  final CatalogItem item;
  final List<CatalogPerson> people;
  final List<String> genres;
  final List<String> backdropUrls;
  final double? communityRating;
  final String? officialRating;
}

String get playableExtNote => S.playableExtNote;
