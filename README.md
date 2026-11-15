# Lexinema

macOS 视频播放器：本地与媒体服务器（Emby/Jellyfin/Plex）统一管理、播放器内
取词学习（悬停查词/生词本/句子导航/字幕列表）、弹幕（dandanplay 协议，源可配置）、
片段跳过、Trickplay 进度预览、外挂/内封字幕与轨记忆。

## 功能面

- **媒体源**：本地 / SMB / FTP / WebDAV / NFS / Emby / Jellyfin / Plex，
  侧栏分组与每源显隐（偏好持久化）
- **首页**：我的媒体 / 继续观看 / 最近添加 / 接下来 / 收藏 横滑栏目 +
  库详情页（8 维度排序、动态筛选、滚动增量加载）
- **播放器**：mpv（media_kit）直连 + 播放缓存、BIF trickplay、进度条片段标记、
  跳过片头/片尾（按钮/自动）、键盘快捷键（空格/方向键/M/F/Esc）、
  小窗模式（还原钮）、播放列表/章节/字幕列表三抽屉、锚定设置面板
  （小窗/音量增强/画面比例/章节/播放模式）、上一集/下一集（同剧集按集号相邻）、
  字幕样式面板（字体颜色/背景/字号/位置/原始 ASS 样式）
- **学习**：字幕双行（原文+译文）、悬停查词（350ms 延时并暂停）、
  生词本 + TTS 发音、翻译预取
- **弹幕**：dandanplay 匹配/搜索/本地 XML 导入，选集记忆（`danmaku_selections`）、
  时间偏移、类型/彩色/屏蔽规则、简繁转换（内嵌字符表，不依赖服务端）
- **系统**：多窗口（设置/播放器/更新）、偏好逐键落 `NSUserDefaults`
  （键名与原版逐字对齐）、日志子系统可观测面

## 构建

```bash
flutter pub get
flutter analyze && flutter test
flutter build macos --release   # 产物 Lexinema.app（universal）
```

## 偏好键与数据

偏好域 `app.lexinema.lexinema`；支持目录
`~/Library/Application Support/app.lexinema.lexinema/`（媒体库 `lexinema.sqlite`、
图片缓存、日志、播放缓存）。

媒体库 schema 版本 `PRAGMA user_version = 9`（13 表 + 9 索引）。
