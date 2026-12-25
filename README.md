<p align="center">
  <img src="App/LexinemaApp/Assets.xcassets/AppIcon.appiconset/app_icon_256.png" width="116" height="116" alt="Lexinema" />
</p>

<h1 align="center">Lexinema</h1>

<p align="center">
  <strong>原生 Swift 6 + SwiftUI + AppKit 打造的 macOS 媒体中心与沉浸式视频播放器</strong>
</p>

<p align="center">
  <sub>多协议片源与媒体服务器聚合 · libmpv 硬件解码 · 双语字幕悬停查词 · 60/120fps 弹幕 · 液态玻璃原生态体验</sub>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-2563EB?style=flat" alt="GPL-3.0 License" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat&logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat&logo=swift&logoColor=white" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/Universal-arm64%20%7C%20x86__64-059669?style=flat" alt="Universal Binary" />
</p>

<p align="center">
  <a href="#界面预览">界面预览</a> &nbsp;·&nbsp;
  <a href="#核心特性">核心特性</a> &nbsp;·&nbsp;
  <a href="#快捷键">快捷键</a> &nbsp;·&nbsp;
  <a href="#架构设计">架构设计</a> &nbsp;·&nbsp;
  <a href="#构建指南">构建指南</a> &nbsp;·&nbsp;
  <a href="#开源协议">开源协议</a>
</p>

<br />

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/home-light.png" />
    <img src="docs/images/home-dark.png" alt="Lexinema 主界面预览" width="920" />
  </picture>
</p>

---

## 界面预览

<p align="center">
  <img src="docs/images/player.png" alt="Lexinema 沉浸式播放器" width="920" />
  <br />
  <strong>沉浸式 libmpv 影院播放器</strong><br />
  <sub>顶部极简双功能玻璃胶囊（置顶 / 播放详情）+ 底部无框渐暗影院控栏，支持边缘悬停唤出、实时缓存速率、双语字幕、弹幕、抽屉合集与画中画</sub>
</p>

<br />

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/home-light.png" alt="浅色液态玻璃首页" />
      <br />
      <strong>浅色液态玻璃（Light）</strong><br />
      <sub>悬浮双圆角液态玻璃侧栏、顶栏 <code>⌘K</code> 搜索胶囊、轮播精选与 16:9「我的媒体」卡片</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/home-dark.png" alt="深色液态玻璃首页" />
      <br />
      <strong>深色液态玻璃（Dark）</strong><br />
      <sub>自适应深色外观与低对比高光描边，主画布与顶部轮播无缝融为一体</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/library-dark.png" alt="媒体库网格浏览" />
      <br />
      <strong>媒体库浏览与侧栏迷你播放条</strong><br />
      <sub>侧栏折叠直达子媒体库、多维排序筛选、未播集数角标与底部回播放器卡片</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/detail.png" alt="影片详情页" />
      <br />
      <strong>影片详情与演职员</strong><br />
      <sub>全宽剧照背景、评分与分级标签、演职员头像墙及相似内容推荐</sub>
    </td>
  </tr>
</table>

<br />

<p align="center">
  <img src="docs/images/settings.png" alt="原生多窗口设置中心" width="720" />
  <br />
  <strong>原生多窗口设置中心</strong><br />
  <sub>独立 AppKit 窗口统一管理语言、明暗主题、强调色、液态玻璃 / 毛玻璃 / 经典风格、网络代理与四类本地缓存</sub>
</p>

---

