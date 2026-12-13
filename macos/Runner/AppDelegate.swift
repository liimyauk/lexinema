import Cocoa
import FlutterMacOS
import multiview_desktop

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return MultiviewDesktopPlugin.applicationShouldTerminateAfterLastWindowClosed()
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if MultiviewDesktopPlugin.applicationShouldHandleReopen(sender, hasVisibleWindows: flag) {
      return true
    }
    return super.applicationShouldHandleReopen(sender, hasVisibleWindows: flag)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    return MultiviewDesktopPlugin.applicationShouldTerminate(sender)
  }

  override func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    return MultiviewDesktopPlugin.applicationDockMenu(sender)
  }

  /// 1.2.1 macOS 修复：全屏播放时切到其他应用再切回 Lexinema，焦点回到全屏播放窗口。
  override func applicationDidBecomeActive(_ notification: Notification) {
    super.applicationDidBecomeActive(notification)
    if let fullScreenWindow = NSApp.windows.first(where: {
      $0.isVisible && $0.styleMask.contains(.fullScreen)
    }) {
      fullScreenWindow.makeKeyAndOrderFront(nil)
    }
  }

  /// LaunchServices openFiles（原版 services/open_files_channel.dart 的原生侧）：
  /// 双击文件 / 拖到 Dock 图标 / `open -a` 走这里（现代 AppKit 优先调 URL 变体
  /// 而不是遗留的 `openFiles:`，后者永远不会被调到）。转发给 Dart。
  override func application(_ application: NSApplication, open urls: [URL]) {
    MainFlutterWindow.shared?.dispatchOpenFiles(urls.map { $0.path })
  }
}
