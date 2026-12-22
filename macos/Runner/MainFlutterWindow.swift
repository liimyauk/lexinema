import Cocoa
import FlutterMacOS
import MediaPlayer
import NaturalLanguage
import multiview_desktop

/// CFStringConvertIANACharSetNameToEncoding 的导入。
///
/// 注意：真实 C 原型是 **单参数** `CFStringEncoding CFStringConvertIANACharSetNameToEncoding(CFStringRef)`。
/// 此前这里曾按「双参数 + DarwinBoolean 返回值」声明（误以为 Swift 导入有歧义），
/// 结果 out 参数永远不被写、`cfEnc` 保持 0（= kCFStringEncodingMacRoman），
/// 所有非 UTF-8 字幕都按 MacRoman 单字节解码 —— 真机表现为 GBK 学习条乱码。
/// 声明必须与头文件逐字一致（见 CFString.h:767）。
@_silgen_name("CFStringConvertIANACharSetNameToEncoding")
func vzCFStringConvertIANACharSetNameToEncoding(
    _ ianaName: CFString
) -> CFStringEncoding

/// 主窗口 + 平台通道。
///
/// 与原版的一致性要点（证据：`defaults read app.lexinema.lexinema`）：
/// * 偏好直写 `NSUserDefaults`，**键名不加前缀**（`shared_preferences` 会加
///   `flutter.`，因此这里自己开通道 `lexinema/prefs`）。
/// * `window.main.placement` 的值是**字符串形式的 JSON**：
///   `{"version":1,"x":56.0,"y":426.0,"width":720.0,"height":520.0,"scale":1.0,"state":"normal"}`
///   —— 因此这里手工拼串（Swift 字典序列化不能保证键序）。
class MainFlutterWindow: NSWindow {
  private static let placementKey = "window.main.placement"

  /// AppDelegate(LaunchServices openFiles 事件)取通道用。
  static var shared: MainFlutterWindow?

  private var prefsChannel: FlutterMethodChannel?
  private var windowChannel: FlutterMethodChannel?
  private var appMenuChannel: FlutterMethodChannel?
  private var openFilesChannel: FlutterMethodChannel?
  private var textEncodingChannel: FlutterMethodChannel?
  private var languageDetectorChannel: FlutterMethodChannel?
  private var nowPlayingChannel: FlutterMethodChannel?
  private var placementObservers: [NSObjectProtocol] = []
  /// 引擎就绪前收到的 openFiles 事件（冷启动双击文件）。
  private static var pendingOpenFiles: [String] = []

  override func awakeFromNib() {
    // 多窗口（multiview_desktop，与原版同构：单 Flutter 引擎多 OS 窗口）：
    // 显式建引擎 → prepareEngine 打开多视图模式（并在首帧前藏窗）→ 挂控制器。
    // 必须在 FlutterViewController 创建之前调用 prepareEngine。
    let engine = FlutterEngine(
      name: "main_flutter_engine", project: nil, allowHeadlessExecution: true)
    MultiviewDesktopPlugin.prepareEngine(engine, window: self)

    // 插件在 prepareEngine 里把主窗口红黄绿灯藏起来（它默认自己画窗口按钮）。
    // 原版主窗口是真机取证过的：红黄绿灯悬浮在内容左上（fullSizeContentView），
    // 这里恢复，否则主窗口没有关闭/最小化/全屏按钮。
    // 子窗口仍由 `WindowOptions.windowButtonVisibility` 控制。
    for buttonType in [NSWindow.ButtonType.closeButton,
                       .miniaturizeButton,
                       .zoomButton] {
      self.standardWindowButton(buttonType)?.isHidden = false
    }

    let flutterViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    flutterViewController.backgroundColor = .clear
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // 对齐原版:标题栏隐藏,红黄绿灯悬浮在内容上(fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.styleMask.insert(.fullSizeContentView)
    self.isMovableByWindowBackground = false
    // 1.3.0：主窗口不在前台时也接收鼠标悬停移动事件，悬停态照常生效。
    self.acceptsMouseMovedEvents = true
    // P15 vibrancy 尝试已回退（P16）：themeFrame 垫层与 multiview 的事件路由
    // 冲突（用户实测：vibrancy 构建全部点击失效，回退后恢复）——静态色板
    // 维持 P9 结论。完整坑位记录见 analysis/实施进度.md §0.6。
    self.backgroundColor = NSColor(red: 0x1B/255.0, green: 0x1B/255.0, blue: 0x1D/255.0, alpha: 1.0)
    self.setFrame(NSRect(origin: windowFrame.origin, size: NSSize(width: 720, height: 520)), display: true)
    self.minSize = NSSize(width: 560, height: 420)

    // vibrancy 垫层：multiview 模式下 FlutterView **就是** contentView，
    // 垫层必须加到它的父层（themeFrame）里、排在 contentView 之下——
    // 加成 contentView 的子视图会盖在全部 Flutter 内容上面（真机自检抓过）。
    // P15 二分排查：垫层插入暂时禁用（点击失效复现定位）。
    let effectView = NSVisualEffectView(
        frame: NSRect(origin: .zero, size: windowFrame.size))
    effectView.material = .sidebar
    effectView.blendingMode = .behindWindow
    effectView.state = .followsWindowActiveState
    effectView.autoresizingMask = [.width, .height]
    let _ = effectView // (未插入)
    RegisterGeneratedPlugins(registry: flutterViewController)

    installChannels(messenger: flutterViewController.engine.binaryMessenger)
    installPlacementObservers()
    MainFlutterWindow.shared = self

    super.awakeFromNib()
  }

