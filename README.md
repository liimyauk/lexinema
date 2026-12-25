# Lexinema

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
![Platform: macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-informational.svg)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange.svg)

原生 **Swift 6 + SwiftUI + AppKit** 打造的 macOS 媒体库与沉浸式视频播放器（**macOS 14.0+**，**Apple Silicon & Intel Universal**）。

支持本地文件夹与多协议远程媒体源、Emby / Jellyfin / Plex 媒体服务器聚合、原生 libmpv 硬件解码播放、双语字幕悬停查词与单句精听、高帧率弹幕渲染以及片头/片尾智能跳过。

---

## 核心特性

### 多协议媒体源与媒体服务器
- **多协议文件源**：支持本地文件夹、WebDAV、FTP、纯 Swift 零挂载 SMB2/3（NTLMv2 / SMB 3.1.1 加密与签名）、纯 Swift NFSv3（ONC-RPC / XDR）及本地 HTTP FileBridge。
- **媒体服务器聚合**：原生集成 Emby / Jellyfin / Plex（REST API + WebSocket 实时同步），支持多线路连接配置与进度双向同步。
- **灵活的侧栏管理**：侧栏按服务器与文件源分组折叠，支持子媒体库直达与单源显隐控制（偏好持久化）。

### 原生 macOS 界面体验
- **三种视觉风格**：液态玻璃（Liquid Glass）/ 毛玻璃（Frosted）/ 经典（Classic），自适应浅色与深色外观，支持自定义强调色。
- **双栏导航与全局搜索**：可折叠双栏布局与顶栏 `⌘K` 全局搜索胶囊，支持搜索历史记录与跨源检索。
- **可自定义首页**：轮播精选、「我的媒体」16:9 封面卡片、继续观看、最近添加、接下来、收藏等模块化布局，搭配库详情页多维排序与筛选。
- **流畅滚动与缓存**：内存 + 磁盘（SQLite）双层图像缓存，保证高帧率浏览体验。

### 沉浸式 libmpv 播放器
- **硬件加速渲染**：基于 libmpv 的 OpenGL/Metal 硬件解码渲染与 HDR 色调映射，搭配流式分块本地播放缓存（`MediaCacheServer`）。
- **无框影院控栏**：顶部极简双功能胶囊（窗口置顶 / 播放详情）与底部渐暗控制栏，支持边缘悬停唤出。
- **进度预览与章节**：支持 BIF Trickplay 与 FFmpeg 帧抓取缩略图预览、进度条章节/片段标记。
- **完整播放控制**：音轨与字幕轨记忆、片头/片尾跳过（提示 / 倒计时 / 自动）、音量增强、多倍速（0.5x–4.0x）、画中画（PiP）、同剧集上下集衔接以及播放列表 / 章节 / 字幕列表抽屉。

### 字幕与语言学习
- **字幕提取与编码识别**：支持外挂与内封字幕提取，集成 `uchardet` + FFmpeg 自动识别文本编码。
- **双语对照与预取**：原文 + 译文双行显示，支持 Lookahead 翻译预取与独立字幕样式配置（字体、颜色、背景、字号、缩放与原始 ASS 样式）。
- **悬停查词与精听**：悬停查词（350ms 延时自动暂停、移开恢复，集成 Bing 词典与本地 SQLite 词典缓存）、Edge TTS 朗读、单句前后导航及单句循环复读。

### 高帧率弹幕
- **多源弹幕接入**：支持 dandanplay 协议自动匹配/搜索与本地 XML 导入，持久化选集与偏移记忆（`danmaku_selections`）。
- **高性能轨道渲染**：支持 60/120fps 流畅滚动渲染、弹幕字号/透明度/区域/速度调节、时间偏移、类型/彩色/关键词屏蔽规则以及内置离线简繁转换字符表。

### 多窗口与系统集成
- **原生四窗口管理**：纯 AppKit 驱动主窗口、独立播放器、设置与更新检查窗口，支持窗口位置与尺寸记忆。
- **网络与安全**：应用级代理配置（跟随系统 / 关闭 / 自定义，支持按源覆盖），敏感凭据统一存储于 macOS Keychain。
- **可观测性**：按天轮转与自动脱敏的 28 个分模块日志子系统，便于排查播放与网络问题。

---

## 快捷键一览

### 应用全局
| 快捷键 | 功能 |
| :--- | :--- |
| `⌘K` | 快速搜索 |
| `⌘,` | 打开设置 |
| `⌃⌘F` | 切换窗口全屏 |