## 核心特性

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>多协议片源与媒体服务器</strong>
      <ul>
        <li>支持本地文件夹、WebDAV、FTP、纯 Swift 零挂载 <strong>SMB2/3</strong>（NTLMv2 / SMB 3.1.1）、纯 Swift <strong>NFSv3</strong>（ONC-RPC / XDR）与本地 HTTP FileBridge</li>
        <li>原生集成 <strong>Emby / Jellyfin / Plex</strong>（REST + WebSocket 实时同步），支持多线路连接与进度双向同步</li>
        <li>侧栏按服务器与文件源分组折叠，支持子媒体库直达与单源显隐控制</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <strong>原生 macOS 液态玻璃界面</strong>
      <ul>
        <li>提供 <strong>液态玻璃 / 毛玻璃 / 经典</strong> 三种界面风格，自适应明暗外观与自定义强调色</li>
        <li>可折叠双栏导航与顶栏 <code>⌘K</code> 全局搜索胶囊，支持跨源聚合搜索与搜索历史</li>
        <li>首页支持轮播精选、「我的媒体」16:9 封面卡片、待看、最近添加与收藏自定义布局，内存 + SQLite 双层图像缓存保障 120fps 流畅滚动</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>沉浸式 libmpv 播放器</strong>
      <ul>
        <li>基于 <code>libmpv</code> 的 OpenGL / Metal 硬件解码渲染与 HDR 色调映射，搭配分块流式本地缓存服务（<code>MediaCacheServer</code>）</li>
        <li>支持 BIF Trickplay 与 FFmpeg 帧抓取进度缩略图预览、进度条章节与片段标记</li>
        <li>内置音轨/字幕轨记忆、片头/片尾跳过（提示 / 倒计时 / 自动）、音量增强、0.5x–4.0x 倍速、画中画（PiP）与播放列表 / 章节 / 字幕三抽屉</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <strong>双语字幕与沉浸式精听</strong>
      <ul>
        <li>支持外挂与内封字幕提取，集成 <code>uchardet</code> + FFmpeg 自动识别文本编码</li>
        <li>双行对照字幕（原文 + 译文）与 Lookahead 翻译预取，支持字号、颜色、背景、位置与原始 ASS 样式调节</li>
        <li><strong>350ms 悬停查词</strong>自动暂停、移开恢复（Bing 词典 + 本地 SQLite 缓存），配合 Edge TTS 朗读、单句前后导航与单句循环复读</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>60/120fps 高帧率弹幕</strong>
      <ul>
        <li>支持 <strong>dandanplay</strong> 协议自动匹配、手动搜索与本地 XML 导入，持久化选集与偏移记忆（<code>danmaku_selections</code>）</li>
        <li>原生 60/120fps 弹幕轨道渲染，可调字号、透明度、显示区域、速度与时间偏移</li>
        <li>支持按类型、彩色与关键词规则屏蔽，内置离线简繁转换字符表</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <strong>多窗口托管与系统集成</strong>
      <ul>
        <li>纯 AppKit 驱动四窗口架构（主窗口 / 独立播放器 / 设置 / 更新检查），完整记忆窗口位置与尺寸</li>
        <li>应用级网络代理（跟随系统 / 关闭 / 自定义，支持按源覆盖），敏感凭据统一存储于 <strong>macOS Keychain</strong></li>
        <li>28 个分模块日志子系统，按天轮转并自动脱敏，方便定位网络与播放问题</li>
      </ul>
    </td>
  </tr>
</table>

---

## 快捷键

<table>
  <tr>
    <th align="left" width="50%">全局与播放控制</th>
    <th align="left" width="50%">倍速、学习字幕与视图</th>
  </tr>
  <tr>
    <td valign="top">
      <table>
        <tr><td><kbd>⌘</kbd> <kbd>K</kbd></td><td>快速全局搜索</td></tr>
        <tr><td><kbd>⌘</kbd> <kbd>,</kbd></td><td>打开设置窗口</td></tr>
        <tr><td><kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>F</kbd></td><td>切换窗口全屏</td></tr>
        <tr><td><kbd>Space</kbd></td><td>播放 / 暂停</td></tr>
        <tr><td><kbd>←</kbd> / <kbd>→</kbd></td><td>快退 / 快进 5 秒</td></tr>
        <tr><td><kbd>↑</kbd> / <kbd>↓</kbd></td><td>音量增减 5%</td></tr>
        <tr><td><kbd>M</kbd></td><td>静音切换</td></tr>
        <tr><td><kbd>F</kbd></td><td>播放器全屏</td></tr>
        <tr><td><kbd>Esc</kbd></td><td>退出全屏或关闭浮层</td></tr>
      </table>
    </td>
    <td valign="top">
      <table>
        <tr><td><kbd>[</kbd> / <kbd>]</kbd></td><td>降低 / 提高播放倍速</td></tr>
        <tr><td><kbd>\</kbd></td><td>恢复 1.0x 原速</td></tr>
        <tr><td><kbd>T</kbd></td><td>切换播放窗口置顶</td></tr>
        <tr><td><kbd>A</kbd> 或 <kbd>Shift</kbd> + <kbd>←</kbd></td><td>跳至上一句字幕</td></tr>
        <tr><td><kbd>D</kbd> 或 <kbd>Shift</kbd> + <kbd>→</kbd></td><td>跳至下一句字幕</td></tr>
        <tr><td><kbd>R</kbd></td><td>单句循环复读</td></tr>
        <tr><td><kbd>Shift</kbd> + <kbd>T</kbd></td><td>显示 / 隐藏译文</td></tr>
        <tr><td><kbd>Shift</kbd> + <kbd>V</kbd></td><td>切换视频版本</td></tr>
      </table>
    </td>
  </tr>
