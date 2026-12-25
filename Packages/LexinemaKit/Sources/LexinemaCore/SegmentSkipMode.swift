import Foundation

/// Intro / credits segment skip mode (`settings.player.introSkipMode` /
/// `settings.player.creditsSkipMode`).
///
/// The stored value is the enum name (the 1.0.0 bool `settings.player.skipIntro`
/// is deliberately ignored — no soft migration, matching the original).
public enum SegmentSkipMode: String, Sendable, CaseIterable {
    /// Off: don't query, don't show a button, don't auto-skip.
    case never
    /// Show button: use server segments, show a skip button while the segment plays.
    case ask
    /// Countdown (1.3.0): show the button with a 3-second countdown, auto-skip
    /// when it expires; the user can cancel or skip immediately.
    case countdown
    /// Auto detect: when the server has no segments, query an external database
    /// (IntroDB / TheIntroDB); still shows the skip button.
    case detect
    /// Auto skip: same lookup surface as `detect`, seeks to the segment end directly.
    case auto

    public var name: String { rawValue }

    public var label: String {
        switch self {
        case .never: return S.skipModeOff
        case .ask: return S.skipModeShowButton
        case .countdown: return S.currentLanguage == .simplifiedChinese ? "倒计时跳过" : "Countdown (3s)"
        case .detect: return S.skipModeAutoDetect
        case .auto: return S.skipModeAutoSkip
        }
    }

    public static func fromName(_ name: String?) -> SegmentSkipMode {
        guard let name, let hit = SegmentSkipMode(rawValue: name) else { return .never }
        return hit
    }
}

/// Whether this mode needs an external database (IntroDB) fallback lookup.
public func segmentModeWantsExternalLookup(_ mode: SegmentSkipMode) -> Bool {
    mode == .detect || mode == .countdown || mode == .auto
}

/// Whether this mode shows a skip button while a segment is active (ask / countdown / detect).
public func segmentModeShowsButton(_ mode: SegmentSkipMode) -> Bool {
    mode == .ask || mode == .countdown || mode == .detect
}