### 播放器控制
| 快捷键 | 功能 |
| :--- | :--- |
| `Space` | 播放 / 暂停 |
| `←` / `→` | 快退 / 快进 5 秒 |
| `↑` / `↓` | 调整音量 ±5% |
| `M` | 静音切换 |
| `F` | 切换全屏 |
| `Esc` | 退出全屏或关闭浮层 |
| `[` / `]` / `\` | 降速 / 加速 / 恢复 1.0x |
| `T` | 切换窗口置顶 |

### 字幕学习与版本
| 快捷键 | 功能 |
| :--- | :--- |
| `Shift+←` 或 `A` | 上一句字幕 |
| `Shift+→` 或 `D` | 下一句字幕 |
| `R` | 单句复读 |
| `Shift+T` | 显示 / 隐藏译文 |
| `Shift+V` | 切换视频版本 |

> 播放器键盘监听会在焦点位于文本输入框（如搜索框）时自动放行输入，并忽略携带 `⌘` / `⌃` / `⌥` 的组合键，避免影响系统菜单快捷键。

---

## 目录结构与模块架构

```text
.
├── App/
│   ├── Lexinema.xcodeproj/          # Xcode 16 macOS 应用工程
│   └── LexinemaApp/                 # AppKit 入口、四窗口托管、菜单栏与资源
│       ├── Assets.xcassets/         # 应用图标等资源目录
│       ├── AppMenuBuilder.swift
│       ├── Info.plist
│       ├── Lexinema.entitlements
│       ├── LexinemaDebug.entitlements
│       ├── LexinemaAppMain.swift
│       └── WindowHostController.swift
├── Packages/
│   └── LexinemaKit/                 # Swift 6 核心包（macOS 14.0+）
│       ├── Package.swift
│       ├── Sources/                 # 3 个 C Interop + 9 个 Swift 业务模块
│       └── Tests/                   # 9 个单元与契约测试目标
├── Scripts/
│   ├── app_icon/                    # AppIcon SVG 源文件与渲染脚本
│   ├── generate_xcode_project.rb    # 重新生成 Xcode 工程
│   ├── setup_frameworks.sh          # 获取/校验 18 个 Universal XCFramework 与头文件
│   ├── swift_test.sh                # 注入运行时 rpath 并执行 swift test
│   └── sync_l10n_from_arb.py        # 从 ARB 源文件生成双语本地化资源与 L10n.swift
├── Resources/
│   └── l10n/                        # app_en.arb / app_zh.arb 文本源（442 条消息）
├── Fixtures/                        # 契约测试、Schema 金标准与证据夹具
│   ├── contract/
│   ├── evidence/
│   └── snapshots/
├── Vendor/                          # gitignored：setup_frameworks.sh 拉取的二进制框架
│   └── Frameworks/                  # 18 个 Universal (arm64 + x86_64) XCFramework
├── LICENSE                          # GNU General Public License v3.0
└── README.md
```

### `LexinemaKit` 分层模块

| 层级 | 模块 | 职责 |
| :--- | :--- | :--- |
| C Interop | `CLibMPV` | libmpv C 头文件与模块映射（链接 `Mpv.xcframework`） |
| C Interop | `CUchardet` | 字符编码检测头文件与模块映射（链接 `Uchardet.xcframework`） |
| C Interop | `CLexinemaFrameGrabber` | FFmpeg 6.0 帧抓取与内封字幕提取（固定 SHA-256 头文件闭包） |
| 基础层 | `LexinemaCore` | 设置存储、Keychain、日志与脱敏、L10n（442 条中英双语）、代理与更新检查 |
| 基础层 | `LexinemaDatabase` | SQLite 数据库层（v9 schema、迁移链、图像缓存库） |
| 协议层 | `LexinemaSources` | Local、WebDAV、FTP、SMB2/3、NFSv3、FileBridge、Emby / Jellyfin / Plex 客户端 |
| 播放层 | `LexinemaPlayback` | libmpv 引擎封装、渲染图层、分块播放缓存、章节与 Trickplay |
| 业务层 | `LexinemaLearning` | 双语字幕解析与编码检测、Lookahead 翻译预取、Bing 词典与 Edge TTS |
| 业务层 | `LexinemaDanmaku` | dandanplay 协议、XML 导入、选集记忆、高帧率轨道渲染与简繁转换 |
| 业务层 | `LexinemaScraper` | 元数据刮削与媒体信息辅助 |
| 状态层 | `LexinemaState` | 应用全局状态、视图模型与异步调度 |
| 界面层 | `LexinemaUI` | SwiftUI + AppKit 混合界面、主题样式、首页、库详情、播放器与设置页 |

### 测试目标（9 个）

- `CInteropTests`
- `LexinemaCoreTests`
- `LexinemaDatabaseTests`
- `LexinemaSourcesTests`
- `LexinemaPlaybackTests`
- `LexinemaLearningTests`
- `LexinemaDanmakuTests`
- `LexinemaScraperTests`
- `LexinemaStateTests`

---

## 构建与测试

### 环境要求
- macOS **14.0+**
- **Xcode 16+**（内置 **Swift 6.0** 工具链）

### 1. 准备依赖框架（18 个 Universal XCFramework）

```bash
./Scripts/setup_frameworks.sh
```

脚本会检查 `Vendor/Frameworks/` 中全部 18 个 Universal（`arm64` + `x86_64`）XCFramework（缺失时自动从官方 release 下载并校验 SHA-256），同时校验 `CLibMPV` 头文件与 `CLexinemaFrameGrabber` 固定的 FFmpeg 6.0 头文件清单。如需离线覆盖框架源，可传入环境变量：

```bash
LEXINEMA_FRAMEWORKS_SRC=/path/to/Frameworks ./Scripts/setup_frameworks.sh
```

### 2. 运行全量测试

```bash
./Scripts/swift_test.sh
```

该脚本仅在测试运行期通过 `LEXINEMA_VENDOR_RPATH=1` 为非打包可执行文件注入框架 `rpath`，确保 `xcodebuild` 生成的 `Lexinema.app` 不含任何本机绝对路径。

### 3. 构建应用

```bash
# Debug 构建（当前架构）
xcodebuild -project App/Lexinema.xcodeproj \
  -scheme Lexinema \
  -configuration Debug \
  -derivedDataPath App/.derived \
  build

