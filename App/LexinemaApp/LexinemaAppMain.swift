import AppKit
import Foundation
import LexinemaCore
import LexinemaState

@MainActor
final class LexinemaAppDelegate: NSObject, NSApplicationDelegate {
    private var windowHost: WindowHostController?
    private var menuBuilder: AppMenuBuilder?
    private var appState: AppState?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = WindowHostController()
        let state: AppState
        do {
            state = try AppState(windowHost: host)
        } catch {
            NSLog("Lexinema failed to initialize AppState: \(error)")
            NSApp.terminate(nil)
            return
        }

        host.appState = state
        self.windowHost = host
        self.appState = state

        let menu = AppMenuBuilder(
            onOpenSettings: { [weak state] in
                state?.emitUiEvent(.openSettings)
            },
            onCheckUpdates: { [weak state] in
                state?.emitUiEvent(.checkUpdates)
            },
            onQuickSearch: { [weak state] in
                state?.emitUiEvent(.quickSearch)
            }
        )
        self.menuBuilder = menu
        menu.installMainMenu()

        // Rebuild menu bar & window titles whenever language changes.
        state.settings.onLanguageChanged = { [weak host, weak menu] _ in
            host?.syncTitles()
            menu?.installMainMenu()
        }

        host.showMainWindow()

        Task { @MainActor [weak state, weak menu] in
            await state?.bootstrap()
            menu?.installMainMenu()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard !paths.isEmpty else { return }
        appState?.handleOpenFiles(paths)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let fullScreenWindow = NSApp.windows.first(where: {
            $0.isVisible && $0.styleMask.contains(.fullScreen)
        }) {
            fullScreenWindow.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            windowHost?.showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let appState else {
            return .terminateNow
        }
        isTerminating = true
        Task { @MainActor in
            await appState.prepareQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
enum LexinemaAppMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = LexinemaAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