  // MARK: - 通道

  private func installChannels(messenger: FlutterBinaryMessenger) {
    migrateLegacyPrefsIfNeeded()
    let prefs = FlutterMethodChannel(name: "lexinema/prefs", binaryMessenger: messenger)
    prefs.setMethodCallHandler { [weak self] call, result in
      self?.handlePrefs(call, result)
    }
    prefsChannel = prefs

    let window = FlutterMethodChannel(name: "lexinema/window", binaryMessenger: messenger)
    window.setMethodCallHandler { [weak self] call, result in
      self?.handleWindow(call, result)
    }
    windowChannel = window

    // P5:App 菜单（原版 services/app_menu_channel.dart + widgets/app_menu_binding.dart）。
    // Dart 发菜单定义（词表 = 原版 AX 实测），原生建 NSMenu；点击自定义项回 Dart。
    let appMenu = FlutterMethodChannel(name: "lexinema/app_menu", binaryMessenger: messenger)
    appMenu.setMethodCallHandler { [weak self] call, result in
      self?.handleAppMenu(call, result)
    }
    appMenuChannel = appMenu

    // P5:打开文件（原版 services/open_files_channel.dart）。
    // LaunchServices openFiles 事件 → Dart；Dart attach 后回一个 'ready' 才 flush
    // （通道刚建时 Dart 侧 handler 还没挂，直接发会丢）。
    let openFiles = FlutterMethodChannel(name: "lexinema/open_files", binaryMessenger: messenger)
    openFiles.setMethodCallHandler { call, result in
      if call.method == "ready" {
        MainFlutterWindow.dartReady = true
        MainFlutterWindow.flushOpenFiles(openFiles)
      }
      result(nil)
    }
    openFilesChannel = openFiles

    // P5:文本编码嗅探（原版 services/text_encoding_channel.dart，
    // 嗅探走逐字节复用的 Uchardet.framework）。
    let textEncoding = FlutterMethodChannel(name: "lexinema/text_encoding", binaryMessenger: messenger)
    textEncoding.setMethodCallHandler { call, result in
      MainFlutterWindow.handleTextEncoding(call, result)
    }
    textEncodingChannel = textEncoding

    // P10：语言检测（原版 services/language_detector_channel.dart，
    // 通道名来自 AOT 串池 `lexinema/language_detector` + `LanguageDetectorChannel`）。
    // macOS 原生用 NLLanguageRecognizer；返回 dominant language 与 top-3 置信度。
    // 失败文案取契约串 `Language detection failed`。
    let languageDetector =
        FlutterMethodChannel(name: "lexinema/language_detector", binaryMessenger: messenger)
    languageDetector.setMethodCallHandler { call, result in
      MainFlutterWindow.handleLanguageDetection(call, result)
    }
    languageDetectorChannel = languageDetector

    // 1.3.0：macOS 媒体键与控制中心 Now Playing 集成。
    let nowPlaying =
        FlutterMethodChannel(name: "lexinema/now_playing", binaryMessenger: messenger)
    nowPlaying.setMethodCallHandler { [weak self] call, result in
      self?.handleNowPlaying(call, result)
    }
    nowPlayingChannel = nowPlaying
    installRemoteMediaCommands()
  }

