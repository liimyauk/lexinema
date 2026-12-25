import Foundation

/// Pure volume composition model separating user base volume (0–100), boost (0–100%), and mute
/// (port of `lib/playback/volume_model.dart`).
public enum VolumeModel {
    public static let maxBoostPercent = 100

    /// Effective volume sent to libmpv (`0–200`; `0` when muted).
    public static func effectiveVolume(base: Double, boostPercent: Int, muted: Bool) -> Double {
        if muted { return 0 }
        let b = min(max(base, 0.0), 100.0)
        let p = min(max(boostPercent, 0), maxBoostPercent)
        return b * (1.0 + Double(p) / 100.0)
    }

    /// Recovers user base volume from libmpv's reported volume.
    /// Returns nil while muted or boosted so slider position is not corrupted.
    public static func baseVolumeFromMpv(mpvVolume: Double, boostPercent: Int, muted: Bool) -> Double? {
        if muted || boostPercent != 0 { return nil }
        return min(max(mpvVolume, 0.0), 100.0)
    }

    /// Toggles mute while remembering the user's pre-mute base volume (0 falls back to 100 on unmute).
    public static func toggleMute(
        muted: Bool,
        currentBase: Double,
        previousBase: Double
    ) -> (base: Double, muted: Bool) {
        if !muted {
            return (base: currentBase > 0 ? currentBase : 100.0, muted: true)
        }
        return (base: min(max(previousBase, 0.0), 100.0), muted: false)
    }
}
