/// Emby/Jellyfin 兼容入口。
///
/// 真实实现已按原版模块树迁到 `sources/jellyfin/jellyfin_emby_source.dart`。
/// 本文件保留旧路径与 `EmbySource` 名称（P2 起 Emby/Jellyfin 合流为一个实现），
/// 让原有调用点（`state/app_state.dart`、`playback/playback_reporter.dart`、
/// 测试）无需大改，同时满足「模块树对齐」。
library;

import 'jellyfin/jellyfin_emby_source.dart';

export 'jellyfin/jellyfin_api_gateway.dart'
    show
        JellyfinApiGateway,
        JellyfinSession,
        CatalogItemData,
        CatalogViewData,
        CatalogFilters,
        JellyfinApiException;
export 'jellyfin/jellyfin_emby_source.dart'
    show JellyfinEmbySource, CatalogItemUser;
export 'jellyfin/jellyfin_websocket_service.dart'
    show JellyfinWebSocketService, JellyfinSocketMessage;

/// 旧名（P1 的最小 Emby 客户端）。等价于 [JellyfinEmbySource]。
typedef EmbySource = JellyfinEmbySource;
