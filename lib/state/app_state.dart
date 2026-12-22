import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/danmaku_selections_repository.dart';
import '../db/database.dart';
import '../db/external_subtitles_repository.dart';
import '../db/learning_cache_repository.dart';
import '../db/media_repository.dart';
import '../db/remote_favorites_repository.dart';
import '../db/scrape_queue_repository.dart';
import '../db/sources_repository.dart';
import '../db/subtitle_track_languages_repository.dart';
import '../db/track_selections_repository.dart';
import '../learning/dictionary_client.dart';
import '../learning/dictionary_service.dart';
import '../learning/microsoft_tts.dart';
import '../learning/subtitle_translation_prefetch.dart';
import '../learning/subtitle_translator.dart';
import '../scraper/poster_store.dart';
import '../scraper/scraper_pipeline.dart';
import '../scraper/tmdb_gateway.dart';
import '../services/device_identity_store.dart';
import '../services/app_menu_channel.dart';
import '../services/favorite_service.dart';
import '../services/image_cache_service.dart';
import '../services/logging/app_log.dart';
import '../services/main_window_placement.dart';
import '../services/media_item_actions.dart';
import '../services/media_server_clients.dart';
import '../services/media_server_registry.dart';
import '../services/open_files_channel.dart';
import '../playback/cache/playback_cache.dart';
import '../playback/mpv_cache.dart';
import '../services/played_service.dart';
import '../services/proxy_service.dart';
import '../services/reveal_in_file_manager.dart';
import '../services/remote_media_catalog_service.dart';
import '../services/scrape_task_runner.dart';
import '../services/language_detector_channel.dart';
import '../services/settings_store.dart';
import '../services/telemetry_service.dart';
import '../services/updates/update_service.dart';
import '../services/video_size_backfill.dart';
import '../services/video_size_probe.dart';
import '../services/window_host.dart';
import '../sources/ftp_source.dart';
import '../sources/jellyfin/jellyfin_emby_source.dart';
import '../sources/local_source.dart';
import '../sources/media_source.dart';
import '../sources/nfs/nfs_source.dart';
import '../sources/plex/plex_connections.dart' show decodePlexConnections;
import '../sources/plex/plex_source.dart';
import '../sources/remote_files/bridge/file_bridge_server.dart';
import '../sources/remote_files/remote_file_source.dart';
import '../sources/smb/smb_source.dart';
import '../sources/webdav_source.dart';
import '../models/app_settings.dart';
import '../models/queue_item.dart';
import '../models/segment_skip_mode.dart';
import '../playback/segments/media_segment.dart';
import '../playback/segments/media_segment_lookup.dart';
import '../sources/media_segments.dart';
import '../store/secure_store.dart';
import '../l10n/app_strings.dart';
import '../l10n/locale_resolution.dart';

/// 全局应用状态:设置、媒体源、播放队列、收藏/历史。
class AppState extends ChangeNotifier {
  AppState({
    Directory? supportDirOverride,
    WindowHost? windowHost,
    LanguageDetectorChannel? languageDetector,
  })  : _supportDirOverride = supportDirOverride,
        windowHost = windowHost ?? NoopWindowHost(),
        languageDetector = languageDetector ?? LanguageDetectorChannel();

  /// 测试注入:指定 Application Support 目录(默认走 path_provider)。
  final Directory? _supportDirOverride;

  /// 多窗口宿主（P5 多窗口体系）：设置/播放器/更新独立窗口的统一入口。
  /// 生产 = multiview_desktop 实现（main.dart 注入）；测试默认 no-op，
  /// 可注入 [RecordingWindowHost] 断言行为。
  final WindowHost windowHost;

  /// 语言检测通道（P10）：字幕轨没有语言标签时采样文本检测。
  /// 测试可注入假实现（原生通道在 `flutter test` 里不可用）。
  final LanguageDetectorChannel languageDetector;

  // ---------- P1 观测面与持久层 ----------
  //
  // 对应原版: services/logging/app_log.dart、db/database.dart、
  // services/settings_store.dart、services/image_cache_service.dart、
  // services/main_window_placement.dart。
  late final AppLog log;
  LexinemaDatabase? _database;
  LexinemaDatabase get database => _database!;
  late final SettingsStore settings;
  late final ImageCacheService imageCache;
  late final MainWindowPlacement windowPlacement;
  late final ProxySettings systemProxy;
  SourcesRepository? _sourcesRepository;
  SourcesRepository get sourcesRepository => _sourcesRepository!;

  /// P3-2：音轨/字幕轨记忆（`track_selections`）。
  TrackSelectionsRepository? _trackSelections;
  TrackSelectionsRepository get trackSelections => _trackSelections!;

  /// P3-2：容器字幕轨语言检测结果缓存（`subtitle_track_languages`）。
  SubtitleTrackLanguagesRepository? _subtitleTrackLanguages;
  SubtitleTrackLanguagesRepository get subtitleTrackLanguages =>
      _subtitleTrackLanguages!;

  /// P2：媒体服务器 HTTP 客户端链（系统代理 → 陈旧连接重试 → 脱敏日志）。
  late final MediaServerClients mediaServerClients;

  /// P5：更新器（phase 状态机 + `updates.*` + Sparkle `SU*` 键）。
  late final UpdateService updates;

  /// P5：遥测（`telemetry.installId` / `telemetry.lastPingDay`，本地占位）。
  late final TelemetryService telemetry;

  /// P5：App 菜单通道（`lexinema/app_menu`）。
  late final AppMenuChannel menuChannel;

  /// P5：打开文件通道（`lexinema/open_files`，LaunchServices openFiles）。
  late final OpenFilesChannel openFiles;

  /// P5：UI 事件总线——App 菜单动作 / 打开文件等外部请求转给 UI 层
  /// （导航到设置页、播放打开的文件、显示检查更新结果）。
  final ValueNotifier<AppUiEvent> uiEvent = ValueNotifier(const AppUiEvent(''));

  /// P2：远端文件桥（SMB/NFS → 本地 HTTP，供 mpv 读）。
  late final FileBridgeServer fileBridge;

  /// P3：播放缓存（分块落盘 + `/lexinema_mpv_cache` / `/lexinema_media_cache`）。
  late final PlaybackCache playbackCache;

  /// P2：媒体服务器注册表（Emby/Jellyfin/Plex 实例与登录态）。
  late final MediaServerRegistry mediaServers;

  /// P2：媒体条目动作（服务端收藏/已看 + 本地镜像落库）。
  late final MediaItemActions mediaItemActions;

  /// 在 Finder 中显示（1.1.1 `services/reveal_in_file_manager.dart`）。
  late final RevealInFileManager revealService;

  /// P2：服务器收藏对账服务。
  late final FavoriteService favoriteService;

  /// P2：已看/续播服务。
  late final PlayedService playedService;

  /// P4：Edge TTS（`microsoft_tts`，替换 P0 的 `/usr/bin/say`）。
  late final MicrosoftTts tts;

  /// P4：字幕/取词翻译（Google 主通道 + Edge 备用，`translation_cache` LRU）。
  late final SubtitleTranslator translator;

  /// P4：Bing 词典查词（`dictionary_cache` 缓存）。
  late final DictionaryService dictionary;

  /// P4：字幕翻译预取（当前句之后 N 句）。
  late final SubtitleTranslationPrefetch translationPrefetch;

  /// P4：翻译/词典缓存仓储（设置页统计与清空入口）。
  LearningCacheRepository? _learningCache;
  LearningCacheRepository get learningCache => _learningCache!;

  /// P2：远端媒体库目录（带新鲜度缓存）。
  RemoteMediaCatalogService? _catalogService;
  RemoteMediaCatalogService get catalogService =>
      _catalogService ??= RemoteMediaCatalogService();

  /// P6 收尾：外挂字幕登记（`external_subtitle_files`）。
  ExternalSubtitlesRepository? _externalSubtitles;
  ExternalSubtitlesRepository get externalSubtitles => _externalSubtitles!;

  /// P6-刮削：`scrape_queue` 队列。
  ScrapeQueueRepository? _scrapeQueue;
  ScrapeQueueRepository get scrapeQueue => _scrapeQueue!;

  /// P6-刮削：`media_entries` / `media_versions` / `user_data` 读写。
  late final MediaRepository mediaRepo;

  /// P6-刮削：海报落盘（`metadata/posters`）。
  late final PosterStore posterStore;

  /// P6-刮削：管线（TMDB 优先，文件名兜底）与执行器。
  late ScraperPipeline scraperPipeline;
  late ScrapeTaskRunner scrapeRunner;

  /// P6-刮削：视频尺寸探测与回填（`lexinema_frame_grabber` FFI）。
  late final VideoSizeProbe sizeProbe;
  late final VideoSizeBackfill sizeBackfill;

  /// 源配置 id → `sources` 表行 id（本地镜像表的外键）。启动/同步时刷新。
  final Map<String, int> sourceRowIds = <String, int>{};

  /// 取源在 `sources` 表里的行 id（未同步时为 null）。
  int? sourceRowId(String configId) => sourceRowIds[configId];

  /// 反查：`sources` 表行 id → 源配置 id（库条目补 `QueueItem.sourceId` 用）。
  String? sourceConfigIdForRow(int? rowId) {
    if (rowId == null) return null;
    for (final e in sourceRowIds.entries) {
      if (e.value == rowId) return e.key;
    }
    return null;
  }

  /// 本地文件路径所属的本地源配置 id（按目录前缀匹配；无匹配为 null）。
  /// 「打开文件」通道的条目用它补 `QueueItem.sourceId`，让外挂字幕
  /// 登记能定位到 `sources` 行。
  String? localSourceIdForPath(String path) {
    String? best;
    for (final s in sourceConfigs) {
      if (s.kind != SourceKind.local) continue;
      final dir = s.address.endsWith(Platform.pathSeparator)
          ? s.address
          : s.address + Platform.pathSeparator;
      if (path.startsWith(dir) &&
          (best == null || s.address.length > best.length)) {
        best = s.address;
      }
    }
    if (best == null) return null;
    for (final s in sourceConfigs) {
      if (s.kind == SourceKind.local && s.address == best) {
        return sourceRowIds.containsKey(s.id) ? s.id : null;
      }
    }
    return null;
  }

  /// 本次会话的进程信息(原版日志首行字段)。
  String sessionOsVersion = '';
  String sessionAbi = '';
  String sessionLocale = '';
  String sessionMode = '';

  // 设置
  /// TMDB API key（原版 `tmdb.apiKey` 偏好键 + `TmdbApiKeyStore`）。
  String get tmdbKey => settings.tmdbApiKey ?? '';
  String osApiKey = '';
  String osUsername = '';
  String osPassword = '';
  double defaultSpeed = 1.0;

  /// 学习模式（原版 `settings.learning.enabled`）。
  bool get learningMode => settings.learningEnabled;

  /// 视频完全铺满窗口（原版 `settings.player.adaptAspectRatio`）。
  bool get playerFillWindow => settings.adaptAspectRatio;

  /// 显示跳过片头按钮（1.0.0 的 `settings.player.skipIntro`；1.1.1 起被
  /// [introSkipMode] 取代，原版不迁移旧键——保留 getter 仅为旧调用面）。
  bool get showSkipIntro => settings.skipIntro;

  /// 片段跳过模式（1.1.1 `settings.player.introSkipMode` / `creditsSkipMode`）。
  SegmentSkipMode get introSkipMode => settings.introSkipMode;
  SegmentSkipMode get creditsSkipMode => settings.creditsSkipMode;

  /// 网速显示（1.1.1 `settings.player.showNetworkSpeed`，默认开）。
  bool get showNetworkSpeed => settings.showNetworkSpeed;

  /// 片段查询服务（`lexinema.playback.segments`；惰性创建）。
  MediaSegmentLookup? _segmentLookup;
  MediaSegmentLookup get segmentLookup {
    final existing = _segmentLookup;
    if (existing != null) return existing;
    final created = MediaSegmentLookup(
      server: _ServerSegmentsRouter(this),
      log: log,
    );
    _segmentLookup = created;
    return created;
  }

