import Foundation
import Observation

/// High-frequency playback timeline state isolated from `PlayerViewModel`.
///
/// Only lightweight leaves (scrubber bar, timecode labels, active learning
/// subtitle overlay, danmaku canvas, and segment-skip capsule) read properties
/// on this object, so 10–30Hz `time-pos` ticks never trigger layout passes in
/// `MPVVideoView`, side drawers, or the control bar chrome.
@Observable
@MainActor
public final class PlayerTimelineState {
    public var positionSec: Double {
        didSet { syncDisplayWholeSecond() }
    }
    public var durationSec: Double
    public var bufferedSec: Double
    public var scrubbingPositionSec: Double? {
        didSet { syncDisplayWholeSecond() }
    }
    public var networkSpeedBytesPerSec: Double
    /// Discrete whole second of `displayPositionSec` so timecode labels update at 1Hz instead of 10–30Hz.
    public private(set) var displayWholeSecond: Int

    public init(
        positionSec: Double = 0,
        durationSec: Double = 0,
        bufferedSec: Double = 0,
        scrubbingPositionSec: Double? = nil,
        networkSpeedBytesPerSec: Double = 0
    ) {
        self.positionSec = positionSec
        self.durationSec = durationSec
        self.bufferedSec = bufferedSec
        self.scrubbingPositionSec = scrubbingPositionSec
        self.networkSpeedBytesPerSec = networkSpeedBytesPerSec
        let display = scrubbingPositionSec ?? positionSec
        self.displayWholeSecond = display.isFinite && display > 0 ? Int(display.rounded(.down)) : 0
    }

    private func syncDisplayWholeSecond() {
        let display = scrubbingPositionSec ?? positionSec
        let next = display.isFinite && display > 0 ? Int(display.rounded(.down)) : 0
        if displayWholeSecond != next {
            displayWholeSecond = next
        }
    }

    /// Position shown in the scrubber and timecode label (tracks thumb while dragging).
    public var displayPositionSec: Double {
        scrubbingPositionSec ?? positionSec
    }

    /// Playback position in milliseconds.
    public var positionMs: Int {
        Int((max(0, positionSec) * 1000.0).rounded())
    }

    /// Normalized progress in `0...1`.
    public var progress: Double {
        guard durationSec > 0, durationSec.isFinite else { return 0 }
        return min(max(displayPositionSec / durationSec, 0), 1)
    }

    /// Normalized buffered progress in `0...1`.
    public var bufferedProgress: Double {
        guard durationSec > 0, durationSec.isFinite else { return 0 }
        return min(max(bufferedSec / durationSec, 0), 1)
    }

    public func reset() {
        if positionSec != 0 { positionSec = 0 }
        if durationSec != 0 { durationSec = 0 }
        if bufferedSec != 0 { bufferedSec = 0 }
        if scrubbingPositionSec != nil { scrubbingPositionSec = nil }
        if networkSpeedBytesPerSec != 0 { networkSpeedBytesPerSec = 0 }
        if displayWholeSecond != 0 { displayWholeSecond = 0 }
    }

    /// Formats seconds as `m:ss` or `h:mm:ss`.
    public static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
