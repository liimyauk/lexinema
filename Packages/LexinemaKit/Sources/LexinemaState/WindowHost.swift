import CoreGraphics
import Foundation

// MARK: - WindowHost protocol

/// Multi-window host abstraction shared by `LexinemaState`, `LexinemaUI`,
/// and the native AppKit host (`WindowHostController`).
///
/// UI and state layers call `WindowHost` exclusively; unit tests inject
/// `RecordingWindowHost` or `NoopWindowHost` without spinning up AppKit windows.
@MainActor
public protocol WindowHost: AnyObject {
    /// Open or focus the Settings window.
    func openSettings() async

    /// Open or focus the Player window.
    func openPlayer() async

    /// Close the Player window and reset transient PiP / fullscreen / pin state.
    func closePlayer() async

    /// Resize the Player window to match the video dimensions.
    /// Returns `true` when the window frame was actually updated.
    func resizePlayer(width: Double, height: Double) async -> Bool

    /// Enter picture-in-picture mode (250pt high, pinned bottom-right with 16pt margin).
    func enterPictureInPicture(aspectRatio: Double) async -> Bool

    /// Exit picture-in-picture mode and restore the prior frame and always-on-top flag.
    func exitPictureInPicture() async -> Bool

    /// Whether the Player window is currently in picture-in-picture mode.
    var inPictureInPicture: Bool { get }

    /// Whether the Player window is pinned above normal windows.
    var playerAlwaysOnTop: Bool { get }

    /// Toggle always-on-top on the Player window.
    func setPlayerAlwaysOnTop(_ alwaysOnTop: Bool) async -> Bool

    /// Begin native drag-move for the Player window from the current pointer event.
    func startPlayerWindowDragging()

    /// Whether the Player window is currently in native fullscreen.
    var playerFullscreen: Bool { get }

    /// Request entering or exiting native fullscreen on the Player window.
    func setPlayerFullscreen(_ fullscreen: Bool) async -> Bool

    /// Register a callback invoked when system-initiated fullscreen changes finish.
    func setPlayerFullscreenListener(_ listener: (@MainActor (Bool) -> Void)?)

    /// Open or focus the Software Update window.
    func openUpdateWindow() async

    /// Refresh titles of already-open auxiliary windows after a language change.
    func syncTitles()
}

// MARK: - PiP contract formatting & geometry

/// Pure helper producing the `lexinema.window` contract log lines and AppKit
/// coordinate geometry for picture-in-picture transitions.
public enum PiPLogFormatter {
    /// Standard PiP height measured on the original app (250pt).
    public static let pipHeight: Double = 250

    /// Edge margin inside the screen's `visibleFrame` (16pt).
    public static let pipMargin: Double = 16

    /// Compute the PiP target frame in AppKit screen coordinates
    /// (origin at bottom-left, so bottom-right is `maxX - width - margin`, `minY + margin`).
    public static func pipFrame(aspectRatio: Double, visibleFrame: CGRect) -> CGRect {
        let ratio = (aspectRatio > 0 && aspectRatio.isFinite) ? aspectRatio : (16.0 / 9.0)
        let width = (pipHeight * ratio).rounded()
        let size = CGSize(width: width, height: pipHeight)
        let origin = CGPoint(
            x: visibleFrame.maxX - size.width - pipMargin,
            y: visibleFrame.minY + pipMargin
        )
        return CGRect(origin: origin, size: size)
    }

    /// Formats the enter-PiP contract line:
    /// `Entering picture in picture: from 200,108 1100x734 to 375x250 at 1109,659 area=0,25 1500x900 ratio=1.499`
    public static func enterLog(
        from: CGRect,
        to: CGSize,
        at: CGPoint,
        area: CGRect
    ) -> String {
        let ratio = from.height > 0 ? (from.width / from.height) : 0
        let ratioText = String(format: "%.3f", Double(ratio))
        return "Entering picture in picture: from \(formatRect(from)) to \(Int(to.width.rounded()))x\(Int(to.height.rounded())) at \(Int(at.x.rounded())),\(Int(at.y.rounded())) area=\(formatRect(area)) ratio=\(ratioText)"
    }