  /// 为一个播放条目确保片段已查询（播放器打开条目时调用）。
  ///
  /// 两个模式都是「关闭」时不发任何请求；外部兜底查询只在任一模式为
  /// 自动检测/自动跳过时启用。本地/文件型条目没有远端条目 id，直接返回空。
  Future<SegmentQueryResult?> ensureSegments(QueueItem it) async {
    final intro = introSkipMode;
    final credits = creditsSkipMode;
    if (intro == SegmentSkipMode.never && credits == SegmentSkipMode.never) {
      return null;
    }
    final remoteId = it.remoteItemId;
    final sourceId = it.sourceId;
    if (remoteId == null || remoteId.isEmpty) return null;
    if (sourceId == null || sourceId.isEmpty) return null;
    final allowExternal =
        segmentModeWantsExternalLookup(intro) ||
            segmentModeWantsExternalLookup(credits);
    return segmentLookup.lookup(
      signature: queueItemSignature(it),
      sourceId: sourceId,
      remoteItemId: remoteId,
      isMovie: it.seasonNumber == null && it.episodeNumber == null,
      season: it.seasonNumber,
      episode: it.episodeNumber,
      allowExternal: allowExternal,
    );
  }

  /// 自动选择音轨/字幕轨（原版 `settings.player.showAutoTracks`，实测落盘 `0`）。
  bool get showAutoTracks => settings.showAutoTracks;

  /// 播放模式（原版 `settings.player.playbackMode`，默认 `sequential`）。
  PlaybackMode get playbackMode => settings.playbackModeValue;

  /// 主题 / 强调色（原版「通用 → 外观」；驱动 [MaterialApp] 的 ThemeData）。
  AppThemeMode get themeMode => settings.uiThemeMode;
  AccentColor get accentColor => settings.uiAccentColor;

  // 凭据走 macOS Keychain(/usr/bin/security),表/defaults 中永远留空。
  // 对应原版 secure_storage(keychain)持久层。
  final SecureStore _secrets = SecureStore();
  static const _accOsApiKey = 'settings:osApiKey';
  static const _accOsPassword = 'settings:osPassword';
  static const _accOsUsername = 'settings:osUsername';
  static String _accSourcePassword(String id) => 'source:$id:password';

  /// defaults 键前缀（AOT 串池逐字）：`source.credentials.<id>` = 用户名，
  /// `source.session.<id>` = 服务器会话（accessToken/userId 等，JSON 值）。
  /// P7 起 `app.json` 退役，这两族键是源配置非表字段的唯一归宿。
  static const _prefSourceCredentials = 'source.credentials.';
  static const _prefSourceSession = 'source.session.';

  /// 1.1.1 账户令牌：`source.account.<accountRef>`（AOT 串池键组 +
  /// `readAccountToken`/`writeAccountToken`/`deleteAccountToken` token）。
  /// 与会话键的区别：账户令牌跨源共享（Plex 一账号多服务器），由
  /// `accountRef` 间接引用。
  static const _prefSourceAccount = 'source.account.';

  String? readAccountToken(String accountRef) {
    final token = settings.raw('$_prefSourceAccount$accountRef') as String?;
    return (token == null || token.isEmpty) ? null : token;
  }

  Future<void> writeAccountToken(String accountRef, String token) =>
      settings.setValue('$_prefSourceAccount$accountRef', token);

  Future<void> deleteAccountToken(String accountRef) =>
      settings.removeValue('$_prefSourceAccount$accountRef');

  // 媒体源
  final List<SourceConfig> sourceConfigs = [];
  final Map<String, MediaSource> _sourceInstances = {};

  // 播放队列
  final List<QueueItem> queue = [];
  int queueIndex = -1;
  int playToken = 0; // 变化即触发播放器 open
  /// 剧场模式：**主窗口**内容区占满整宽（隐藏侧栏）。
  ///
  /// 不是播放器全屏。播放器窗口的真实全屏走
  /// `WindowHost.setPlayerFullscreen`（原生 `toggleFullScreen`）——
  /// 两者曾混用，导致「播放器全屏按钮点了没反应」（P23 修）。
  bool theaterMode = false;

  void toggleTheater() {
    theaterMode = !theaterMode;
    notifyListeners();
  }

  /// 设置页统一写入入口：先把偏好落盘，再通知界面（播放器/主题/侧栏随之刷新）。
  ///
  /// 对应原版 `providers/settings_provider.dart`：写 `settings_store` 后 `notifyListeners`。
  Future<void> saveSetting(
    Future<void> Function(SettingsStore store) write,
  ) async {
    await write(settings);
    // 缓存模式 / 学习模式可能刚变，同步播放缓存策略（下一次打开媒体即生效）。
    if (_playbackCacheReady) _syncPlaybackCachePolicy();
    // 语言也是偏好键：写入后立刻同步字符串表，再 notify 让两个窗口一起重绘；
    // 已打开的设置/更新窗口标题也改成新语言。
    applyAppLocale(settings.uiLanguage);
    windowHost.syncTitles();
    notifyListeners();
  }

  /// 系统外观（macOS 亮/暗）切换：配色是静态 palette，需要显式通知所有窗口重绘。
  /// `LexinemaApp` 的 `didChangePlatformBrightness` 调用。
  void refreshTheme() => notifyListeners();

  /// 退出前的播放收尾钩子（播放器窗口设置）： fire 上报 Stopped。
  /// P6-2 遗留修复：引擎拆除前 fire-and-forget 的 POST 来不及发，
  /// 退出握手（`onTerminate`）里等它落网。
  Future<void> Function()? onQuitFlush;

