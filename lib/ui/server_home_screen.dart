import 'package:flutter/material.dart';

import 'home_screen.dart';

/// 媒体服务器首页（已与聚合首页 [HomeScreen] 统一，锁定至指定服务器分支）。
class ServerHomeScreen extends StatelessWidget {
  const ServerHomeScreen({
    super.key,
    required this.sourceId,
    this.onCloseBranch,
    this.searchTrigger = 0,
  });

  final String sourceId;

  /// 回聚合首页（关掉服务器分支）。
  final VoidCallback? onCloseBranch;

  /// 由 `AppShell` 的全局 `⌘K` 递增，触发切换搜索 Tab 并聚焦输入框。
  final int searchTrigger;

  @override
  Widget build(BuildContext context) {
    return HomeScreen(
      lockedSourceId: sourceId,
      onCloseBranch: onCloseBranch,
      searchTrigger: searchTrigger,
    );
  }
}
