import AppKit
import CoreGraphics
import Foundation
import LexinemaCore
import LexinemaState
import LexinemaUI
import SwiftUI

/// Native AppKit multi-window host managing the 4 Lexinema windows:
/// Main (720×520, min 560×420), Player (1100×620, min 480×270),
/// Settings (900×820, min 760×600), and Update (460×340).
///
/// Supports debug-only environment flags (no effect in production launches):
/// - `LEXINEMA_DEBUG_BUILTIN_SCREEN=1`: pin/center every window inside the built-in display.
/// - `LEXINEMA_NO_ACTIVATE=1`: show windows without calling `NSApp.activate(ignoringOtherApps:)`.
@MainActor
final class WindowHostController: NSObject, WindowHost, NSWindowDelegate {
    private static let placementKey = MainWindowPlacement.key
    private static let defaultMainSize = NSSize(width: 720, height: 520)
    private static let minMainSize = NSSize(width: 560, height: 420)
    private static let defaultPlayerSize = NSSize(width: 1100, height: 620)
    private static let minPlayerSize = NSSize(width: 480, height: 270)
    private static let defaultSettingsSize = NSSize(width: 900, height: 820)
    private static let minSettingsSize = NSSize(width: 760, height: 600)
    private static let defaultUpdateSize = NSSize(width: 460, height: 340)

    weak var appState: AppState?

    private(set) var mainWindow: NSWindow?
    private(set) var playerWindow: NSWindow?
    private(set) var settingsWindow: NSWindow?
    private(set) var updateWindow: NSWindow?

    private var pipRestore: (frame: NSRect, alwaysOnTop: Bool)?
    private var pipActive = false
    private var alwaysOnTop = false
    private var fullscreen = false
    private var fullscreenListener: (@MainActor (Bool) -> Void)?
    private var activePlayerViewModel: PlayerViewModel?

    private var mainWindowObservers: [NSObjectProtocol] = []
    private var placementSaveTask: Task<Void, Never>?

    /// Debug flag: pin all windows to the built-in laptop display.
    static var pinToBuiltinScreen: Bool {
        ProcessInfo.processInfo.environment["LEXINEMA_DEBUG_BUILTIN_SCREEN"] == "1"
    }

    /// Debug flag: avoid stealing app focus on launch / window open.
    static var suppressActivation: Bool {
        ProcessInfo.processInfo.environment["LEXINEMA_NO_ACTIVATE"] == "1"
    }