</table>

> 焦点位于文本输入框时会自动放行按键输入，且忽略带 <kbd>⌘</kbd> / <kbd>⌃</kbd> / <kbd>⌥</kbd> 的组合键，避免冲突系统菜单快捷键。

---

## 架构设计

核心代码全部收拢在 Swift 6 多目标包 `Packages/LexinemaKit` 中，由顶层 AppKit 宿主工程 `App/Lexinema.xcodeproj` 组装为原生多窗口 macOS 应用：

| 层级 | 模块 | 职责说明 |
| :--- | :--- | :--- |
| **C Interop** | `CLibMPV` · `CUchardet` · `CLexinemaFrameGrabber` | `libmpv` 绑定、`uchardet` 编码探测、FFmpeg 6.0 帧抓取与内封字幕提取（SHA-256 锁定头文件闭包） |
| **基础层** | `LexinemaCore` · `LexinemaDatabase` | 偏好与 Keychain 存储、28 子系统脱敏日志、442 条双语 L10n、代理与更新服务、SQLite v9 Schema 与图像缓存库 |
| **协议层** | `LexinemaSources` | Local / WebDAV / FTP / SMB2-3 / NFSv3 / FileBridge 及 Emby / Jellyfin / Plex 客户端 |
| **播放层** | `LexinemaPlayback` | `libmpv` 引擎线程隔离、OpenGL/Metal 渲染图层、分块流式播放缓存、章节与 Trickplay |
| **业务层** | `LexinemaLearning` · `LexinemaDanmaku` · `LexinemaScraper` | 双语字幕与悬停查词 / Edge TTS、dandanplay 高帧率弹幕与简繁转换、元数据刮削 |
| **表现层** | `LexinemaState` · `LexinemaUI` | 全局 `@Observable` 状态模型、设计系统与液态玻璃组件、首页 / 媒体库 / 播放器 / 设置界面 |

<details>
<summary><strong>展开查看完整目录结构与 9 个测试目标</strong></summary>

```text
.
├── App/
│   ├── Lexinema.xcodeproj/          # Xcode 16 macOS 应用工程
│   └── LexinemaApp/                 # AppKit 入口、四窗口托管、菜单栏与 AppIcon 资源
├── Packages/
│   └── LexinemaKit/                 # Swift 6 核心包（macOS 14.0+）
│       ├── Package.swift
│       ├── Sources/                 # 3 个 C Interop + 9 个 Swift 业务模块
│       └── Tests/                   # 9 个单元与契约测试目标（566 项测试）
├── Scripts/
│   ├── app_icon/                    # AppIcon SVG 源文件与多尺寸渲染脚本
│   ├── generate_xcode_project.rb    # 从头重建 App/Lexinema.xcodeproj
│   ├── setup_frameworks.sh          # 获取并校验 18 个 Universal XCFramework 与头文件
│   ├── swift_test.sh                # 注入运行时 rpath 并运行全量测试
│   └── sync_l10n_from_arb.py        # 从 ARB 源文件生成双语本地化资源与 L10n.swift
├── Resources/
│   └── l10n/                        # app_en.arb / app_zh.arb（442 条双语消息源）
├── Fixtures/                        # 契约测试与 SQLite v9 Schema 金标准夹具
├── docs/
│   └── images/                      # README 应用预览截图
├── Vendor/                          # gitignored：18 个 Universal (arm64 + x86_64) XCFramework
├── LICENSE                          # GNU General Public License v3.0
└── README.md
```