# Release Universal 构建（arm64 + x86_64）
xcodebuild -project App/Lexinema.xcodeproj \
  -scheme Lexinema \
  -configuration Release \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath App/.derived \
  build
```

产物位于 `App/.derived/Build/Products/Release/Lexinema.app`。

### 4. 常用维护脚本

| 脚本 | 说明 |
| :--- | :--- |
| `ruby Scripts/generate_xcode_project.rb` | 从头重新生成 `App/Lexinema.xcodeproj`（需安装 `xcodeproj` gem） |
| `python3 Scripts/sync_l10n_from_arb.py` | 由 `Resources/l10n/app_{en,zh}.arb` 生成 `.lproj/Localizable.strings` 与 `L10n.swift` |
| `python3 Scripts/sync_l10n_from_arb.py --check` | 校验生成的多语言文件是否与 ARB 源保持同步 |
| `node Scripts/app_icon/render.mjs` | 将 `Scripts/app_icon/app_icon.svg` 渲染为各尺寸 macOS 图标（需 `@resvg/resvg-js`） |

---

## 数据目录与持久化

- **Bundle ID / 偏好域**：`app.lexinema.lexinema`（`NSUserDefaults` + macOS Keychain）
- **应用支持目录**：`~/Library/Application Support/app.lexinema.lexinema/`
  - `lexinema.sqlite`：主媒体库数据库
  - `lexinemaImageCache.db`：图片磁盘缓存索引库
  - `logs/`：按天滚动日志目录
  - 播放缓存目录
- **SQLite Schema 版本**：`PRAGMA user_version = 9`（**13 张表 + 9 个索引**），与旧版本数据完全向后兼容，支持从历史版本平滑迁移。

---

## 开源协议

本项目基于 **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)** 开源。你可以自由使用、修改和再分发本项目代码，但任何基于本项目的衍生作品在分发时同样须遵守 GPL-3.0 协议并公开源码。

### 第三方依赖许可说明
构建与运行期间动态链接的预编译框架（由 `Scripts/setup_frameworks.sh` 从 `media-kit/libmpv-darwin-build` 获取）各自遵循其上游开源协议，包括但不限于：
- **libmpv**：LGPL-2.1+（以 `-Dgpl=false` 构建）
- **FFmpeg 6.0**：LGPL-3.0（以 `--enable-shared --enable-version3` 构建）
- **uchardet**：MPL-1.1 / GPL-2.0 / LGPL-2.1
- **libass / FreeType / FriBidi / HarfBuzz / dav1d / libpng / libxml2 / mbedTLS**：各自上游宽松或弱 Copyleft 协议（ISC / FTL / LGPL / MIT / BSD / Apache-2.0）
