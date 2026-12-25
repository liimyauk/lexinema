import AppKit
import LexinemaCore

/// Pure AppKit `NSMenu` builder matching `macos/Runner/MainFlutterWindow.swift`.
/// Rebuilds the entire menu bar cleanly whenever the app language changes.
@MainActor
final class AppMenuBuilder: NSObject {
    private let onOpenSettings: () -> Void
    private let onCheckUpdates: () -> Void
    private let onQuickSearch: () -> Void

    init(
        onOpenSettings: @escaping () -> Void,
        onCheckUpdates: @escaping () -> Void,
        onQuickSearch: @escaping () -> Void
    ) {
        self.onOpenSettings = onOpenSettings
        self.onCheckUpdates = onCheckUpdates
        self.onQuickSearch = onQuickSearch
    }

    func installMainMenu() {
        let main = NSMenu(title: "Main")
        main.addItem(buildAppMenu())
        main.addItem(buildEditMenu())
        main.addItem(buildViewMenu())
        main.addItem(buildWindowMenu())
        main.addItem(buildHelpMenu())
        NSApp.mainMenu = main
    }

    private func buildAppMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Lexinema")

        menu.addItem(NSMenuItem(
            title: "About Lexinema",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ))
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "\(S.settings)…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updatesItem = NSMenuItem(
            title: "\(S.checkUpdates)…",
            action: #selector(handleCheckUpdates),
            keyEquivalent: ""
        )
        updatesItem.target = self
        menu.addItem(updatesItem)

        menu.addItem(.separator())

        let servicesMenu = NSMenu(title: "Services")
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = servicesMenu
        menu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(
            title: "Hide Lexinema",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        ))

        let hideOthers = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(hideOthers)

        menu.addItem(NSMenuItem(
            title: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        ))

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(
            title: "Quit Lexinema",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))

        let wrapper = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        wrapper.submenu = menu
        return wrapper
    }

    private func buildEditMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Edit")
        menu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        menu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        menu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        menu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))

        let pasteMatch = NSMenuItem(
            title: "Paste and Match Style",
            action: #selector(NSTextView.pasteAsPlainText(_:)),
            keyEquivalent: "v"
        )
        pasteMatch.keyEquivalentModifierMask = [.option, .shift, .command]
        menu.addItem(pasteMatch)

        menu.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        menu.addItem(.separator())

        for title in ["Find", "Spelling and Grammar", "Substitutions", "Transformations", "Speech"] {
            let sub = NSMenu(title: title)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }

        let wrapper = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        wrapper.submenu = menu
        return wrapper
    }

    private func buildViewMenu() -> NSMenuItem {
        let menu = NSMenu(title: "View")

        let quickSearch = NSMenuItem(
            title: "\(S.search)…",
            action: #selector(handleQuickSearch),
            keyEquivalent: "k"
        )
        quickSearch.target = self
        menu.addItem(quickSearch)

        let fullScreen = NSMenuItem(
            title: "Enter Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        menu.addItem(fullScreen)

        let wrapper = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        wrapper.submenu = menu
        return wrapper
    }

    private func buildWindowMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Window")
        menu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        menu.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))

        let wrapper = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        wrapper.submenu = menu
        NSApp.windowsMenu = menu
        return wrapper
    }

    private func buildHelpMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Help")
        let wrapper = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        wrapper.submenu = menu
        NSApp.helpMenu = menu
        return wrapper
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleCheckUpdates() {
        onCheckUpdates()
    }

    @objc private func handleQuickSearch() {
        onQuickSearch()
    }
}