  /// 应用退出握手（multiview `onTerminate` 回调）：落 `Session ended` 契约行
  /// （原版实测形态 `Session ended trigger=window-close`，P13 取证）+ 等待
  /// 播放上报收尾（800ms 上限，网络卡死也不能拖住退出）。
  Future<void> prepareQuit() async {
    log.info('lexinema.app', 'Session ended trigger=window-close');
    try {
      await onQuitFlush
          ?.call()
          .timeout(const Duration(milliseconds: 800), onTimeout: () {});
    } catch (_) {}
    try {
      await tts.dispose();
    } catch (_) {}
    try {
      posterStore.close();
    } catch (_) {}
    try {
      await log.flush();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(tts.dispose());
    posterStore.close();
    super.dispose();
  }

  bool _playbackCacheReady = false;
  bool _disposed = false;

  Future<void> setPlayerFillWindow(bool v) =>
      saveSetting((store) => store.setAdaptAspectRatio(v));

  Future<void> setShowSkipIntro(bool v) =>
      saveSetting((store) => store.setSkipIntro(v));

  Future<void> setIntroSkipMode(SegmentSkipMode mode) =>
      saveSetting((store) => store.setIntroSkipMode(mode));

  Future<void> setCreditsSkipMode(SegmentSkipMode mode) =>
      saveSetting((store) => store.setCreditsSkipMode(mode));

  Future<void> setShowNetworkSpeed(bool v) =>
      saveSetting((store) => store.setShowNetworkSpeed(v));

  Future<void> setLearningMode(bool v) =>
      saveSetting((store) => store.setLearningEnabled(v));

  /// 播放模式落键（`settings.player.playbackMode`）。
  Future<void> setPlaybackMode(PlaybackMode mode) =>
      saveSetting((store) => store.setPlaybackModeValue(mode));

  // 收藏 / 历史 / 资料库（P7：全部落 `media_entries`⋈`media_versions`⋈
  // `user_data`，内存只留播放队列本身）

  Future<void> bootstrap() async {
    final base = _supportDirOverride ?? await getApplicationSupportDirectory();

    // P20 改名迁移（Lexinema）：旧身份 app.vidzer.vidzerClone 的支持目录
    // 一次性搬进新身份（同卷 rename 瞬时，媒体库/进度/日志/图片缓存全量
    // 保留）。判定标记是**新目录里有没有 lexinema.sqlite**——路径提供器会
    // 预创建新目录，按目录存在与否判断会永远跳过（P20 首版实测踩坑）。
    // 迁移失败静默按新装继续，下次启动再试。
    if (_supportDirOverride == null) {
      final legacy =
          Directory('${base.parent.path}/app.vidzer.vidzerClone');
      final hasData = [
        'lexinema.sqlite',
        'vidzer.sqlite',
      ].any((name) =>
          FileSystemEntity.typeSync('${base.path}/$name') !=
          FileSystemEntityType.notFound);
      final legacyDb = [
        'vidzer.sqlite',
        'lexinema.sqlite',
      ].any((name) =>
          FileSystemEntity.typeSync('${legacy.path}/$name') !=
          FileSystemEntityType.notFound);
      if (legacy.existsSync() && !hasData && legacyDb) {
        try {
          await for (final child in legacy.list()) {
            final target = '${base.path}/${child.path.split('/').last}';
            final t = FileSystemEntity.typeSync(target);
            if (t == FileSystemEntityType.file) {
              await File(target).delete();
            } else if (t == FileSystemEntityType.directory) {
              await Directory(target).delete(recursive: true);
            }
            await child.rename(target);
          }
          await legacy.delete(recursive: true);
        } catch (_) {
          // 占用/权限问题时保留旧目录，下次启动再试（不按半迁移状态覆盖）。
        }
      }
    }

    // P20.2 目录内工件改名（vidzer.sqlite → lexinema.sqlite、
    // vidzerImageCache* → lexinemaImageCache*、日志文件名前缀）——
    // 放在目录搬移之后，搬进来的旧名工件同样改名。
    if (_supportDirOverride == null) {
      await _renameLegacyArtifacts(base);
    }

    // 1) 观测面先起:日志 -> 库 -> 图片缓存 -> 偏好 -> 窗口位置。
    //    顺序与原版启动序列一致(日志首行 = Session started)。
    await _startObservability(base);

    // 播放缓存：目录建不出来时落 `Failed to configure the playback cache` 并退回直连。
    playbackCache = PlaybackCache();
    await playbackCache.configure(base);
    _playbackCacheReady = true;
    _syncPlaybackCachePolicy();
    // P7 一次性迁移：旧 JSON 文档存储（app.json / vocab.json）→ 关系表 +
    // defaults `source.*` 键 + keychain，迁完删除文件。文件不存在时是空操作。
    await _migrateLegacyJsonStores(base);
    // 并行读取 OpenSubtitles 凭据与非本地源密码，避免冷启动串行阻塞子进程。
    await Future.wait([
      _loadOsCredentials(),
      _loadSourcesFromDatabase(),
    ]);
    notifyListeners();
    // P13 收尾：keychain 命名对齐合并成单次 dump-keychain 并延后到首屏后执行；
    // 全部成功后写入一次性标记（不计入 SettingsStore.keys 57 键契约）。
    if (!settings.keychainMigratedV2) {
      unawaited(_runDeferredKeychainMigration());
    }
    // 1.1.1 多地址：多候选服务器源启动即探活（失败静默，单候选源不发请求），
    // 用户浏览前完成 gateway 切换；Plex 源在其 serverBase 惰性探活。
    unawaited(_resolveMultiAddressSources());
    // 服务器型源：启动即建 WebSocket（失败静默，不阻塞启动）。
    unawaited(connectServerWebSockets());
    // P5：App 菜单 + 打开文件通道（测试/无通道环境静默跳过）。
    _setupP5Channels();
    // P6-刮削：启动把残留队列跑完（原版 `scrapeStartupProvider`）+ 尺寸回填。
    unawaited(_scrapeStartup());
  }

  /// 1.1.1 多地址：为配置了多候选/首选地址的 Emby/Jellyfin 源探活并切换
  /// gateway 根。全部连不上只落日志（浏览时再走统一契约错误）。
  Future<void> _resolveMultiAddressSources() async {
    for (final cfg in sourceConfigs) {
      if (!isServerSourceKind(cfg.kind)) continue;
      if (cfg.kind == SourceKind.plex) continue; // Plex 在 serverBase 惰性探活
      final plan = decodePlexConnections(
          cfg.extra['connectionsJson'] as String?);
      if (plan.ordered.length <= 1 && plan.preferred == null) continue;
      try {
        await (sourceInstance(cfg.id) as JellyfinEmbySource).resolveAddress();
      } catch (e) {
        log.warn('lexinema.sources',
            'source=${cfg.id} Failed to probe source addresses: $e');
      }
    }
  }

  /// 更新一个源配置（源编辑对话框）：替换内存列表、同步表/defaults 并通知。
  Future<void> updateSourceConfig(SourceConfig updated) async {
    final index =
        sourceConfigs.indexWhere((cfg) => cfg.id == updated.id);
    if (index < 0) return;
    sourceConfigs[index] = updated;
    // 实例若已存在，重建（gateway base/令牌等随之刷新）。
    _sourceInstances.remove(updated.id);
    mediaServers.remove(updated.id);
    await _syncSourcesToDatabase();
    notifyListeners();
  }

  /// P6-刮削启动：先重置崩溃残留的 `running`，再跑到队列清空 + 尺寸回填。
  Future<void> _scrapeStartup() async {
    try {
      scrapeQueue.resetStaleRunning();
      var summary = await scrapeRunner.runOnce();
      while (summary.total > 0) {
        summary = await scrapeRunner.runOnce();
      }
      await _backfillSizes();
    } catch (_) {
      // 网络未就绪等情况：任务留在队列里，下次启动/扫描再跑。
    }
  }

  Future<void> _backfillSizes() async {
    try {
      var filled = await sizeBackfill.runOnce();
      // 只要有成功回填就继续；探测恒失败的行不会再被计数，循环终止。
      while (filled > 0) {
        filled = await sizeBackfill.runOnce();
      }
    } catch (_) {}
  }

  void _setupP5Channels() {
    menuChannel = AppMenuChannel();
    menuChannel.onAction = _onMenuAction;
    openFiles = OpenFilesChannel();
    unawaited(() async {
      try {
        await menuChannel.setMenu(AppMenuDefinition.orig);
      } on PlatformException {
        // 非 macOS / 无 Runner 环境
      } on MissingPluginException {
        // 同上
      }
      try {
        await openFiles.attach(handleOpenedFiles);
      } on PlatformException {
        // 同上
      } on MissingPluginException {
        // 同上
      }
    }());
  }

  /// App 菜单自定义动作：`Settings…` → 打开设置窗口（900×820 独立窗口，
  /// 原版 AX 实测）；`Check for Updates…` → 打开更新窗口并走更新状态机。
  void _onMenuAction(String id) {
    switch (id) {
      case 'settings':
        unawaited(windowHost.openSettings());
      case 'checkUpdates':
        unawaited(checkForUpdatesInteractive());
    }
  }

  /// 交互式「检查更新」：先开更新窗口（原版 `widgets/updates/update_window`），
  /// 窗口经 `UpdateService`（ChangeNotifier）实时呈现 checking → 结论。
  Future<void> checkForUpdatesInteractive() async {
    await windowHost.openUpdateWindow();
    await updates.checkForUpdates();
  }

  /// LaunchServices 打开的文件：可播放的入队即播；其余忽略（原版精确行为
  /// 无日志证据，D5）。
  Future<void> handleOpenedFiles(List<String> paths) async {
    final playable = playableFiles(paths);
    if (playable.isEmpty) return;
    final items = <QueueItem>[];
    for (final path in playable) {
      try {
        items.add(await makeQueueItem(
          key: 'open:$path',
          title: path.split(Platform.pathSeparator).last,
          target: StreamTarget(localPath: path),
          sourceId: localSourceIdForPath(path),
        ));
      } catch (_) {
        // 单个文件失败不影响其余。
      }
    }
    if (items.isEmpty) return;
    playNow(items);
    uiEvent.value = AppUiEvent('play', paths: playable);
  }

  /// P1:启动观测面 —— 日志、主库、图片缓存、偏好、窗口位置、设备标识、系统代理。
  ///
  /// 启动序列与原版逐行对齐（证据 `tools/vzcontract/snapshots/orig/logs/`）:
  /// ```
  /// [lexinema.app] Session started os=macos osVersion=… abi=… locale=… mode=release
  /// [lexinema.net] Applied proxy settings enabled=false usable=false requiresAuth=false
  /// ```
  /// 注意：原版在正常路径上**不**打 `[lexinema.db]`/`[lexinema.media]` 行，因此这里
  /// 只转发 `DbEvent.fallback`（legacy 兜底）这类异常。
  Future<void> _startObservability(Directory base) async {
    log = AppLog.start(base);

    // 偏好先起（窗口位置、设备标识都要用它），且它本身不产生日志。
    settings = await SettingsStore.open(secrets: _secrets);
    // 界面语言：偏好读出来就同步（首帧前生效，避免先闪中文再切英文）。
    applyAppLocale(settings.uiLanguage);

    // 首行必须是 Session started（原版实测的第一行）。
    sessionAbi = _abiName();
    sessionLocale = _localeName();
    sessionMode =
        kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug');
    sessionOsVersion = await _osVersionString();
    AppLog.i(
      'lexinema.app',
      'Session started os=${Platform.operatingSystem} osVersion=$sessionOsVersion '
          'abi=$sessionAbi locale=$sessionLocale mode=$sessionMode',
    );

    // 第二行：系统代理（原版第二行）。
    systemProxy = await ProxyService().readSystemProxy();
    AppLog.i('lexinema.net', systemProxy.describe());

    // P2：用刚读到的系统代理装配客户端链与文件桥（1.2.1 支持动态系统/自定义/关闭代理）。
    mediaServerClients = MediaServerClients(
      proxy: systemProxy,
      proxyResolver: () => effectiveProxyFor(),
      log: log,
    );
    fileBridge = FileBridgeServer(log: log);
    mediaServers = MediaServerRegistry();

    // P5：更新器 + 遥测。原版启动序列里 update 两行紧跟在 Applied proxy
    // 之后（x.269 → x.392），遥测静默（只落键，不落日志）。
    updates = UpdateService(
      settings: settings,
      log: log,
      stagingDirOverride: p.join(base.path, 'updates', 'staging'),
      relaunch: () => _relaunchAfterUpdate(),
    );
    await updates.initialize();
    telemetry = TelemetryService(settings: settings);
    await telemetry.initialize();

    // 之后才是重件：主库 → 图片缓存 → 窗口位置 → 设备标识。
    _database = LexinemaDatabase.open(
      p.join(base.path, LexinemaDatabase.dbFileName),
      log: _dbLog,
    );
    _sourcesRepository = SourcesRepository(database);
    _externalSubtitles = ExternalSubtitlesRepository(database);
    _danmakuSelections = DanmakuSelectionsRepository(database);
    _trackSelections = TrackSelectionsRepository(database);
    _subtitleTrackLanguages = SubtitleTrackLanguagesRepository(database);
    mediaItemActions = MediaItemActions(
      favorites: RemoteFavoritesRepository(database),
      media: MediaRepository(database),
    );
    revealService = RevealInFileManager(log: log);
    favoriteService = FavoriteService(RemoteFavoritesRepository(database));
    playedService = PlayedService(MediaRepository(database));

    // P6-刮削：管线（TMDB 有 key 才接，未接则全部走文件名兜底）。
    mediaRepo = MediaRepository(database);
    _scrapeQueue = ScrapeQueueRepository(database);
    posterStore = PosterStore(base);
    sizeProbe = const DefaultVideoSizeProbe();
    sizeBackfill = VideoSizeBackfill(
      media: mediaRepo,
      probe: sizeProbe,
      resolve: _resolveSizeProbeTarget,
    );
    _rebuildScraperPipeline();

    // P4：学习层（词典/翻译/TTS）。HTTP 走同一代理 + 陈旧重试链，
    // 但不挂脱敏日志层（原版没有 lexinema.learning 的请求行证据）。
    _learningCache = LearningCacheRepository(database);
    tts = MicrosoftTts(log: log);
    translator = SubtitleTranslator(
      repository: learningCache,
      client: mediaServerClients.create(
          subsystem: MicrosoftTts.subsystem, logged: false),
      log: log,
    );
    dictionary = DictionaryService(
      repository: learningCache,
      client: DictionaryClient(
          client: mediaServerClients.create(
              subsystem: DictionaryService.subsystem, logged: false)),
      log: log,
    );
    translationPrefetch = SubtitleTranslationPrefetch(translator: translator);

    imageCache = ImageCacheService(
      supportDir: base,
      settings: settings,
      log: _dbLog,
    );
    await imageCache.open();

    windowPlacement = MainWindowPlacement(settings: settings);
    // 原版首启就落了 `window.main.placement`；没有记录时抓一次当前几何。
    if (!await windowPlacement.restore()) {
      await windowPlacement.captureAndSave();
    }

    await DeviceIdentityStore(settings).ensure();
  }

  /// 数据层日志策略：正常路径静默（与原版一致），只有 legacy 兜底才落一行。
  void _dbLog(String subsystem, String message, DbEvent event) {
    if (event == DbEvent.fallback) AppLog.w(subsystem, message);
  }

  /// 原生 `ProcessInfo.operatingSystemVersionString`(形如 `Version 15.8 (Build 24H23)`);
  /// 拿不到时退回 Dart 的 `Platform.operatingSystemVersion`。
  Future<String> _osVersionString() async {
    try {
      final value = await MethodChannelPrefs().osVersion();
      if (value != null && value.isNotEmpty) return value;
    } catch (_) {
      // 通道不可用(测试/非 macOS)
    }
    return Platform.operatingSystemVersion;
  }

  /// `abi=` 字段：原版实测 `macos_x64`。
  ///
  /// `Abi.toString()` 就是 `dart --version` 里的「on」部分，形如
  /// `macos_x64` / `ios_arm64`，正好是契约形态，无需再映射。
  String _abiName() => Abi.current().toString();

  /// `locale=` 字段：原版实测 `zh-Hans-CN`（BCP-47，用连字符）。
  ///
  /// Dart 的 `Platform.localeName` 给的是 POSIX 形态 `zh_Hans_CN`（下划线），
  /// 直接打会与原版差两个字符，这里统一成 BCP-47。
  /// `locale=` 字段标准化（POSIX `zh_Hans_CN` → BCP-47 `zh-Hans-CN`）。
  static String normalizeLocale(String posix) => posix.replaceAll('_', '-');

  String _localeName() => normalizeLocale(Platform.localeName);

  /// P7：`sources` 表 + defaults `source.*` 键 + keychain 三处拼装出
  /// [sourceConfigs]（app.json 退役后的唯一装配点）。
  ///
  /// * 表行 → 类型/名称/地址/排序；`credential_ref`（`source:<配置id>`）反解出
  ///   稳定配置 id——队列键、`sourceRowIds` 映射、keychain 账户都靠它跨启动稳定。
  /// * `source.credentials.<id>`（defaults）→ 用户名；keychain → 密码；
  ///   `source.session.<id>`（defaults，JSON）→ `extra`（服务器会话与连接参数）。
  Future<void> _loadOsCredentials() async {
    final values = await Future.wait([
      _secrets.read(_accOsApiKey),
      _secrets.read(_accOsUsername),
      _secrets.read(_accOsPassword),
    ]);
    osApiKey = values[0] ?? '';
    osUsername = values[1] ?? '';
    osPassword = values[2] ?? '';
  }

  Future<void> _runDeferredKeychainMigration() async {
    try {
      final ok = await _secrets.migrateAllLegacy();
      if (ok && !_disposed) {
        await settings.setKeychainMigratedV2(true);
      }
    } catch (_) {
      // 迁移或标记落盘失败静默，下次启动再试（不阻塞首屏且不抛未捕获异步异常）。
    }
  }

  Future<void> _loadSourcesFromDatabase() async {
    final repo = sourcesRepository;
    final loaded = <SourceConfig>[];
    final pending = <({
      int rowId,
      String configId,
      SourceKind kind,
      String name,
      String address,
      String username,
      Map<String, dynamic> extra,
      String? remoteUserId,
      bool patchedRef,
    })>[];
    final passwordFutures = <Future<String?>>[];
    sourceRowIds.clear();
    for (final row in repo.all()) {
      final rowId = row.id;
      if (rowId == null) continue;
      var configId = _sourceConfigIdFor(row.credentialRef);
      var patchedRef = false;
      if (configId == null) {
        // 历史行没有 credential_ref：按行 id 造一个并回写。
        configId = 'src-$rowId';
        repo.update(row.copyWith(credentialRef: 'source:$configId'));
        patchedRef = true;
      }
      final kind = sourceKindFromString(row.type);
      final address = row.localPath ?? row.baseUrl ?? '';
      final username =
          (settings.raw('$_prefSourceCredentials$configId') as String?) ?? '';
      final extra = _decodeSessionExtra(configId);
      // 连接候选：`connections_json` 列是权威（1.1.1 契约）；会话键里没有时
      // 以列回填，保证 Plex 多地址跨启动可用。
      if (row.connectionsJson != null &&
          row.connectionsJson!.isNotEmpty &&
          extra['connectionsJson'] == null) {
        extra['connectionsJson'] = row.connectionsJson;
      }
      pending.add((
        rowId: rowId,
        configId: configId,
        kind: kind,
        name: row.name,
        address: address,
        username: username,
        extra: extra,
        remoteUserId: row.remoteUserId,
        patchedRef: patchedRef,
      ));
      // 本地源没有密码，跳过拉起 /usr/bin/security 子进程；其余源并行读取。
      passwordFutures.add(kind == SourceKind.local
          ? Future<String?>.value('')
          : _secrets.read(_accSourcePassword(configId)));
    }
    final passwords = await Future.wait(passwordFutures);
    for (var i = 0; i < pending.length; i++) {
      final item = pending[i];
      loaded.add(SourceConfig(
        id: item.configId,
        kind: item.kind,
        name: item.name,
        address: item.address,
        username: item.username,
        password: passwords[i] ?? '',
        extra: item.extra,
      ));
      sourceRowIds[item.configId] = item.rowId;
      // 表里缺 remote_user_id 而会话里有（老数据）：顺手补列。
      if (!item.patchedRef &&
          item.remoteUserId == null &&
          item.extra['userId'] is String &&
          isServerSourceKind(item.kind)) {
        final row = repo.byId(item.rowId);
        if (row != null) {
          repo.update(
              row.copyWith(remoteUserId: item.extra['userId'] as String));
        }
      }
    }
    sourceConfigs
      ..clear()
      ..addAll(loaded);
  }

  /// `source:<id>` → `id`；其他形态返回 null。
  static String? _sourceConfigIdFor(String? credentialRef) {
    if (credentialRef == null || !credentialRef.startsWith('source:')) {
      return null;
    }
    final id = credentialRef.substring('source:'.length);
    return id.isEmpty ? null : id;
  }

  /// 读 `source.session.<id>`（JSON 值容错解析）。
  Map<String, dynamic> _decodeSessionExtra(String configId) {
    final raw = settings.raw('$_prefSourceSession$configId');
    if (raw is! String || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return {};
  }

  /// 源的非表字段落 defaults：`source.credentials.<id>` = 用户名、
  /// `source.session.<id>` = extra（JSON）。空值删键，不留脏键。
  Future<void> _writeSourceKeys(SourceConfig cfg) async {
    final credKey = '$_prefSourceCredentials${cfg.id}';
    if (cfg.username.isEmpty) {
      await settings.removeValue(credKey);
    } else {
      await settings.setValue(credKey, cfg.username);
    }
    final sessionKey = '$_prefSourceSession${cfg.id}';
    if (cfg.extra.isEmpty) {
      await settings.removeValue(sessionKey);
    } else {
      await settings.setValue(sessionKey, jsonEncode(cfg.extra));
    }
  }

  Future<void> _clearSourceKeys(String configId) async {
    await settings.removeValue('$_prefSourceCredentials$configId');
    await settings.removeValue('$_prefSourceSession$configId');
  }

  Future<void> _syncSourcesChain = Future<void>.value();
  int _localSourceSeq = 0;

  String _nextLocalSourceId() =>
      'local-${DateTime.now().microsecondsSinceEpoch}-${_localSourceSeq++}';

  /// 把 `sourceConfigs` 同步进 `sources` 表（配置 id 存 `credential_ref`，
  /// 行 id 映射只在内存）；表里多余的源会被删掉(级联清队列/偏好)。
  ///
  /// **串行化 + 同步事务**：避免并发调用跨 `await` 交错清空 `sourceRowIds`
  /// 误删源行并触发 `ON DELETE CASCADE`。Keychain 写入置于事务提交之后。
  ///
  /// **孤儿行认领**：没有 `credential_ref`（或解析不出配置 id）的行——例如
  /// 测试/外部工具直接种的行——就地生成配置并回写 ref，绝不误删（认领规则
  /// 与 [_loadSourcesFromDatabase] 一致：`src-<行id>`）。
  Future<void> _syncSourcesToDatabase() {
    final next = _syncSourcesChain
        .catchError((_) {})
        .then((_) => _syncSourcesToDatabaseLocked());
    _syncSourcesChain = next;
    return next;
  }

  Future<void> _syncSourcesToDatabaseLocked() async {
    final repo = sourcesRepository;
    final rawDb = database.raw;
    final List<SourceConfig> configsToWrite;
    rawDb.execute('BEGIN');
    try {
      for (final row in repo.all()) {
        final rowId = row.id;
        if (rowId == null) continue;
        final id = _sourceConfigIdFor(row.credentialRef);
        if (id != null) continue; // 已有 ref：upsert/删除逻辑按映射处理
        final configId = 'src-$rowId';
        final patched = row.copyWith(credentialRef: 'source:$configId');
        repo.update(patched);
        if (!sourceConfigs.any((cfg) => cfg.id == configId)) {
          sourceConfigs.add(SourceConfig(
            id: configId,
            kind: sourceKindFromString(row.type),
            name: row.name,
            address: row.localPath ?? row.baseUrl ?? '',
            username:
                (settings.raw('$_prefSourceCredentials$configId') as String?) ??
                    '',
            extra: _decodeSessionExtra(configId),
          ));
        }
        sourceRowIds[configId] = rowId;
      }
      // 行 id 映射按 credential_ref 重建（删掉已不存在的配置）。
      sourceRowIds.clear();
      for (final row in repo.all()) {
        final id = _sourceConfigIdFor(row.credentialRef);
        if (id != null && sourceConfigs.any((cfg) => cfg.id == id)) {
          sourceRowIds[id] = row.id!;
        }
      }
      for (var i = 0; i < sourceConfigs.length; i++) {
        final cfg = sourceConfigs[i];
        final row = SourceRow(
          type: sourceKindWire(cfg.kind),
          name: cfg.name,
          baseUrl: cfg.address.isEmpty ? null : cfg.address,
          localPath: cfg.kind == SourceKind.local ? cfg.address : null,
          credentialRef: 'source:${cfg.id}',
          remoteUserId: isServerSourceKind(cfg.kind)
              ? cfg.extra['userId']?.toString()
              : null,
          connectionsJson: cfg.extra['connectionsJson'] as String?,
          sortOrder: i,
        );
        final existingId = sourceRowIds[cfg.id];
        if (existingId is int && repo.byId(existingId) != null) {
          repo.update(row.copyWith(id: existingId));
        } else {
          sourceRowIds[cfg.id] = repo.insert(row);
        }
      }
      final live = sourceRowIds.values.toSet();
      for (final row in repo.all()) {
        if (row.id != null && !live.contains(row.id)) repo.delete(row.id!);
      }
      rawDb.execute('COMMIT');
      configsToWrite = List<SourceConfig>.of(sourceConfigs);
    } catch (_) {
      try {
        rawDb.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
    for (final cfg in configsToWrite) {
      await _writeSourceKeys(cfg);
    }
  }

  /// P20.2：目录内旧命名工件 → 新命名（幂等：新名已存在则跳过）。
  Future<void> _renameLegacyArtifacts(Directory base) async {
    if (_supportDirOverride != null) return;
    final pairs = <String, String>{
      'vidzer.sqlite': 'lexinema.sqlite',
      'vidzerImageCache.db': 'lexinemaImageCache.db',
      'vidzerImageCache': 'lexinemaImageCache',
    };
    for (final entry in pairs.entries) {
      final from = '${base.path}/${entry.key}';
      final to = '${base.path}/${entry.value}';
      final tFrom = FileSystemEntity.typeSync(from);
      final tTo = FileSystemEntity.typeSync(to);
      if (tFrom != FileSystemEntityType.notFound &&
          tTo == FileSystemEntityType.notFound) {
        try {
          tFrom == FileSystemEntityType.directory
              ? await Directory(from).rename(to)
              : await File(from).rename(to);
        } catch (_) {}
      }
    }
    final logs = Directory('${base.path}/logs');
    if (logs.existsSync()) {
      try {
        await for (final f in logs.list()) {
          final name = f.path.split('/').last;
          if (name.startsWith('vidzer-')) {
            await f.rename(
                '${logs.path}/lexinema-${name.substring('vidzer-'.length)}');
          }
        }
      } catch (_) {}
    }
  }

  /// P7 一次性迁移：`app.json` / `vocab.json`（JSON 文档存储时代的残留）→
  /// 关系表 + defaults + keychain，迁完删除文件。文件不存在时是空操作。
  Future<void> _migrateLegacyJsonStores(Directory base) async {
    final appFile = File(p.join(base.path, 'app.json'));
    if (!await appFile.exists()) return;
    Map<String, dynamic> doc;
    try {
      doc = (jsonDecode(await appFile.readAsString()) as Map)
          .cast<String, dynamic>();
    } catch (_) {
      // 损坏的 JSON 无从迁移：按遗留垃圾删除（原版布局没有这个文件）。
      await appFile.delete();
      return;
    }
    // a) 明文凭据 → keychain（含 osUsername；P7 前它在 JSON 里）。
    await _migrateValue(doc, 'osApiKey', _accOsApiKey);
    await _migrateValue(doc, 'osPassword', _accOsPassword);
    await _migrateValue(doc, 'osUsername', _accOsUsername);
    // b) tmdbKey → `tmdb.apiKey`（defaults，AOT 串池键）。
    final legacyTmdbKey = (doc['tmdbKey'] ?? '') as String;
    if (legacyTmdbKey.isNotEmpty && settings.tmdbApiKey == null) {
      await settings.setTmdbApiKey(legacyTmdbKey);
    }
    // c) 三项旧设置 → 原版偏好键（已有键不覆盖）。
    await _migratePref(doc, 'learningMode', SettingsStore.keyLearningEnabled);
    await _migratePref(doc, 'showSkipIntro', SettingsStore.keySkipIntro);
    await _migratePref(
        doc, 'playerFillWindow', SettingsStore.keyAdaptAspectRatio);
    // d) 源列表：先按表加载既有映射，JSON 源 upsert 进表 + defaults 键，
    //    密码已在 keychain（b 步前的形态密码留空）。
    final srcs = (doc['sources'] ?? []) as List;
    if (srcs.isNotEmpty) {
      await _loadSourcesFromDatabase();
      for (final s in srcs) {
        final m = (s as Map).cast<String, dynamic>();
        final legacy = SourceConfig.fromJson(m);
        final existing = sourceConfigs.where((c) => c.id == legacy.id);
        if (existing.isEmpty) {
          sourceConfigs.add(SourceConfig(
            id: legacy.id,
            kind: legacy.kind,
            name: legacy.name,
            address: legacy.address,
            username: legacy.username,
            password:
                await _secrets.read(_accSourcePassword(legacy.id)) ?? '',
            extra: legacy.extra,
          ));
        } else {
          // 既有行只补空字段（表/键为准，避免旧值回写覆盖新状态）。
          final cfg = existing.first;
          cfg.username = cfg.username.isEmpty ? legacy.username : cfg.username;
          cfg.extra = {...legacy.extra, ...cfg.extra};
        }
      }
      await _syncSourcesToDatabase();
      // 不清空内存映射——(e)/(f) 的迁移要用；bootstrap 随后还会
      // `_loadSourcesFromDatabase()` 重装一遍（幂等）。
    }
    // e) `library` 列表 → 按父目录归组建本地源并入 `scrape_queue`。
    await _migrateLibraryToQueue(doc);
    // f) history / favorites → media_entries ⋈ media_versions ⋈ user_data。
    //    依赖 d) 建好的源映射，放在源迁移之后。
    await _migrateHistoryFavorites(doc);
    // g) vocab.json → dictionary_cache（word: 前缀键）。
    await _migrateVocabStore(base);
    // 全部迁完：删除两个 JSON 文件（原版布局没有它们）。
    await appFile.delete();
    final vocabFile = File(p.join(base.path, 'vocab.json'));
    if (await vocabFile.exists()) await vocabFile.delete();
    // tmdbKey 若有迁移，管线在 _startObservability 里按「无 key」装配过，重建。
    if (legacyTmdbKey.isNotEmpty && tmdbKey == legacyTmdbKey) {
      _rebuildScraperPipeline();
    }
  }

  /// 旧 `history`/`favorites` JSON → 库行。历史只建行（旧 JSON 没有播放
  /// 位置，无从恢复进度）；收藏在建行后翻 `user_data.favorite`。
  Future<void> _migrateHistoryFavorites(Map<String, dynamic> doc) async {
    for (final e in (doc['history'] ?? []) as List) {
      final m = (e as Map).cast<String, dynamic>();
      final key = m['key'] as String?;
      if (key == null) continue;
      ensureMediaRowsForQueueItem(QueueItem(
        key: key,
        title: (m['title'] ?? '') as String,
        target: StreamTarget(localPath: m['localPath'] as String?),
        posterUrl: m['posterUrl'] as String?,
        sourceId: m['sourceId'] as String?,
        remoteItemId: m['remoteItemId'] as String?,
      ));
    }
    final fav = (doc['favorites'] ?? {}) as Map;
    for (final entry in fav.entries) {
      final f = (entry.value as Map).cast<String, dynamic>();
      final versionId = ensureMediaRowsForQueueItem(QueueItem(
        key: entry.key.toString(),
        title: (f['title'] ?? '') as String,
        target: StreamTarget(localPath: f['localPath'] as String?),
        posterUrl: f['posterUrl'] as String?,
      ));
      final entryId = _entryIdOf(versionId);
      if (entryId != null) mediaRepo.setFavorite(entryId, true);
    }
    doc.remove('history');
    doc.remove('favorites');
  }

  /// 旧 `vocab.json` → `dictionary_cache`（`word:` 前缀键，VocabStore 的
  /// 新存储形态；与裸词键的查词缓存互不覆盖）。
  Future<void> _migrateVocabStore(Directory base) async {
    final vocabFile = File(p.join(base.path, 'vocab.json'));
    if (!await vocabFile.exists()) return;
    try {
      final doc =
          (jsonDecode(await vocabFile.readAsString()) as Map).cast<String, dynamic>();
      for (final e in (doc['entries'] ?? []) as List) {
        final m = (e as Map).cast<String, dynamic>();
        final word = (m['word'] ?? '') as String;
        if (word.isEmpty) continue;
        final addedAt =
            DateTime.tryParse((m['addedAt'] ?? '') as String) ?? DateTime.now();
        learningCache.putDictionaryEntry(
          cacheKey: 'word:${word.toLowerCase()}',
          entryJson: jsonEncode(m),
          fetchedAtMs: addedAt.millisecondsSinceEpoch,
        );
      }
    } catch (_) {
      // 损坏的 vocab.json：跳过内容，文件仍会在调用方删除。
    }
  }

  Future<void> _migrateValue(
      Map<String, dynamic> doc, String jsonKey, String account) async {
    final v = (doc[jsonKey] ?? '') as String;
    if (v.isEmpty) return;
    final existing = await _secrets.read(account);
    if (existing == null || existing.isEmpty) {
      await _secrets.write(account, v);
    }
    doc.remove(jsonKey);
  }

  Future<void> _migratePref(
      Map<String, dynamic> doc, String jsonKey, String prefKey) async {
    if (!doc.containsKey(jsonKey)) return;
    final value = doc[jsonKey];
    doc.remove(jsonKey);
    if (value == null || settings.raw(prefKey) != null) return;
    await settings.setValue(prefKey, value);
  }

  /// P6-刮削：重建管线（key 变化时）。
  void _rebuildScraperPipeline() {
    final key = tmdbKey;
    final scraper = key.isEmpty
        ? null
        : TmdbMediaScraper(HttpTmdbGateway(
            apiKey: key,
            client: mediaServerClients.create(
                subsystem: 'lexinema.scraper', logged: false),
          ));
    scraperPipeline = ScraperPipeline(
      media: mediaRepo,
      posters: posterStore,
      scraper: scraper,
    );
    scrapeRunner =
        ScrapeTaskRunner(queue: scrapeQueue, pipeline: scraperPipeline);
  }

  /// 尺寸探测目标解析（原版 `Failed to resolve playback for the size probe
  /// sourceId=` 的来源）：
  /// * 本地源：`remote_key` 即绝对路径；
  /// * Emby/Jellyfin：`streamUrl`（`api_key` 在查询串里，无需认证头）——
  ///   P7 收口「远端源尺寸探测」（服务器播放落库后才有行可探测）；
  /// * 其余（Plex/文件源/`series:` 壳行）解析不出，落契约告警后跳过。
  Future<SizeProbeTarget?> _resolveSizeProbeTarget(
      int sourceRowId, String remoteKey) async {
    final row = sourcesRepository.byId(sourceRowId);
    if (row == null) return null;
    if (row.type == 'local') {
      if (!File(remoteKey).existsSync()) return null;
      return SizeProbeTarget(url: remoteKey);
    }
    if (row.type == 'emby' || row.type == 'jellyfin') {
      if (remoteKey.startsWith('series:')) return null; // 壳行无可播内容
      final cfgId = sourceConfigIdForRow(sourceRowId);
      final src = cfgId == null ? null : sourceInstance(cfgId);
      if (src is! JellyfinEmbySource) return null;
      await src.ensureLogin();
      return SizeProbeTarget(url: src.gateway.streamUrl(remoteKey));
    }
    return null;
  }

  /// D2 收口：旧 JSON `library` 列表（本地扫描的直出结果）→ 按父目录归组，
  /// 建本地源并全部入 `scrape_queue`，迁完删除该键。
  Future<void> _migrateLibraryToQueue(Map<String, dynamic> doc) async {
    final entries = (doc['library'] ?? []) as List;
    if (entries.isEmpty) return;
    final byDir = <String, List<String>>{};
    for (final e in entries) {
      final m = (e as Map).cast<String, dynamic>();
      final path = m['localPath'] as String?;
      if (path == null || !File(path).existsSync()) continue;
      byDir.putIfAbsent(File(path).parent.path, () => []).add(path);
    }
    for (final dirPath in byDir.keys) {
      final rowId = await _ensureLocalSourceRow(dirPath);
      if (rowId == null) continue;
      for (final path in byDir[dirPath]!) {
        final stat = File(path).statSync();
        scrapeQueue.enqueue(
          sourceId: rowId,
          remoteKey: path,
          fileSize: stat.size,
          fileModifiedAt: stat.modified.toUtc().toIso8601String(),
        );
      }
    }
    doc.remove('library');
  }

  /// 目录 → 本地源（同目录复用既有源），返回 `sources` 表行 id。
  Future<int?> _ensureLocalSourceRow(String dirPath) async {
    final existing = sourceConfigs
        .where((s) => s.kind == SourceKind.local && s.address == dirPath)
        .firstOrNull;
    final id = existing?.id ?? _nextLocalSourceId();
    if (existing == null) {
      await addSource(SourceConfig(
        id: id,
        kind: SourceKind.local,
        name: p.basename(dirPath),
        address: dirPath,
      ));
    }
    return sourceRowIds[id];
  }

  /// 扫描本地文件夹 → 入 `scrape_queue` → 跑刮削 → 尺寸回填。
  /// 入口在「文件源」页(原版视频页头只有刷新按钮)。
  Future<int> scanLocalLibrary() async {
    final dirPath = await getDirectoryPath(confirmButtonText: S.selectMediaFolder);
    if (dirPath == null) return 0;
    final rowId = await _ensureLocalSourceRow(dirPath);
    if (rowId == null) return 0;
    const exts = {
      '.mp4',
      '.mkv',
      '.avi',
      '.mov',
      '.webm',
      '.ts',
      '.m4v',
      '.wmv',
      '.flv',
    };
    var count = 0;
    await for (final e
        in Directory(dirPath).list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      if (!exts.contains(p.extension(e.path).toLowerCase())) continue;
      final stat = await e.stat();
      scrapeQueue.enqueue(
        sourceId: rowId,
        remoteKey: e.path,
        fileSize: stat.size,
        fileModifiedAt: stat.modified.toUtc().toIso8601String(),
      );
      count++;
    }
    // 跑完整条队列（指纹没变且已 done 的任务不会重复刮）。
    var summary = await scrapeRunner.runOnce();
    while (summary.total > 0) {
      summary = await scrapeRunner.runOnce();
    }
    unawaited(_backfillSizes());
    notifyListeners();
    return count;
  }

  /// 媒体库（`media_entries` ⋈ `media_versions` ⋈ `user_data`）——P7 起涵盖
  /// 刮削入库、服务器播放、打开文件三条通道。
  /// `watching` = 有进度且未看完的条目（「继续观看」）；`favorite` = 收藏。
  /// 剧集行是「壳」（无自有版本），点击时经 [playbackQueueFor] 展开成集列表。
  List<QueueItem> libraryItems(
      {bool watching = false, bool favorite = false, int limit = 500}) {
    final sourcesById = {
      for (final s in sourcesRepository.all())
        if (s.id != null) s.id!: s,
    };
    final rowIdToCfgId = {
      for (final e in sourceRowIds.entries) e.value: e.key,
    };
    final out = <QueueItem>[];
    for (final row
        in mediaRepo.libraryRows(watching: watching, favorite: favorite, limit: limit)) {
      final poster = _posterPathFor(row.posterRef);
      if (row.kind == 'series') {
        out.add(QueueItem(
          key: 'dbseries:${row.entryId}',
          title: row.title,
          target: const StreamTarget(),
          posterUrl: poster,
          entryKind: 'series',
        ));
        continue;
      }
      final versionId = row.versionId;
      final sourceId = row.sourceId;
      final remoteKey = row.remoteKey;
      if (versionId == null || sourceId == null || remoteKey == null) continue;
      final src = sourcesById[sourceId];
      if (src == null) continue;
      final cfgId = rowIdToCfgId[sourceId];
      out.add(QueueItem(
        key: 'db:$versionId',
        title: row.title,
        target: _targetForSourceRow(src, remoteKey),
        posterUrl: poster,
        sourceId: cfgId,
        remoteItemId: isServerSourceKind(sourceKindFromString(src.type))
            ? remoteKey
            : null,
        entryKind: row.kind,
        sourceType: src.type,
        year: row.year,
        overview: row.overview,
        startPosition: row.positionMs > 0 && !row.played
            ? Duration(milliseconds: row.positionMs)
            : null,
      ));
    }
    return out;
  }

  /// 收藏页数据源（P7：`user_data.favorite = 1` 的条目）。
  List<QueueItem> favoriteItems() => libraryItems(favorite: true, limit: 200);

  /// 海报引用 → 可展示路径：刮削落盘的 poster store 引用解析成文件路径，
  /// 服务器条目存的就是图片 URL，原样返回。
  String? _posterPathFor(String? posterRef) {
    if (posterRef == null || posterRef.isEmpty) return null;
    if (posterRef.startsWith('http://') || posterRef.startsWith('https://')) {
      return posterRef;
    }
    return posterStore.resolve(posterRef)?.path;
  }

  /// 库条目的播放目标：本地源 remote_key 即绝对路径；服务器/文件源给出
  /// 占位目标，点击时由 [prepareForReplay] 现场重建直链（避免存易失效 URL）。
  StreamTarget _targetForSourceRow(SourceRow src, String remoteKey) {
    if (src.type == 'local') return StreamTarget(localPath: remoteKey);
    return const StreamTarget();
  }

  /// 播放卡片点击 → 实际播放队列：剧集壳（`dbseries:<id>`）展开为整剧集列表
  /// （第一集带续播进度）；其余条目走 [prepareForReplay] 重建。
  Future<List<QueueItem>> playbackQueueFor(QueueItem it) async {
    if (it.key.startsWith('dbseries:')) {
      final id = int.tryParse(it.key.substring('dbseries:'.length));
      if (id == null) return const [];
      final sourcesById = {
        for (final s in sourcesRepository.all())
          if (s.id != null) s.id!: s,
      };
      final rowIdToCfgId = {
        for (final e in sourceRowIds.entries) e.value: e.key,
      };
      final items = <QueueItem>[];
      for (final row in mediaRepo.episodePlaybackRowsOf(id)) {
        final versionId = row.versionId;
        final sourceId = row.sourceId;
        final remoteKey = row.remoteKey;
        if (versionId == null || sourceId == null || remoteKey == null) {
          continue;
        }
        final src = sourcesById[sourceId];
        if (src == null) continue;
        final server = isServerSourceKind(sourceKindFromString(src.type));
        items.add(QueueItem(
          key: 'db:$versionId',
          title: row.title,
          target: _targetForSourceRow(src, remoteKey),
          posterUrl: it.posterUrl,
          sourceId: rowIdToCfgId[sourceId],
          remoteItemId: server ? remoteKey : null,
          startPosition: items.isEmpty && row.positionMs > 0 && !row.played
              ? Duration(milliseconds: row.positionMs)
              : null,
        ));
      }
      return items;
    }
    return [await prepareForReplay(it)];
  }

  /// 外挂字幕登记（sidecar/手动选择；同路径去重）。
  void registerExternalSubtitle({
    required int sourceId,
    required String remoteKey,
    required String path,
    required String origin,
    String language = '',
    String? title,
  }) {
    final repo = _externalSubtitles;
    if (repo == null) return;
    if (repo.existsPath(sourceId, remoteKey, path)) return;
    repo.add(
      sourceId: sourceId,
      remoteKey: remoteKey,
      path: path,
      origin: origin,
      language: language,
      title: title ?? path.split('/').last,
    );
  }

  // ---------- 弹幕选集（1.2.0 `danmaku_selections`） ----------

  DanmakuSelectionsRepository? _danmakuSelections;
  DanmakuSelectionsRepository get danmakuSelections => _danmakuSelections!;

  /// 读某媒体文件记住的弹幕选集（`(source_id, remote_key)` 主键）。
  DanmakuSelection? danmakuSelectionFor(int sourceId, String remoteKey) =>
      _danmakuSelections?.forMedia(sourceId, remoteKey);

  /// 记住选集（覆盖）；失败落原版契约日志
  /// `Failed to save danmaku selection`。
  void saveDanmakuSelection(DanmakuSelection selection) {
    final repo = _danmakuSelections;
    if (repo == null) return;
    if (!repo.save(selection)) {
      AppLog.w('lexinema.danmaku', 'Failed to save danmaku selection');
    }
  }

  /// 改弹幕时间偏移；失败落 `Failed to save danmaku offset`。
  void saveDanmakuOffset(int sourceId, String remoteKey, int offsetMs) {
    final repo = _danmakuSelections;
    if (repo == null) return;
    if (!repo.saveOffset(sourceId, remoteKey, offsetMs)) {
      AppLog.w('lexinema.danmaku', 'Failed to save danmaku offset');
    }
  }

  /// 删除选集；失败落 `Failed to remove danmaku selection`。
  void removeDanmakuSelection(int sourceId, String remoteKey) {
    final repo = _danmakuSelections;
    if (repo == null) return;
    if (!repo.remove(sourceId, remoteKey)) {
      AppLog.w('lexinema.danmaku', 'Failed to remove danmaku selection');
    }
  }

  /// 某个媒体文件已登记的外挂字幕（字幕菜单可列）。
  List<ExternalSubtitle> externalSubtitlesFor(int sourceId, String remoteKey) =>
      _externalSubtitles?.forMedia(sourceId, remoteKey) ?? const [];

  /// P7：把一次播放落到 `media_entries` ⋈ `media_versions`（幂等），
  /// 返回版本行 id。三条通道：
  /// * 服务器条目（`<源id>:<条目id>`，带 [QueueItem.remoteItemId]）——
  ///   剧集建 `series` 壳父行，元数据取自目录源播放路径带入的字段；
  /// * 文件源条目（`<源id>:<路径>`）与打开文件（`open:<路径>`）——
  ///   `movie` 兜底行；打开文件按父目录自动建本地源（与扫描同口径）。
  /// `db:`/`dbseries:` 键已是库行，返回 null。
  int? ensureMediaRowsForQueueItem(QueueItem it) {
    final key = it.key;
    if (key.startsWith('db:') || key.startsWith('dbseries:')) return null;

    int? sourceRowId;
    String remoteKey;
    var kind = 'movie';
    if (key.startsWith('open:')) {
      final path = key.substring('open:'.length);
      final rowId = _localRowIdForFile(path);
      if (rowId == null) return null;
      sourceRowId = rowId;
      remoteKey = path;
    } else {
      final colon = key.indexOf(':');
      if (colon <= 0) return null;
      final cfgId = key.substring(0, colon);
      final rest = key.substring(colon + 1);
      final rowId = sourceRowIds[cfgId];
      if (rowId == null) return null;
      sourceRowId = rowId;
      remoteKey = rest;
      final srcRow = sourcesRepository.byId(rowId);
      if (srcRow != null && isServerSourceKind(sourceKindFromString(srcRow.type))) {
        // 服务器条目：remote_key 即条目 id；Episode 落剧集归属。
        switch (it.entryKind) {
          case 'Episode':
          case 'episode':
            kind = 'episode';
          case 'Series':
          case 'series':
            kind = 'series';
          default:
            kind = 'movie';
        }
      }
    }

    // 幂等：先按 (source_id, remote_key) 找既有版本。
    final existing = mediaRepo.versionFor(sourceRowId, remoteKey);
    if (existing != null) {
      _maybeEnrichEntry(existing.entryId, it);
      return existing.id;
    }

    int? parentEntryId;
    if (kind == 'episode') {
      final series = it.seriesId == null ? null : _ensureSeriesShell(
          sourceRowId, it.seriesId!, it.seriesName ?? it.title);
      parentEntryId = series;
    }
    final entryId = mediaRepo.insertEntry(EntryRow(
      kind: kind,
      title: it.title,
      year: it.year,
      overview: it.overview,
      posterRef: it.posterUrl,
      parentEntryId: parentEntryId,
      indexNumber: it.episodeNumber,
    ));
    return mediaRepo.upsertVersion(VersionRow(
      entryId: entryId,
      sourceId: sourceRowId,
      remoteKey: remoteKey,
      container: _containerOf(it),
    ));
  }

  /// 服务器剧集条目的 `series` 壳。幂等锚点 = 该源下 remote_key 为
  /// `series:<id>` 的版本行——壳行本体无可播内容，但挂一条版本行后，
  /// 同一部剧的第二集播放能找回同一个壳。壳行宽高记 **0**（不是 NULL），
  /// 尺寸回填的 `versionsMissingVideoSize` 只挑 NULL，壳行不会反复进探测。
  int? _ensureSeriesShell(int sourceRowId, String seriesId, String title) {
    final remoteKey = 'series:$seriesId';
    final existing = mediaRepo.versionFor(sourceRowId, remoteKey);
    if (existing != null) return existing.entryId;
    final entryId =
        mediaRepo.insertEntry(EntryRow(kind: 'series', title: title));
    mediaRepo.insertVersion(VersionRow(
      entryId: entryId,
      sourceId: sourceRowId,
      remoteKey: remoteKey,
      width: 0,
      height: 0,
    ));
    return entryId;
  }

  /// 既有条目元数据为空时补齐（后续播放带来更全的目录元数据）。
  void _maybeEnrichEntry(int entryId, QueueItem it) {
    final entry = mediaRepo.entryById(entryId);
    if (entry == null) return;
    if ((entry.overview ?? '').isEmpty && it.overview != null) {
      mediaRepo.updateEntryMetadata(entryId, overview: it.overview);
    }
    if ((entry.posterRef ?? '').isEmpty && it.posterUrl != null) {
      mediaRepo.updateEntryMetadata(entryId, posterRef: it.posterUrl);
    }
  }

  String? _containerOf(QueueItem it) {
    final ref = it.target.localPath ?? it.target.url ?? '';
    final dot = ref.lastIndexOf('.');
    if (dot < 0 || dot + 1 >= ref.length) return null;
    final ext = ref.substring(dot + 1).toLowerCase();
    const known = {'mp4', 'mkv', 'avi', 'mov', 'webm', 'ts', 'm2ts', 'flv',
        'wmv', 'mpg', 'mpeg', 'm4v', 'ogv'};
    return known.contains(ext) ? ext : null;
  }

  /// 打开文件的父目录 → 本地源行 id：命中既有源用既有（最长前缀），
  /// 否则建一个（与「扫描媒体文件夹」同口径，保证 user_data 有 FK 落点）。
  int? _localRowIdForFile(String path) {
    final cfgId = localSourceIdForPath(path);
    final existing = cfgId == null ? null : sourceRowIds[cfgId];
    if (existing != null) return existing;
    final parent = File(path).parent.path;
    final ensured = _ensureLocalSourceRowSync(parent);
    return ensured;
  }

  /// [File.parent]/同步版目录建源（不写 defaults：目录路径进表即可）。
  int? _ensureLocalSourceRowSync(String dirPath) {
    final existing = sourceConfigs
        .where((s) => s.kind == SourceKind.local && s.address == dirPath)
        .firstOrNull;
    if (existing != null) return sourceRowIds[existing.id];
    final id = _nextLocalSourceId();
    final cfg = SourceConfig(
      id: id,
      kind: SourceKind.local,
      name: p.basename(dirPath),
      address: dirPath,
    );
    sourceConfigs.add(cfg);
    _sourceInstances.remove(id);
    final rowId = sourcesRepository.insert(SourceRow(
      type: sourceKindWire(SourceKind.local),
      name: cfg.name,
      localPath: dirPath,
      credentialRef: 'source:$id',
      sortOrder: sourceConfigs.length - 1,
    ));
    sourceRowIds[id] = rowId;
    return rowId;
  }

  /// 播放进度落 `user_data`（P7 全键：`db:` 直查版本；`open:`/`<源id>:<键>`
  /// 先保证版本行存在——播放开始时 [ensureMediaRowsForQueueItem] 已建）。
  void recordLocalPosition(String queueKey, Duration position,
      {required bool finished}) {
    int? versionId;
    if (queueKey.startsWith('db:')) {
      versionId = int.tryParse(queueKey.substring(3));
    } else if (queueKey.startsWith('open:')) {
      final path = queueKey.substring('open:'.length);
      final rowId = sourceRowIds[localSourceIdForPath(path) ?? ''];
      versionId = rowId == null ? null : mediaRepo.versionFor(rowId, path)?.id;
    } else {
      final colon = queueKey.indexOf(':');
      if (colon > 0) {
        final rowId = sourceRowIds[queueKey.substring(0, colon)];
        versionId = rowId == null
            ? null
            : mediaRepo.versionFor(rowId, queueKey.substring(colon + 1))?.id;
      }
    }
    if (versionId == null) return;
    mediaRepo.recordVersionPosition(versionId, position.inMilliseconds,
        finished: finished);
  }

  /// 重放入口：目标 URL 是进程内缓存路由（重启后必失效）或占位目标时按
  /// `media_versions` 重建——服务器条目走目录源直链重开，文件源走
  /// `openEntry`（bridge），本地直接给路径。无事可修则原样返回。
  Future<QueueItem> prepareForReplay(QueueItem it) async {
    final url = it.target.url ?? '';
    final stale = url.contains('/lexinema_mpv_cache/') ||
        url.contains('/lexinema_media_cache/') ||
        url.contains('/bridge/');
    final hasLiveTarget = it.target.localPath != null ||
        (url.isNotEmpty && !stale);
    if (hasLiveTarget) return it;
    try {
      // db: 行——版本表里取 remote_key 与源行。
      if (it.key.startsWith('db:')) {
        final vid = int.tryParse(it.key.substring(3));
        final version = vid == null ? null : mediaRepo.versionById(vid);
        if (version == null) return it;
        return (await _rebuildFromVersion(
                it, version.sourceId, version.remoteKey)) ??
            it;
      }
      if (it.key.startsWith('open:')) {
        final path = it.key.substring('open:'.length);
        return QueueItem(
          key: it.key,
          title: it.title,
          target: StreamTarget(localPath: path),
          posterUrl: it.posterUrl,
          sourceId: localSourceIdForPath(path),
          startPosition: it.startPosition,
        );
      }
      final colon = it.key.indexOf(':');
      if (colon > 0) {
        final rowId = sourceRowIds[it.key.substring(0, colon)];
        if (rowId == null) return it;
        return (await _rebuildFromVersion(
                it, rowId, it.key.substring(colon + 1))) ??
            it;
      }
    } catch (_) {
      // 重建失败（服务器不可达等）：原样返回，播放器报它的错。
    }
    return it;
  }

  /// 版本行 → 可播目标。服务器源走登录态直链；文件源走 openEntry（bridge）；
  /// 本地源 remote_key 即路径。
  Future<QueueItem?> _rebuildFromVersion(
      QueueItem it, int sourceRowId, String remoteKey) async {
    final row = sourcesRepository.byId(sourceRowId);
    if (row == null) return null;
    final cfgId = sourceConfigIdForRow(sourceRowId);
    final kind = sourceKindFromString(row.type);
    if (kind == SourceKind.local) {
      return QueueItem(
        key: it.key,
        title: it.title,
        target: StreamTarget(localPath: remoteKey),
        posterUrl: it.posterUrl,
        sourceId: cfgId,
        startPosition: it.startPosition,
      );
    }
    if (isServerSourceKind(kind)) {
      final src = cfgId == null ? null : sourceInstance(cfgId);
      if (src is JellyfinEmbySource) {
        await src.ensureLogin();
        return QueueItem(
          key: it.key,
          title: it.title,
          target: StreamTarget(
            url: src.gateway.streamUrl(remoteKey),
            headers: {'X-Emby-Token': src.gateway.session?.accessToken ?? ''},
          ),
          posterUrl: it.posterUrl,
          sourceId: cfgId,
          remoteItemId: remoteKey,
          startPosition: it.startPosition,
        );
      }
      return null; // Plex 重放通道未接线（D5）
    }
    // 文件源（smb/nfs/webdav/ftp/remote_files）：按路径 openEntry。
    final src = cfgId == null ? null : sourceInstance(cfgId);
    if (src == null) return null;
    final target = await src.openEntry(RemoteEntry(
      path: remoteKey,
      name: p.basename(remoteKey),
      isDir: false,
    ));
    return QueueItem(
      key: it.key,
      title: it.title,
      target: target,
      posterUrl: it.posterUrl,
      sourceId: cfgId,
      startPosition: it.startPosition,
    );
  }

  List<QueueItem> searchLibrary(String query) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return const [];
    return libraryItems(limit: 500)
        .where((it) => it.title.toLowerCase().contains(q))
        .toList();
  }

  // ---------- 设置 ----------
  /// OpenSubtitles 凭据/tmdbKey → keychain/defaults；defaultSpeed 是会话内
  /// 状态（原版偏好契约没有倍速键，不持久化，重启回 1.0）。
  Future<void> updateSettings({
    String? tmdbKey,
    String? osApiKey,
    String? osUsername,
    String? osPassword,
    bool? learningMode,
    double? defaultSpeed,
  }) async {
    if (osApiKey != null && osApiKey != this.osApiKey) {
      await _secrets.write(_accOsApiKey, osApiKey);
    }
    if (osPassword != null && osPassword != this.osPassword) {
      await _secrets.write(_accOsPassword, osPassword);
    }
    if (osUsername != null && osUsername != this.osUsername) {
      await _secrets.write(_accOsUsername, osUsername);
    }
    if (tmdbKey != null && tmdbKey != this.tmdbKey) {
      // 原版 `tmdb.apiKey` 键（AOT `TmdbApiKeyStore`）。
      await settings.setTmdbApiKey(tmdbKey);
      _rebuildScraperPipeline();
    }
    this.osApiKey = osApiKey ?? this.osApiKey;
    this.osUsername = osUsername ?? this.osUsername;
    this.osPassword = osPassword ?? this.osPassword;
    if (learningMode != null) await settings.setLearningEnabled(learningMode);
    this.defaultSpeed = defaultSpeed ?? this.defaultSpeed;
    notifyListeners();
  }

  // ---------- 源管理 ----------
  Future<void> addSource(SourceConfig cfg) async {
    await _secrets.write(_accSourcePassword(cfg.id), cfg.password);
    sourceConfigs.removeWhere((s) => s.id == cfg.id);
    sourceConfigs.add(cfg);
    _sourceInstances.remove(cfg.id);
    mediaServers.remove(cfg.id);
    await _syncSourcesToDatabase();
    AppLog.i('lexinema.sources', 'Saved ${sourceConfigs.length} source(s)');
    notifyListeners();
  }

  Future<void> removeSource(String id) async {
    await _secrets.delete(_accSourcePassword(id));
    await _clearSourceKeys(id);
    sourceConfigs.removeWhere((s) => s.id == id);
    _sourceInstances.remove(id);
    mediaServers.remove(id);
    await _syncSourcesToDatabase();
    AppLog.i('lexinema.sources', 'Saved ${sourceConfigs.length} source(s)');
    notifyListeners();
  }

  MediaSource? sourceInstance(String id) {
    final cfg = sourceConfigs.where((s) => s.id == id).firstOrNull;
    if (cfg == null) return null;
    return _sourceInstances.putIfAbsent(id, () {
      final source = _buildSource(cfg);
      // 服务器型源登记进注册表，统一登录态判断。
      if (isServerSourceKind(cfg.kind)) mediaServers.register(id, source);
      return source;
    });
  }

  /// 1.2.1：根据应用级代理模式与单源覆盖模式计算生效的 [ProxySettings]。
  ProxySettings effectiveProxyFor({SourceProxyMode? sourceOverride}) {
    final effectiveMode = switch (sourceOverride) {
      null || SourceProxyMode.follow => settings.proxyMode,
      SourceProxyMode.system => ProxyMode.system,
      SourceProxyMode.custom => ProxyMode.custom,
      SourceProxyMode.off => ProxyMode.off,
    };
    switch (effectiveMode) {
      case ProxyMode.off:
        return const ProxySettings(enabled: false);
      case ProxyMode.system:
        return systemProxy;
      case ProxyMode.custom:
        final host = settings.proxyHost.trim();
        final port = settings.proxyPort;
        final user = settings.proxyUsername.trim();
        return ProxySettings(
          enabled: host.isNotEmpty && port > 0,
          host: host,
          port: port,
          username: user,
          requiresAuth: user.isNotEmpty,
        );
    }
  }

  /// 1.2.0：判断服务器地址是否为局域网地址（只有局域网服务器才保持实时 WebSocket 推送）。
  static bool isLanServerUrl(String rawUrl) {
    final uri = Uri.tryParse(
        rawUrl.contains('://') ? rawUrl : 'http://$rawUrl');
    final host = uri?.host.toLowerCase() ?? '';
    if (host.isEmpty) return false;
    if (host == 'localhost' ||
        host == '::1' ||
        host.endsWith('.local') ||
        host.endsWith('.lan')) {
      return true;
    }
    final parts = host.split('.');
    if (parts.length == 4) {
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      if (a != null && b != null) {
        if (a == 10 || a == 127) return true;
        if (a == 192 && b == 168) return true;
        if (a == 172 && b >= 16 && b <= 31) return true;
      }
    }
    if (host.startsWith('fe80:') ||
        host.startsWith('fc') ||
        host.startsWith('fd')) {
      return true;
    }
    return false;
  }

  MediaSource _buildSource(SourceConfig cfg) {
    final sourceProxy =
        SourceProxyMode.fromWire(cfg.extra['proxyMode']?.toString());
    switch (cfg.kind) {
      case SourceKind.local:
        return LocalSource(cfg);
      case SourceKind.webdav:
        return WebDavSource(cfg);
      case SourceKind.ftp:
        return FtpSource(cfg);
      case SourceKind.smb:
        return SmbSource(cfg, bridge: fileBridge, log: log);
      case SourceKind.nfs:
        return NfsSource(cfg, bridge: fileBridge, log: log);
      case SourceKind.emby:
      case SourceKind.jellyfin:
        // 子系统按源类型分开：emby→lexinema.source.emby，jellyfin→lexinema.source.jellyfin
        // （原版动态日志实测两者并存）。
        return JellyfinEmbySource(
          cfg,
          client: mediaServerClients.create(
            subsystem: AppLog.source(cfg.kind.name),
            prefix: 'source=${cfg.id} ',
            proxyOverride: () =>
                effectiveProxyFor(sourceOverride: sourceProxy),
          ),
          log: log,
        );
      case SourceKind.plex:
        // 账户令牌通道（1.1.1 `source.account.<ref>`）：配置只存 accountRef。
        return PlexSource(
          cfg,
          client: mediaServerClients.create(
            subsystem: 'lexinema.source.plex',
            prefix: 'source=${cfg.id} ',
            proxyOverride: () =>
                effectiveProxyFor(sourceOverride: sourceProxy),
          ),
          log: log,
          accountTokenResolver: readAccountToken,
        );
      case SourceKind.remoteFiles:
        return RemoteFileSource(cfg);
    }
  }

  /// P2：为已配置的局域网服务器型源建立 WebSocket（1.2.0：仅局域网服务器保持实时推送）。
  Future<void> connectServerWebSockets() async {
    for (final cfg in sourceConfigs) {
      if (!isServerSourceKind(cfg.kind)) continue;
      if (!isLanServerUrl(cfg.address)) continue;
      final source = sourceInstance(cfg.id);
      try {
        if (source is JellyfinEmbySource) {
          await source.connectWebSocket();
          await _persistSession(source);
        } else if (source is PlexSource) {
          await source.connectWebSocket();
        }
      } catch (_) {
        // 源不可达：不落日志（与原版一致，只有连上才有一行）。
      }
    }
  }

  // ---------- Emby/Jellyfin 登录态 ----------

  /// 服务器源登录（Emby/Jellyfin）：成功后把会话写进源配置的 `extra`，
  /// 下次启动直接复用心跳，不再重复登录。
  ///
  /// 认证失败抛 `JellyfinAuthException`（契约文案：「登录被拒绝，请检查用户名和
  /// 密码。」/「登录已失效，请重新登录」）；网络不可达抛
  /// `SourceUnreachableException`。调用方（UI）据此提示。
  Future<void> loginSource(String id, {bool force = false}) async {
    final src = sourceInstance(id);
    if (src is JellyfinEmbySource) {
      // 多地址源先探活（1.1.1；单候选源空操作）。
      await src.resolveAddress();
      try {
        await src.ensureLogin(force: force);
      } finally {
        await _persistSession(src);
      }
    }
  }

  /// 该服务器源是否需要重新登录（认证失败后置位；登录成功清零）。
  bool sourceNeedsReauth(String id) => mediaServers.needsReauth(id);

  /// 退出登录：清掉内存会话与源配置里缓存的 token（未实例化时同样清理持久会话）。
  Future<void> signOutSource(String id) async {
    final cfg = sourceConfigs.where((c) => c.id == id).firstOrNull;
    if (cfg == null) return;
    final src = _sourceInstances[id];
    if (src is JellyfinEmbySource) {
      src.signOut();
    } else if (!isServerSourceKind(cfg.kind) || cfg.kind == SourceKind.plex) {
      return;
    }
    cfg.extra = Map<String, dynamic>.from(cfg.extra)
      ..remove('accessToken')
      ..remove('userId')
      ..remove('userName')
      ..remove('isAdministrator');
    if (src != null && !identical(src.config, cfg)) {
      src.config.extra = Map<String, dynamic>.from(cfg.extra);
    }
    // 表里的 remote_user_id 一并清掉；会话键已随 extra 清空而删除。
    final rowId = sourceRowIds[id];
    final row = rowId == null ? null : sourcesRepository.byId(rowId);
    if (row != null &&
        (row.remoteUserId != null || row.connectionsJson != null)) {
      // needs_reauth 置位 + 清 remote_user_id；connections_json 保留
      // （多地址候选是连接配置，不属于会话）。
      sourcesRepository.update(SourceRow(
        id: row.id,
        type: row.type,
        name: row.name,
        baseUrl: row.baseUrl,
        localPath: row.localPath,
        localPathsJson: row.localPathsJson,
        credentialRef: row.credentialRef,
        remoteUserId: null,
        needsReauth: true,
        enabled: row.enabled,
        showInSidebar: row.showInSidebar,
        sortOrder: row.sortOrder,
        connectionsJson: row.connectionsJson,
        createdAt: row.createdAt,
      ));
    }
    await _writeSourceKeys(cfg);
    notifyListeners();
  }

  /// 会话写回源配置（`extra`）并落 defaults `source.session.<id>` 键。
  /// 若会话字段与已落盘内容完全一致则跳过写盘与 `notifyListeners()`，避免
  /// 每次进入媒体库/详情页触发无意义的全局路由树重建。
  Future<void> _persistSession(JellyfinEmbySource src) async {
    final extra = src.sessionExtra();
    if (extra.isEmpty) return;
    var changed = false;
    for (final entry in extra.entries) {
      if (src.config.extra[entry.key] != entry.value) {
        changed = true;
        break;
      }
    }
    if (!changed) return;
    src.config.extra = {...src.config.extra, ...extra};
    await _writeSourceKeys(src.config);
    notifyListeners();
  }

  // ---------- 播放 ----------
  void playNow(List<QueueItem> items, {int index = 0}) {
    queue
      ..clear()
      ..addAll(items);
    queueIndex = index;
    playToken++;
    _pushHistory(items.isEmpty ? null : items[index]);
    notifyListeners();
  }

  void enqueue(List<QueueItem> items) {
    queue.addAll(items);
    notifyListeners();
  }

  void jumpTo(int index) {
    if (index < 0 || index >= queue.length) return;
    queueIndex = index;
    playToken++;
    _pushHistory(queue[index]);
    notifyListeners();
  }

  /// 播放器内部自动切集(播放列表自然前进)时同步索引:
  /// 不 bump playToken(避免整段重开);P7 起也落库行(幂等 upsert,
  /// 自动前进的集同样要有 `media_versions` 行,进度才落得进 `user_data`)。
  void syncQueueIndex(int index) {
    if (index < 0 || index >= queue.length) return;
    if (queueIndex == index) return;
    queueIndex = index;
    _pushHistory(queue[index]);
    notifyListeners();
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= queue.length) return;
    queue.removeAt(index);
    if (index < queueIndex) {
      queueIndex--;
    } else if (index == queueIndex) {
      queueIndex = queueIndex.clamp(-1, queue.length - 1);
    }
    notifyListeners();
  }

  void _pushHistory(QueueItem? it) {
    if (it == null) return;
    // P7：历史 = `media_entries`⋈`media_versions` 行（幂等），不再有 JSON 列表。
    ensureMediaRowsForQueueItem(it);
  }

  // ---------- 收藏 ----------
  /// P7：收藏按队列键分派——
  /// * `db:`/`dbseries:` → `user_data.favorite`；
  /// * 服务器条目（`<源id>:<条目id>` 且能拿到源实例）→ 服务端权威
  ///   （[MediaItemActions.toggleFavorite]）+ `remote_favorites` 镜像 +
  ///   本地行的 `user_data.favorite`；
  /// * `open:`/文件源条目 → 先确保库行（[ensureMediaRowsForQueueItem]）
  ///   再落 `user_data.favorite`。
  bool isFavorite(String key) {
    final entryId = _favoriteEntryId(key);
    if (entryId != null) return mediaRepo.userData(entryId).favorite;
    final server = _serverFavoriteKey(key);
    if (server != null) {
      return favoriteService.isFavorite(server.$1, server.$2);
    }
    return false;
  }

  /// 键 → （服务器源行 id, 条目 id）；服务器收藏镜像的查询形态。
  (int, String)? _serverFavoriteKey(String key) {
    if (key.startsWith('db:') || key.startsWith('dbseries:') ||
        key.startsWith('open:')) {
      return null;
    }
    final colon = key.indexOf(':');
    if (colon <= 0) return null;
    final rowId = sourceRowIds[key.substring(0, colon)];
    if (rowId == null) return null;
    final row = sourcesRepository.byId(rowId);
    if (row == null ||
        !isServerSourceKind(sourceKindFromString(row.type))) {
      return null;
    }
    return (rowId, key.substring(colon + 1));
  }

  /// 键 → entry id（`db:` 版本行 / `dbseries:` 壳行 / 其余经版本行反查）。
  int? _favoriteEntryId(String key) {
    if (key.startsWith('db:')) {
      final vid = int.tryParse(key.substring(3));
      final version = vid == null ? null : mediaRepo.versionById(vid);
      return version?.entryId;
    }
    if (key.startsWith('dbseries:')) {
      return int.tryParse(key.substring('dbseries:'.length));
    }
    final server = _serverFavoriteKey(key);
    if (server != null) {
      return mediaRepo.versionFor(server.$1, server.$2)?.entryId;
    }
    if (key.startsWith('open:')) {
      final path = key.substring('open:'.length);
      final cfgId = localSourceIdForPath(path);
      final rowId = cfgId == null ? null : sourceRowIds[cfgId];
      return rowId == null ? null : mediaRepo.versionFor(rowId, path)?.entryId;
    }
    return null;
  }

  Future<void> toggleFavorite(QueueItem it) async {
    final targetFavorite = !isFavorite(it.key);
    // 服务器条目：服务端权威（失败不动本地，避免分叉）。
    final server = _serverFavoriteKey(it.key);
    if (server != null) {
      final cfgId = it.sourceId ?? sourceConfigIdForRow(server.$1);
      final src = cfgId == null ? null : sourceInstance(cfgId);
      if (src is JellyfinEmbySource) {
        await mediaItemActions.toggleFavorite(
          source: src,
          sourceRowId: server.$1,
          itemId: server.$2,
          favorite: targetFavorite,
        );
      }
    }
    // 本地行（db:/dbseries:/open:/文件源条目）：先确保行存在再同步 favorite。
    var entryId = _favoriteEntryId(it.key);
    entryId ??= _entryIdOf(ensureMediaRowsForQueueItem(it));
    if (entryId != null) {
      mediaRepo.setFavorite(entryId, targetFavorite);
    }
    notifyListeners();
  }

  int? _entryIdOf(int? versionId) =>
      versionId == null ? null : mediaRepo.versionById(versionId)?.entryId;

  /// 收藏页条目（P7：`user_data.favorite = 1` 的库行）。
  List<QueueItem> favoritesList() => favoriteItems();

  /// P7 #7 收口：`remote_favorites` 镜像里「从未播放过、没有库行」的服务器
  /// 条目就地收养——拉详情建 entry/version（含剧集壳），favorite=1，之后
  /// 收藏页的同步查询路径自然能看到（此前这些条目因无标题而不可渲染）。
  /// 离线/条目已删的镜像留待下次；收藏页打开与刷新时调用。
  Future<void> adoptRemoteFavoriteMirrors() async {
    var changed = false;
    for (final cfg in sourceConfigs) {
      if (cfg.kind != SourceKind.emby && cfg.kind != SourceKind.jellyfin) {
        continue;
      }
      final rowId = sourceRowIds[cfg.id];
      if (rowId == null) continue;
      final src = sourceInstance(cfg.id);
      if (src is! JellyfinEmbySource) continue;
      for (final remoteKey in favoriteService.repository.keys(rowId)) {
        if (remoteKey.startsWith(RemoteFavoritesRepository.tombstonePrefix)) {
          continue;
        }
        if (mediaRepo.versionFor(rowId, remoteKey) != null) continue;
        try {
          final detail = await src.itemDetail(remoteKey);
          if (detail == null) continue;
          final item = detail.item;
          final it = QueueItem(
            key: '${cfg.id}:$remoteKey',
            title: item.title,
            target: StreamTarget(url: item.streamRef, headers: item.headers),
            posterUrl: item.posterUrl,
            sourceId: cfg.id,
            remoteItemId: remoteKey,
            entryKind: item.type,
            year: item.year,
            overview: item.overview,
            seriesId: item.seriesId,
            seriesName: item.seriesName,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
          );
          final entryId = _entryIdOf(ensureMediaRowsForQueueItem(it));
          if (entryId != null) mediaRepo.setFavorite(entryId, true);
          changed = true;
        } catch (_) {
          continue;
        }
      }
    }
    if (changed) notifyListeners();
  }

  /// 把任意播放目标转成可播放的 QueueItem:
  /// 远程 HTTP 系 → 注册到缓存代理;本地/FTP → 直接给 mpv。
  /// [sourceId]/[remoteItemId] 由目录源(Emby/Jellyfin)播放路径传入,
  /// 用于播放进度上报。
  Future<QueueItem> makeQueueItem({
    required String key,
    required String title,
    required StreamTarget target,
    String? posterUrl,
    String? sourceId,
    String? remoteItemId,
    Duration? startPosition,
    String? entryKind,
    int? year,
    String? overview,
    String? seriesId,
    String? seriesName,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if (target.isLocal) {
      return QueueItem(
          key: key,
          title: title,
          target: target,
          posterUrl: posterUrl,
          sourceId: sourceId,
          remoteItemId: remoteItemId,
          startPosition: startPosition,
          entryKind: entryKind,
          year: year,
          overview: overview,
          seriesId: seriesId,
          seriesName: seriesName,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber);
    }
    final url = target.url ?? '';
    if (url.startsWith('ftp://')) {
      return QueueItem(
          key: key,
          title: title,
          target: target,
          posterUrl: posterUrl,
          sourceId: sourceId,
          remoteItemId: remoteItemId,
          startPosition: startPosition,
          entryKind: entryKind,
          year: year,
          overview: overview,
          seriesId: seriesId,
          seriesName: seriesName,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber);
    }
    final opened = playbackCache.openMpv(target);
    if (opened.throughCache) {
      // 等起播预热把**总长**探好再交队列项：这段时间正好是"点了播放 →
      // 播放器窗口出现"，mpv 一打开就拿到 Content-Length，省掉 Emby 那
      // 0.4–1.4s 的 307 往返（真机起播慢的大头之一）。数据块预取不等。
      // 上限 3s：上游再慢也不能把"点播放"卡成无响应，超时就按原路直开。
      await playbackCache.warmupReady
          .timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    return QueueItem(
      key: key,
      title: title,
      target: StreamTarget(url: opened.url),
      posterUrl: posterUrl,
      sourceId: sourceId,
      remoteItemId: remoteItemId,
      throughCache: opened.throughCache,
      startPosition: startPosition,
      entryKind: entryKind,
      year: year,
      overview: overview,
      seriesId: seriesId,
      seriesName: seriesName,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
  }

  /// 播放缓存策略随设置变化（cacheMode × 学习模式）。
  void _syncPlaybackCachePolicy() {
    playbackCache.policy = MpvCachePolicy.fromSettings(
      cacheMode: settings.cacheMode,
      learningMode: learningMode,
    );
  }

  /// `cache-dir`（mpv 磁盘缓存目录）。
  String get playbackCacheDir => playbackCache.store.directory.path;

  // ---------- 「设置 → 通用 → 存储」的占用统计 ----------

  /// 图片缓存占用（`lexinemaImageCache/` 目录 + `lexinemaImageCache.db` 的 cacheObject 行）。
  int get imageCacheBytes => imageCache.totalBytes;

  /// 图片缓存条目数。
  int get imageCacheCount => imageCache.count;

  /// 日志目录占用（`logs/` 下全部文件，含轮转文件）。
  int get logBytes =>
      AppLog.instance?.sink
          .listLogs()
          .fold<int>(0, (sum, file) => sum + file.lengthSync()) ??
      0;

  /// 原版「通用 → 存储 → 日志 → 打开目录」。
  Future<bool> openLogFolder() async =>
      await AppLog.instance?.openLogFolder() ?? false;

  /// 原版「通用 → 存储 → 图片缓存 → 清除缓存」。
  Future<void> clearImageCache() => imageCache.clear();
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// 文件名工具:同名字幕自动发现(对应 playback/sidecar_subtitles.dart)。
Future<List<String>> findSidecarSubtitles(String videoPath) async {
  final dir = File(videoPath).parent;
  final stem = p.basenameWithoutExtension(videoPath);
  if (!await dir.exists()) return const [];
  const exts = {'.srt', '.ass', '.ssa', '.vtt'};
  final out = <String>[];
  await for (final e in dir.list(followLinks: false)) {
    if (e is! File) continue;
    final ext = p.extension(e.path).toLowerCase();
    if (!exts.contains(ext)) continue;
    final name = p.basenameWithoutExtension(e.path).toLowerCase();
    if (name == stem.toLowerCase() ||
        name.startsWith('${stem.toLowerCase()}.')) {
      out.add(e.path);
    }
  }
  return out;
}

Future<Directory> appSupportDir() async => getApplicationSupportDirectory();

/// 一条 UI 事件（App 菜单动作 / 打开文件）。[detail] 携带附加信息
/// （如检查更新结论）；每次事件都是新实例，保证 ValueNotifier 必通知。
class AppUiEvent {
  const AppUiEvent(this.type, {this.detail = '', this.paths = const []});
  final String type;
  final String detail;
  final List<String> paths;
}

/// 服务器片段获取的路由：按 `QueueItem.sourceId` 找到源实例，Emby/Jellyfin
/// 走 [MediaSegmentsProvider]（官方 API → IntroSkipper 插件 → 标记章节），
/// 其他源（Plex/文件型）没有服务器片段面，返回空。
class _ServerSegmentsRouter implements ServerSegmentsFetcher {
  _ServerSegmentsRouter(this._app);

  final AppState _app;

  @override
  Future<List<MediaSegment>> fetch({
    required String sourceId,
    required String itemId,
  }) async {
    final provider = _providerFor(sourceId);
    if (provider == null) return const [];
    return provider.fetch(itemId);
  }

  @override
  Future<MediaSegmentLookupIdentity?> identity({
    required String sourceId,
    required String itemId,
  }) async {
    final provider = _providerFor(sourceId);
    if (provider == null) return null;
    final keys = await provider.lookupKeys(itemId);
    if (keys == null || !keys.hasAnyId) return null;
    return MediaSegmentLookupIdentity(
      imdbId: keys.imdbId,
      tmdbId: keys.tmdbId,
      tvdbId: keys.tvdbId,
    );
  }

  MediaSegmentsProvider? _providerFor(String? sourceId) {
    if (sourceId == null || sourceId.isEmpty) return null;
    final source = _app.sourceInstance(sourceId);
    if (source is JellyfinEmbySource) {
      return MediaSegmentsProvider(source.gateway);
    }
    return null;
  }
}

/// 更新安装收尾的重启（P13：`reconstructing` 之后原版直接重启进新会话）。
/// macOS 上 `open -n` 起新实例后当前进程退出；重启失败则停留在当前会话
/// （日志已记录 pendingBuild，下次启动按 lastInstallation 语义收尾）。
void _relaunchAfterUpdate() {
  try {
    final bundle = Platform.resolvedExecutable;
    final marker = bundle.indexOf('.app/');
    if (marker > 0) {
      Process.start('/usr/bin/open', <String>[
        '-n',
        bundle.substring(0, marker + 4),
      ]);
      exit(0);
    }
  } catch (_) {
    // 重启失败不打断当前会话。
  }
}