    /// Resolve the MacBook built-in screen via `CGDisplayIsBuiltin`.
    static func builtinScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let idNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(idNumber.uint32Value)) != 0
        }
    }

    private func preferredScreen(for window: NSWindow?) -> NSScreen? {
        if Self.pinToBuiltinScreen, let builtin = Self.builtinScreen() {
            return builtin
        }
        return window?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func clampedFrame(_ desired: NSRect, within visible: NSRect) -> NSRect {
        let width = min(desired.width, visible.width)
        let height = min(desired.height, visible.height)
        var x = desired.origin.x
        var y = desired.origin.y
        if x < visible.minX { x = visible.minX }
        if x + width > visible.maxX { x = visible.maxX - width }
        if y < visible.minY { y = visible.minY }
        if y + height > visible.maxY { y = visible.maxY - height }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func centeredFrame(size: NSSize, in visible: NSRect) -> NSRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = visible.midX - width / 2.0
        let y = visible.midY - height / 2.0
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func present(_ window: NSWindow) {
        if Self.suppressActivation {
            window.orderFront(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Main window

    func showMainWindow() {
        if let existing = mainWindow {
            if Self.pinToBuiltinScreen, let visible = Self.builtinScreen()?.visibleFrame {
                existing.setFrame(clampedFrame(existing.frame, within: visible), display: true)
            }
            present(existing)
            return
        }

        guard let appState else { return }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultMainSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Lexinema"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.acceptsMouseMovedEvents = true
        window.minSize = Self.minMainSize
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.adaptiveWindowBackgroundColor()

        // Native `.unified` titlebar geometry: mount an empty toolbar so the
        // traffic lights sit at the standard macOS position (~x 20pt, centerY
        // ~26pt), centered inside the 10pt-inset, 16pt-radius full-height glass
        // sidebar (including its 72pt collapsed state).
        let toolbar = NSToolbar(identifier: "LexinemaMainToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none

        window.contentViewController = NSHostingController(rootView: MainWindowRootView(appState: appState))
        window.delegate = self

        restoreMainPlacement(window)
        installMainPlacementObservers(window)

        mainWindow = window
        present(window)
    }

    private static func adaptiveWindowBackgroundColor() -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            if match == .aqua {
                return NSColor(srgbRed: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF8 / 255.0, alpha: 1.0)
            }
            return NSColor(srgbRed: 0x0C / 255.0, green: 0x0C / 255.0, blue: 0x0F / 255.0, alpha: 1.0)
        }
    }

    private func restoreMainPlacement(_ window: NSWindow) {
        let visible = preferredScreen(for: nil)?.visibleFrame
        let raw = appState?.settingsStore.raw(Self.placementKey) as? String
            ?? UserDefaults.standard.string(forKey: Self.placementKey)
        if let saved = WindowPlacement.tryParse(raw) {
            let desired = NSRect(x: saved.x, y: saved.y, width: saved.width, height: saved.height)
            if let visible {
                window.setFrame(clampedFrame(desired, within: visible), display: true)
            } else {
                window.setFrame(desired, display: true)
            }
            return
        }
        if let visible {
            window.setFrame(centeredFrame(size: Self.defaultMainSize, in: visible), display: true)
        } else {
            window.center()
        }
    }

    private func installMainPlacementObservers(_ window: NSWindow) {
        removeMainPlacementObservers()
        let center = NotificationCenter.default
        let debouncedEvents: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
        ]
        for name in debouncedEvents {
            mainWindowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    MainActor.assumeIsolated {
                        self.scheduleMainPlacementPersist(for: window)
                    }
                }
            )
        }
        let immediateEvents: [Notification.Name] = [
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.willCloseNotification,
        ]
        for name in immediateEvents {
            mainWindowObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    MainActor.assumeIsolated {
                        self.placementSaveTask?.cancel()
                        self.placementSaveTask = nil
                        self.persistMainPlacement(for: window)
                    }
                }
            )
        }
    }

    private func scheduleMainPlacementPersist(for window: NSWindow) {
        placementSaveTask?.cancel()
        placementSaveTask = Task { @MainActor [weak self, weak window] in
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let window else { return }
            self.placementSaveTask = nil
            self.persistMainPlacement(for: window)
        }
    }

    private func removeMainPlacementObservers() {
        placementSaveTask?.cancel()
        placementSaveTask = nil
        let center = NotificationCenter.default
        for token in mainWindowObservers {
            center.removeObserver(token)
        }
        mainWindowObservers.removeAll()
    }

    private func persistMainPlacement(for window: NSWindow) {
        // Never overwrite the user's real main window placement while pinned to the built-in debug screen.
        guard !Self.pinToBuiltinScreen else { return }
        let frame = window.frame
        let state: String
        if window.styleMask.contains(.fullScreen) {
            state = WindowPlacement.fullscreen
        } else if window.isZoomed {
            state = WindowPlacement.maximized
        } else {
            state = WindowPlacement.normal
        }
        let placement = WindowPlacement(
            version: WindowPlacement.currentVersion,
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height),
            scale: Double(window.backingScaleFactor),
            state: state
        )
        let json = placement.toJsonString()
        UserDefaults.standard.set(json, forKey: Self.placementKey)
    }

    // MARK: - WindowHost protocol

    func openSettings() async {
        if let existing = settingsWindow {
            present(existing)
            return
        }
        guard let appState else { return }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSettingsSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = S.settings
        window.titlebarAppearsTransparent = true
        window.minSize = Self.minSettingsSize
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.adaptiveWindowBackgroundColor()
        window.contentViewController = NSHostingController(
            rootView: SettingsWindowView(appState: appState)
        )
        window.delegate = self

        if let visible = preferredScreen(for: mainWindow)?.visibleFrame {
            window.setFrame(centeredFrame(size: Self.defaultSettingsSize, in: visible), display: true)
        } else {
            window.center()
        }

        settingsWindow = window
        present(window)
    }

    func openPlayer() async {
        if let existing = playerWindow {
            present(existing)
            return
        }
        guard let appState else { return }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultPlayerSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Lexinema"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.acceptsMouseMovedEvents = true
        window.minSize = Self.minPlayerSize
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: PlayerWindowView(appState: appState) { [weak self] vm in
                self?.activePlayerViewModel = vm
            }
        )
        window.delegate = self

        if let visible = preferredScreen(for: mainWindow)?.visibleFrame {
            window.setFrame(centeredFrame(size: Self.defaultPlayerSize, in: visible), display: true)
        } else {
            window.center()
        }

        playerWindow = window
        present(window)
    }

    func closePlayer() async {
        guard let window = playerWindow else { return }
        let vm = activePlayerViewModel
        activePlayerViewModel = nil
        resetPlayerTransientState()
        playerWindow = nil
        await vm?.teardown()
        window.contentViewController = nil
        window.close()
    }

    func resizePlayer(width: Double, height: Double) async -> Bool {
        guard let window = playerWindow, width > 0, height > 0 else { return false }
        let targetWidth = max(CGFloat(width), Self.minPlayerSize.width)
        let targetHeight = max(CGFloat(height), Self.minPlayerSize.height)
        let current = window.frame
        var desired = NSRect(
            x: current.midX - targetWidth / 2.0,
            y: current.midY - targetHeight / 2.0,
            width: targetWidth,
            height: targetHeight
        )
        if let visible = preferredScreen(for: window)?.visibleFrame {
            desired = clampedFrame(desired, within: visible)
        }
        window.setFrame(desired, display: true, animate: true)
        appState?.log.info(
            "lexinema.window",
            "Player window sized to video: \(Int(desired.width.rounded()))x\(Int(desired.height.rounded()))"
        )
        return true
    }

    var inPictureInPicture: Bool { pipActive }

    func enterPictureInPicture(aspectRatio: Double) async -> Bool {
        guard let window = playerWindow else { return false }
        guard let visible = preferredScreen(for: window)?.visibleFrame else { return false }
        let from = window.frame
        let target = PiPLogFormatter.pipFrame(aspectRatio: aspectRatio, visibleFrame: visible)

        pipRestore = (frame: from, alwaysOnTop: alwaysOnTop)
        window.level = .floating
        window.setFrame(target, display: true, animate: true)
        pipActive = true

        appState?.log.info(
            "lexinema.window",
            PiPLogFormatter.enterLog(
                from: from,
                to: target.size,
                at: target.origin,
                area: visible
            )
        )
        return true
    }

    func exitPictureInPicture() async -> Bool {
        guard let window = playerWindow, let restore = pipRestore, pipActive else {
            return false
        }
        pipRestore = nil
        pipActive = false
        window.level = restore.alwaysOnTop ? .floating : .normal
        let target = preferredScreen(for: window).map { clampedFrame(restore.frame, within: $0.visibleFrame) } ?? restore.frame
        window.setFrame(target, display: true, animate: true)
        appState?.log.info("lexinema.window", PiPLogFormatter.exitLog(restore: restore.frame))
        return true
    }

    var playerAlwaysOnTop: Bool { alwaysOnTop }

    func setPlayerAlwaysOnTop(_ alwaysOnTop: Bool) async -> Bool {
        guard let window = playerWindow else { return false }
        self.alwaysOnTop = alwaysOnTop
        window.level = (alwaysOnTop || pipActive) ? .floating : .normal
        return true
    }

    func startPlayerWindowDragging() {
        guard let window = playerWindow, let event = NSApp.currentEvent else { return }
        window.performDrag(with: event)
    }

    var playerFullscreen: Bool { fullscreen }

    func setPlayerFullscreen(_ fullscreen: Bool) async -> Bool {
        guard let window = playerWindow else { return false }
        let isCurrentlyFullscreen = window.styleMask.contains(.fullScreen)
        if isCurrentlyFullscreen == fullscreen {
            self.fullscreen = fullscreen
            return true
        }
        self.fullscreen = fullscreen
        window.toggleFullScreen(nil)
        return true
    }

    func setPlayerFullscreenListener(_ listener: (@MainActor (Bool) -> Void)?) {
        fullscreenListener = listener
    }

    func openUpdateWindow() async {
        if let existing = updateWindow {
            present(existing)
            return
        }
        guard let appState else { return }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultUpdateSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = S.softwareUpdate
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: UpdateWindowView(appState: appState) { [weak self] in
                self?.updateWindow?.close()
            }
        )
        window.delegate = self

        if let visible = preferredScreen(for: mainWindow)?.visibleFrame {
            window.setFrame(centeredFrame(size: Self.defaultUpdateSize, in: visible), display: true)
        } else {
            window.center()
        }

        updateWindow = window
        present(window)
    }

    func syncTitles() {
        settingsWindow?.title = S.settings
        updateWindow?.title = S.softwareUpdate
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === mainWindow {
            removeMainPlacementObservers()
            mainWindow = nil
        } else if closed === playerWindow {
            let vm = activePlayerViewModel
            activePlayerViewModel = nil
            vm?.teardownSync()
            resetPlayerTransientState()
            closed.contentViewController = nil
            playerWindow = nil
        } else if closed === settingsWindow {
            settingsWindow = nil
        } else if closed === updateWindow {
            updateWindow = nil
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === playerWindow else { return }
        fullscreen = true
        fullscreenListener?(true)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === playerWindow else { return }
        fullscreen = false
        fullscreenListener?(false)
    }

    private func resetPlayerTransientState() {
        pipRestore = nil
        pipActive = false
        alwaysOnTop = false
        fullscreen = false
    }
}