**测试目标（9 个，共 566 项 XCTest + Swift Testing 测试）**：`CInteropTests` · `LexinemaCoreTests` · `LexinemaDatabaseTests` · `LexinemaSourcesTests` · `LexinemaPlaybackTests` · `LexinemaLearningTests` · `LexinemaDanmakuTests` · `LexinemaScraperTests` · `LexinemaStateTests`

</details>

---

## 构建指南

**环境要求**：macOS **14.0+** · **Xcode 16+**（内置 **Swift 6.0** 工具链）

```bash
# 1. 拉取并校验 18 个 Universal XCFramework 与 C 头文件（首次会自动下载并校验 SHA-256）
./Scripts/setup_frameworks.sh

# 2. 运行全量单元测试与契约测试（仅在测试期注入 Vendor rpath）
./Scripts/swift_test.sh

# 3. 构建 Release Universal 应用（arm64 + x86_64）
xcodebuild -project App/Lexinema.xcodeproj \
  -scheme Lexinema \
  -configuration Release \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath App/.derived \
  build
```

构建产物位于 `App/.derived/Build/Products/Release/Lexinema.app`。

<details>
<summary><strong>离线覆盖依赖源、Debug 构建与常用维护脚本</strong></summary>

```bash
# 使用本地已有框架目录（无需联网下载）
LEXINEMA_FRAMEWORKS_SRC=/path/to/Frameworks ./Scripts/setup_frameworks.sh

# Debug 构建（仅当前架构，快速本地调试）
xcodebuild -project App/Lexinema.xcodeproj -scheme Lexinema -configuration Debug -derivedDataPath App/.derived build
```

| 脚本 | 用途 |
| :--- | :--- |
| `ruby Scripts/generate_xcode_project.rb` | 重建 `App/Lexinema.xcodeproj`（需安装 `xcodeproj` gem） |
| `python3 Scripts/sync_l10n_from_arb.py` | 由 `Resources/l10n/app_{en,zh}.arb` 生成 `.strings` 与 `L10n.swift` |
| `python3 Scripts/sync_l10n_from_arb.py --check` | 校验生成的多语言文件是否与 ARB 源保持同步 |
| `node Scripts/app_icon/render.mjs` | 将 `Scripts/app_icon/app_icon.svg` 渲染为各尺寸 macOS 图标（需 `@resvg/resvg-js`） |

</details>

---

## 数据目录与兼容性

| 项目 | 位置 / 说明 |
| :--- | :--- |
| **Bundle ID / 偏好域** | `app.lexinema.lexinema`（`NSUserDefaults` + macOS Keychain） |
| **应用支持目录** | `~/Library/Application Support/app.lexinema.lexinema/` |
| **核心持久化文件** | `lexinema.sqlite`（主媒体库）、`lexinemaImageCache.db`（图片缓存）、`logs/`（按天滚动日志）、播放缓存目录 |
| **SQLite Schema 版本** | `PRAGMA user_version = 9`（13 张表 + 9 个索引），支持从历史版本数据无缝迁移 |

---

## 开源协议

本项目基于 **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)** 开源。你可以自由使用、修改与再分发本项目源码，但基于本项目的衍生作品在分发时同样须遵守 GPL-3.0 协议并公开源码。

<details>
<summary><strong>第三方动态链接框架许可说明</strong></summary>

构建与运行期间动态链接的预编译框架（由 `Scripts/setup_frameworks.sh` 从 `media-kit/libmpv-darwin-build` 获取）各自遵循其上游开源协议：

| 组件 | 许可协议 | 说明 |
| :--- | :--- | :--- |
| **libmpv** | LGPL-2.1+ | 以 `-Dgpl=false` 动态框架形式构建 |
| **FFmpeg 6.0** | LGPL-3.0 | 以 `--enable-shared --enable-version3` 动态框架形式构建 |
| **uchardet** | MPL-1.1 / GPL-2.0 / LGPL-2.1 | 字幕文本编码自动探测 |
| **libass · FreeType · FriBidi · HarfBuzz · dav1d · libpng · libxml2 · mbedTLS** | ISC / FTL / LGPL / MIT / BSD / Apache-2.0 | 字幕排版、解码、加密与 XML 解析底层依赖 |

</details>