  // MARK: - macOS 媒体键与控制中心 Now Playing（lexinema/now_playing）

  private func installRemoteMediaCommands() {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      self?.nowPlayingChannel?.invokeMethod("play", arguments: nil)
      return .success
    }
    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      self?.nowPlayingChannel?.invokeMethod("pause", arguments: nil)
      return .success
    }
    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.nowPlayingChannel?.invokeMethod("togglePlayPause", arguments: nil)
      return .success
    }
    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.nowPlayingChannel?.invokeMethod("next", arguments: nil)
      return .success
    }
    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.nowPlayingChannel?.invokeMethod("previous", arguments: nil)
      return .success
    }
    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      self?.nowPlayingChannel?.invokeMethod("seek", arguments: posEvent.positionTime)
      return .success
    }
  }

  private func handleNowPlaying(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let infoCenter = MPNowPlayingInfoCenter.default()
    switch call.method {
    case "update":
      guard let args = call.arguments as? [String: Any] else {
        result(nil)
        return
      }
      let title = args["title"] as? String ?? "Lexinema"
      let subtitle = args["subtitle"] as? String ?? ""
      let durationSec = args["durationSec"] as? Double ?? 0
      let positionSec = args["positionSec"] as? Double ?? 0
      let rate = args["rate"] as? Double ?? 1.0
      let playing = args["playing"] as? Bool ?? false
      var info: [String: Any] = [
        MPMediaItemPropertyTitle: title,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, positionSec),
        MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0.0,
      ]
      if !subtitle.isEmpty {
        info[MPMediaItemPropertyArtist] = subtitle
      }
      if durationSec > 0 {
        info[MPMediaItemPropertyPlaybackDuration] = durationSec
      }
      infoCenter.nowPlayingInfo = info
      infoCenter.playbackState = playing ? .playing : .paused
      result(nil)
    case "clear":
      infoCenter.nowPlayingInfo = nil
      infoCenter.playbackState = .stopped
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 语言检测（lexinema/language_detector）

  private static func handleLanguageDetection(
      _ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "detect" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
          let text = args["text"] as? String,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      result(FlutterError(code: "bad-args", message: "Language detection failed", details: nil))
      return
    }
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let dominant = recognizer.dominantLanguage else {
      result(FlutterError(code: "no-language", message: "Language detection failed", details: nil))
      return
    }
    let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
    let list: [[String: Any]] = hypotheses.map { entry in
      ["language": entry.key.rawValue, "confidence": entry.value]
    }
    result([
      "language": dominant.rawValue,
      "confidence": hypotheses[dominant] ?? 0.0,
      "hypotheses": list,
    ])
  }

  /// LaunchServices openFiles（双击/拖到 Dock 图标/`open -a`）。
  /// Dart 未 attach（ready 未到）时先攒着；已就绪则立即送达。
  func dispatchOpenFiles(_ paths: [String]) {
    MainFlutterWindow.pendingOpenFiles.append(contentsOf: paths)
    if MainFlutterWindow.dartReady, let channel = openFilesChannel {
      MainFlutterWindow.flushOpenFiles(channel)
    }
  }

  private static var dartReady = false

  private static func flushOpenFiles(_ channel: FlutterMethodChannel) {
    if pendingOpenFiles.isEmpty { return }
    channel.invokeMethod("onFiles", arguments: pendingOpenFiles)
    pendingOpenFiles.removeAll()
  }

  // MARK: - App 菜单

  private struct MenuNode {
    var title: String?
    var id: String?
    var role: String?
    var key: String?
    var children: [MenuNode] = []
    var isSeparator = false
  }

  private func handleAppMenu(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "setMenu":
      guard let args = call.arguments as? [String: Any],
            let appItems = args["items"] as? [[String: Any]] else {
        result(FlutterError(code: "bad-args", message: "setMenu 需要 items", details: nil))
        return
      }
      // 每次整棵重建（Dart 侧是唯一事实源）。首个菜单 = App 菜单，
      // 标题由系统取 CFBundleName（= Lexinema）。
      let appMenu = NSMenu(title: args["appTitle"] as? String ?? "Lexinema")
      for raw in appItems {
        appMenu.addItem(makeItem(from: raw))
      }
      // Services 项由原生侧确定性插入（AppKit 的自动注入时有时无，会缺项或重复；
      // 原版 AX 实测：位于 Check for Updates… 与 Hide Lexinema 之间，两侧带分隔线；
      // 前面已是分隔线时复用，避免出现连续两根）。
      if appMenu.item(withTitle: "Services") == nil {
        let services = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        let hideIndex = appMenu.indexOfItem(withTitle: "Hide Lexinema")
        if hideIndex >= 0 {
          var at = hideIndex
          if at > 0, let previous = appMenu.item(at: at - 1),
             !previous.isSeparatorItem {
            appMenu.insertItem(NSMenuItem.separator(), at: at)
            at += 1
          }
          appMenu.insertItem(servicesItem, at: at)
          appMenu.insertItem(NSMenuItem.separator(), at: at + 1)
        } else {
          appMenu.addItem(NSMenuItem.separator())
          appMenu.addItem(servicesItem)
        }
        NSApp.servicesMenu = services
      }
      let main = NSMenu(title: "Main")
      let appItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
      appItem.submenu = appMenu
      main.addItem(appItem)
      if args["editMenu"] as? Bool == true { main.addItem(standardEditMenu()) }
      if args["viewMenu"] as? Bool == true {
        let view = NSMenu(title: "View")
        // 原版 AX 实测 View 菜单只有一项：`Enter Full Screen`（⌃⌘F，
        // selector `toggleFullScreen:`）。之前这里建了空菜单 —— 菜单里既没有
        // 全屏入口，也让「进全屏」只能靠播放器自绘按钮。
        // target 留 nil 走响应链：按住的窗口自己响应 toggleFullScreen。
        let fullScreen = NSMenuItem(
          title: "Enter Full Screen",
          action: #selector(NSWindow.toggleFullScreen(_:)),
          keyEquivalent: "f"
        )
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        view.addItem(fullScreen)
        let item = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        item.submenu = view
        main.addItem(item)
      }
      if args["windowMenu"] as? Bool == true {
        // 系统会往 windowsMenu 自动注入平铺/窗口列表（原版 AX 同款）；
        // Minimize/Zoom/Bring All to Front 需 app 自定义（原版 dump 有这三项）。
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        let item = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        item.submenu = windowMenu
        main.addItem(item)
        NSApp.windowsMenu = windowMenu
      }
      if args["helpMenu"] as? Bool == true {
        let helpMenu = NSMenu(title: "Help")
        let item = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        item.submenu = helpMenu
        main.addItem(item)
        NSApp.helpMenu = helpMenu
      }
      NSApp.mainMenu = main
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func makeItem(from raw: [String: Any]) -> NSMenuItem {
    if (raw["separator"] as? Bool) == true {
      return NSMenuItem.separator()
    }
    let title = raw["title"] as? String ?? ""
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: raw["key"] as? String ?? "")
    switch raw["role"] as? String {
    case "about": item.action = #selector(NSApplication.orderFrontStandardAboutPanel(_:))
    case "hide": item.action = #selector(NSApplication.hide(_:))
    case "hideOthers":
      // 原版 AX 实测：Hide Others char=H / AXMenuItemCmdModifiers=2 → **⌥⌘H**。
      // NSMenuItem 默认修饰是 ⌘；只写 keyEquivalent 会与 Hide Lexinema 的 ⌘H 撞车，
      // AppKit 会把重复的键等价从菜单项上摘掉（AX 查不到 CmdChar）。必须显式加 Option。
      item.action = #selector(NSApplication.hideOtherApplications(_:))
      item.keyEquivalent = "h"
      item.keyEquivalentModifierMask = [.command, .option]
    case "showAll": item.action = #selector(NSApplication.unhideAllApplications(_:))
    case "quit": item.action = #selector(NSApplication.terminate(_:))
    case "services":
      let submenu = NSMenu(title: title)
      item.submenu = submenu
      NSApp.servicesMenu = submenu
    default:
      // 自定义动作：Settings… / Check for Updates… → 回 Dart。
      if let id = raw["id"] as? String {
        item.representedObject = id
        item.target = self
        item.action = #selector(customAction(_:))
      }
    }
    return item
  }

  @objc private func customAction(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    appMenuChannel?.invokeMethod("onAction", arguments: id)
  }

  /// 标准 Edit 菜单（原版 AX 实测：Undo/Redo/Cut/Copy/Paste and Match Style/
  /// Delete/Select All + Find/Spelling/Substitutions/Transformations/Speech）。
  private func standardEditMenu() -> NSMenuItem {
    let menu = NSMenu(title: "Edit")
    func item(_ title: String, _ sel: Selector?, _ key: String = "") -> NSMenuItem {
      let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
      return it
    }
    menu.addItem(item("Undo", Selector(("undo:")), "z"))
    menu.addItem(item("Redo", Selector(("redo:")), "Z"))
    menu.addItem(NSMenuItem.separator())
    menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
    menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
    menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
    let pasteMatch = item("Paste and Match Style", Selector(("pasteAsPlainText:")), "v")
    pasteMatch.keyEquivalentModifierMask = [.option, .shift, .command]
    menu.addItem(pasteMatch)
    menu.addItem(item("Delete", #selector(NSText.delete(_:))))
    menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
    menu.addItem(NSMenuItem.separator())
    for title in ["Find", "Spelling and Grammar", "Substitutions", "Transformations", "Speech"] {
      let submenu = NSMenu(title: title)
      let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      it.submenu = submenu
      menu.addItem(it)
    }
    let wrapper = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    wrapper.submenu = menu
    return wrapper
  }

  /// 只读本 app 自己的持久域 —— 等价于 `defaults read <bundle id>`。
  private func ownDomain() -> [String: Any] {
    guard let domain = Bundle.main.bundleIdentifier else { return [:] }
    return UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
  }

  /// P20 改名迁移（Lexinema）：旧身份 `app.vidzer.vidzerClone` 的偏好域
  /// 一次性搬进新域（逐键只补缺失键，不覆盖新域已有值）；幂等，由
  /// `lexinema.migrated.v1` 标记守门。Dart 侧另有支持目录迁移
  /// （AppState._migrateLegacySupportDir 的 rename 语义），两边互补。
  private func migrateLegacyPrefsIfNeeded() {
    let defaults = UserDefaults.standard
    let marker = "lexinema.migrated.v1"
    if defaults.bool(forKey: marker) { return }
    let legacyDomain = "app.vidzer.vidzerClone"
    if let legacy = defaults.persistentDomain(forName: legacyDomain), !legacy.isEmpty {
      for (key, value) in legacy where defaults.object(forKey: key) == nil {
        defaults.set(value, forKey: key)
      }
    }
    defaults.set(true, forKey: marker)
    defaults.synchronize()
  }

  private func handlePrefs(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "loadAll":
      result(ownDomain())
    case "set":
      guard let args = call.arguments as? [String: Any],
            let key = args["key"] as? String else {
        result(FlutterError(code: "bad-args", message: "set 需要 key", details: nil))
        return
      }
      let value = args["value"]
      if value is NSNull {
        UserDefaults.standard.removeObject(forKey: key)
      } else {
        UserDefaults.standard.set(value, forKey: key)
      }
      result(nil)
    case "remove":
      if let args = call.arguments as? [String: Any], let key = args["key"] as? String {
        UserDefaults.standard.removeObject(forKey: key)
      }
      result(nil)
    case "keys":
      result(Array(ownDomain().keys))
    case "sync":
      UserDefaults.standard.synchronize()
      result(nil)
    case "osVersion":
      // 原版日志首行的 osVersion=Version 15.8 (Build 24H23) 即此串。
      result(ProcessInfo.processInfo.operatingSystemVersionString)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleWindow(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "capture":
      let frame = self.frame
      result([
        "version": 1,
        "x": Double(frame.origin.x),
        "y": Double(frame.origin.y),
        "width": Double(frame.size.width),
        "height": Double(frame.size.height),
        "scale": Double(self.backingScaleFactor),
        "state": windowState(),
      ])
    case "apply":
      guard let args = call.arguments as? [String: Any],
            let json = args["placement"] as? String,
            let data = json.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let x = parsed["x"] as? Double,
            let y = parsed["y"] as? Double,
            let width = parsed["width"] as? Double,
            let height = parsed["height"] as? Double else {
        result(FlutterError(code: "bad-placement", message: "placement JSON 非法", details: nil))
        return
      }
      self.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - window.main.placement

  /// 原版只在窗口状态变化时写这条键。
  private func installPlacementObservers() {
    let center = NotificationCenter.default
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      placementObservers.append(center.addObserver(
        forName: name, object: self, queue: .main
      ) { [weak self] _ in
        self?.savePlacement()
      })
    }
    placementObservers.append(center.addObserver(
      forName: NSWindow.willCloseNotification, object: self, queue: .main
    ) { [weak self] _ in
      self?.savePlacement()
      UserDefaults.standard.synchronize()
    })
    placementObservers.append(center.addObserver(
      forName: NSWindow.didEnterFullScreenNotification, object: self, queue: .main
    ) { [weak self] _ in
      self?.savePlacement()
    })
    placementObservers.append(center.addObserver(
      forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main
    ) { [weak self] _ in
      self?.savePlacement()
    })
  }

  private func windowState() -> String {
    if self.styleMask.contains(.fullScreen) { return "fullscreen" }
    if self.isZoomed { return "maximized" }
    return "normal"
  }

  private func savePlacement() {
    let frame = self.frame
    let json = String(
      format: "{\"version\":1,\"x\":%.1f,\"y\":%.1f,\"width\":%.1f,\"height\":%.1f,\"scale\":%.1f,\"state\":\"%@\"}",
      frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
      Double(self.backingScaleFactor), windowState()
    )
    UserDefaults.standard.set(json, forKey: MainFlutterWindow.placementKey)
  }

  // MARK: - 文本编码（lexinema/text_encoding + Uchardet.framework）

  private static var uchardetHandle: UnsafeMutableRawPointer?

  /// dlopen Contents/Frameworks/Uchardet.framework（与 frame grabber 同一加载位）。
  private static func uchardetLib() -> UnsafeMutableRawPointer? {
    if let handle = uchardetHandle { return handle }
    let candidates = [
      Bundle.main.bundlePath + "/Contents/Frameworks/Uchardet.framework/Uchardet",
      "Uchardet.framework/Uchardet",
    ]
    for path in candidates {
      if let handle = dlopen(path, RTLD_LAZY) {
        uchardetHandle = handle
        return handle
      }
    }
    return nil
  }

  /// uchardet 嗅探：返回 IANA 字符集名，未知返回空串。
  static func detectCharset(_ data: Data) -> String {
    guard let lib = uchardetLib() else { return "" }
    typealias NewFn = @convention(c) () -> UnsafeMutableRawPointer?
    typealias HandleFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int32) -> Int32
    typealias EndFn = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias CharsetFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>?
    typealias DeleteFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
    guard
      let newFn = dlsym(lib, "uchardet_new"), let handleFn = dlsym(lib, "uchardet_handle_data"),
      let endFn = dlsym(lib, "uchardet_data_end"), let charsetFn = dlsym(lib, "uchardet_get_charset"),
      let deleteFn = dlsym(lib, "uchardet_delete")
    else { return "" }
    let ucd = unsafeBitCast(newFn, to: NewFn.self)()
    guard let ucd = ucd else { return "" }
    defer { unsafeBitCast(deleteFn, to: DeleteFn.self)(ucd) }
    let rc = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int32 in
      unsafeBitCast(handleFn, to: HandleFn.self)(ucd, raw.baseAddress, Int32(data.count))
    }
    if rc != 0 { return "" }
    _ = unsafeBitCast(endFn, to: EndFn.self)(ucd)
    guard let name = unsafeBitCast(charsetFn, to: CharsetFn.self)(ucd) else { return "" }
    return String(cString: name)
  }

  /// 用 IANA 字符集名解码；失败返回 nil（Dart 侧退回 UTF-8 宽容解码）。
  static func decodeWithCharset(_ data: Data, charset: String) -> String? {
    if charset.isEmpty || charset.caseInsensitiveCompare("UTF-8") == .orderedSame {
      return String(data: data, encoding: .utf8)
    }
    let cfEnc = vzCFStringConvertIANACharSetNameToEncoding(charset as CFString)
    if cfEnc == kCFStringEncodingInvalidId { return nil }
    let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
    return String(data: data, encoding: String.Encoding(rawValue: String.Encoding.RawValue(nsEnc)))
  }

  private static func handleTextEncoding(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "detect":
      guard let args = call.arguments as? [String: Any],
            let bytes = (args["bytes"] as? FlutterStandardTypedData)?.data else {
        result(FlutterError(code: "bad-args", message: "detect 需要 bytes", details: nil))
        return
      }
      result(detectCharset(bytes))
    case "decode":
      guard let args = call.arguments as? [String: Any],
            let bytes = (args["bytes"] as? FlutterStandardTypedData)?.data else {
        result(FlutterError(code: "bad-args", message: "decode 需要 bytes", details: nil))
        return
      }
      let charset = args["charset"] as? String ?? detectCharset(bytes)
      result(decodeWithCharset(bytes, charset: charset))
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

