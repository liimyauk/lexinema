import AppKit
import Foundation

/// Logical keyboard actions supported by the Lexinema Player window
/// (port of `lib/ui/widgets/player/player_keyboard_shortcuts.dart`).
public enum PlayerKeyAction: Sendable, Equatable {
    case playPause
    case seek(seconds: Int)
    case volume(delta: Double)
    case toggleMute
    case toggleFullscreen
    case escape
    case previousSentence
    case nextSentence
    case repeatSentence
    case toggleAlwaysOnTop
    case toggleTranslation
    case speedDown
    case speedUp
    case speedReset
    case videoVersions

    // macOS virtual key codes (ANSI layout-independent for navigation/control keys).
    public static let keyCodeSpace: UInt16 = 49
    public static let keyCodeEscape: UInt16 = 53
    public static let keyCodeLeftArrow: UInt16 = 123
    public static let keyCodeRightArrow: UInt16 = 124
    public static let keyCodeDownArrow: UInt16 = 125
    public static let keyCodeUpArrow: UInt16 = 126

    /// Pure key-event resolver suitable for deterministic offline unit tests.
    ///
    /// Events carrying Command, Control, or Option modifiers are ignored so
    /// system/menu shortcuts (`⌘Q`, `⌘W`, `⌃⌘F`, etc.) continue to work.
    public static func resolve(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: NSEvent.ModifierFlags
    ) -> PlayerKeyAction? {
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            return nil
        }

        let shift = modifiers.contains(.shift)

        // Navigation & special virtual keys first.
        switch keyCode {
        case keyCodeSpace:
            return shift ? nil : .playPause
        case keyCodeEscape:
            return .escape
        case keyCodeLeftArrow:
            return shift ? .previousSentence : .seek(seconds: -5)
        case keyCodeRightArrow:
            return shift ? .nextSentence : .seek(seconds: 5)
        case keyCodeUpArrow:
            return shift ? nil : .volume(delta: 5)
        case keyCodeDownArrow:
            return shift ? nil : .volume(delta: -5)
        default:
            break
        }

        guard let raw = charactersIgnoringModifiers, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()

        switch lower {
        case "m":
            return shift ? nil : .toggleMute
        case "f":
            return shift ? nil : .toggleFullscreen
        case "a":
            return shift ? nil : .previousSentence
        case "d":
            return shift ? nil : .nextSentence
        case "r":
            return shift ? nil : .repeatSentence
        case "t":
            return shift ? .toggleTranslation : .toggleAlwaysOnTop
        case "v":
            return shift ? .videoVersions : nil
        case "[":
            return shift ? nil : .speedDown
        case "]":
            return shift ? nil : .speedUp
        case "\\":
            return shift ? nil : .speedReset
        default:
            return nil
        }
    }
}

/// AppKit local `.keyDown` monitor scoped to the Player window.
///
/// Prevents macOS `Slider` / button focus rings from hijacking arrow keys or
/// Space, while leaving text fields (`NSText` / `NSTextView` first responders)
/// completely untouched.
@MainActor
public final class PlayerKeyboardMonitor {
    private var monitor: Any?
    private weak var targetWindow: NSWindow?

    public init() {}

    public var isRunning: Bool {
        monitor != nil
    }

    public func start(
        window: NSWindow?,
        onAction: @escaping @MainActor (PlayerKeyAction) -> Bool
    ) {
        stop()
        targetWindow = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Never swallow typing inside search boxes or text inputs.
            if event.window?.firstResponder is NSText {
                return event
            }
            guard let action = PlayerKeyAction.resolve(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifiers: event.modifierFlags
            ) else {
                return event
            }
            let eventWindowId = event.window.map { ObjectIdentifier($0) }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if let expected = self.targetWindow, ObjectIdentifier(expected) != eventWindowId {
                    return false
                }
                return onAction(action)
            }
            return handled ? nil : event
        }
    }

    public func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        targetWindow = nil
    }
}