    /// Formats the exit-PiP contract line:
    /// `Leaving picture in picture: restore=200,108 1100x734 via=logical`
    public static func exitLog(restore: CGRect) -> String {
        "Leaving picture in picture: restore=\(formatRect(restore)) via=logical"
    }

    public static func formatRect(_ rect: CGRect) -> String {
        "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))"
    }
}

// MARK: - NoopWindowHost

/// No-op implementation for headless tests and default dependency slots.
@MainActor
public final class NoopWindowHost: WindowHost {
    public init() {}

    public func openSettings() async {}
    public func openPlayer() async {}
    public func closePlayer() async {}
    public func resizePlayer(width: Double, height: Double) async -> Bool { false }
    public func enterPictureInPicture(aspectRatio: Double) async -> Bool { false }
    public func exitPictureInPicture() async -> Bool { false }
    public var inPictureInPicture: Bool { false }
    public var playerAlwaysOnTop: Bool { false }
    public func setPlayerAlwaysOnTop(_ alwaysOnTop: Bool) async -> Bool { false }
    public func startPlayerWindowDragging() {}
    public var playerFullscreen: Bool { false }
    public func setPlayerFullscreen(_ fullscreen: Bool) async -> Bool { false }
    public func setPlayerFullscreenListener(_ listener: (@MainActor (Bool) -> Void)?) {}
    public func openUpdateWindow() async {}
    public func syncTitles() {}
}

// MARK: - RecordingWindowHost

/// Test spy recording every call sequence and simulating system fullscreen events.
@MainActor
public final class RecordingWindowHost: WindowHost {
    public private(set) var calls: [String] = []
    public private(set) var inPictureInPicture: Bool = false
    public private(set) var playerAlwaysOnTop: Bool = false
    public private(set) var playerFullscreen: Bool = false
    public var fullscreenListener: (@MainActor (Bool) -> Void)?

    public init() {}

    public func reset() {
        calls.removeAll()
        inPictureInPicture = false
        playerAlwaysOnTop = false
        playerFullscreen = false
        fullscreenListener = nil
    }

    public func openSettings() async {
        calls.append("openSettings")
    }

    public func openPlayer() async {
        calls.append("openPlayer")
    }

    public func closePlayer() async {
        calls.append("closePlayer")
        inPictureInPicture = false
        playerFullscreen = false
        playerAlwaysOnTop = false
    }

    public func resizePlayer(width: Double, height: Double) async -> Bool {
        calls.append("resizePlayer:\(width)x\(height)")
        return true
    }

    public func enterPictureInPicture(aspectRatio: Double) async -> Bool {
        calls.append("enterPictureInPicture:\(aspectRatio)")
        inPictureInPicture = true
        return true
    }

    public func exitPictureInPicture() async -> Bool {
        calls.append("exitPictureInPicture")
        let wasActive = inPictureInPicture
        inPictureInPicture = false
        return wasActive
    }

    public func setPlayerAlwaysOnTop(_ alwaysOnTop: Bool) async -> Bool {
        playerAlwaysOnTop = alwaysOnTop
        calls.append("setPlayerAlwaysOnTop:\(alwaysOnTop)")
        return true
    }

    public func startPlayerWindowDragging() {
        calls.append("startPlayerWindowDragging")
    }

    public func setPlayerFullscreen(_ fullscreen: Bool) async -> Bool {
        calls.append("setPlayerFullscreen:\(fullscreen)")
        playerFullscreen = fullscreen
        return true
    }

    public func setPlayerFullscreenListener(_ listener: (@MainActor (Bool) -> Void)?) {
        fullscreenListener = listener
    }

    /// Simulate a system-initiated fullscreen transition (traffic-light green button or ⌃⌘F).
    public func emitSystemFullscreen(_ fullscreen: Bool) {
        playerFullscreen = fullscreen
        calls.append("systemFullscreen:\(fullscreen)")
        fullscreenListener?(fullscreen)
    }

    public func openUpdateWindow() async {
        calls.append("openUpdateWindow")
    }

    public func syncTitles() {
        calls.append("syncTitles")
    }
}
