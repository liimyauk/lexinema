/// 媒体服务器注册表 —— 对应原版 `services/media_server_registry.dart`。
///
/// 把「配置里的服务器源」与「内存中的 [MediaSource] 实例」对应起来，并统一
/// 认证型服务器（Emby/Jellyfin，以及同形的 Plex）的登录态语义：
/// 「是否已登录」「是否需要重新登录」「退出登录」。
///
/// 为什么需要它：服务器源会同时出现在**多个页面**（侧栏、内容页、搜索、
/// 收藏、详情页），各处都要判断「该不该提示重新登录」。集中在这里，避免每个
/// 页面各自 `is JellyfinEmbySource` 判断。
library;

import '../sources/media_source.dart';

/// 认证型媒体服务器能力（Emby/Jellyfin 实现；Plex 同形）。
///
/// 契约文案见 `contract/strings_zh_hc.txt`：
/// `登录已失效，请重新登录` / `登录被拒绝，请检查用户名和密码。` /
/// `此媒体源需要重新登录。`。
abstract class MediaServerAuth {
  /// 是否已有可用会话。
  bool get isLoggedIn;

  /// 无法静默恢复的认证失败（token 失效且无凭据、或被拒）。
  bool get needsReauth;

  /// 未登录则登录；[force] 强制重新登录。
  Future<void> ensureLogin({bool force});

  /// 清掉内存会话。
  void signOut();

  /// 会话字段（写回源配置用）。
  Map<String, dynamic> sessionExtra();
}

/// 注册表：`configId` → [MediaSource]。
class MediaServerRegistry {
  final Map<String, MediaSource> _byId = <String, MediaSource>{};

  /// 注册一个源实例（AppState 在 `_buildSource` 时调用）。
  void register(String sourceId, MediaSource source) => _byId[sourceId] = source;

  /// 源被删除/重建时移除。
  void remove(String sourceId) => _byId.remove(sourceId);

  void clear() => _byId.clear();

  /// 已注册的源实例（可能为 null：尚未实例化）。
  MediaSource? source(String sourceId) => _byId[sourceId];

  /// 认证能力（非认证型服务器返回 null）。
  MediaServerAuth? auth(String sourceId) {
    final s = _byId[sourceId];
    return s is MediaServerAuth ? s as MediaServerAuth : null;
  }

  bool isLoggedIn(String sourceId) => auth(sourceId)?.isLoggedIn ?? false;

  /// 是否需要重新登录（非认证型源恒 false）。
  bool needsReauth(String sourceId) => auth(sourceId)?.needsReauth ?? false;

  /// 已注册的源 id（顺序不保证）。
  List<String> get sourceIds => _byId.keys.toList(growable: false);
}
