import Foundation

/// Player subtitle style — the **player-side** style (separate from the
/// learner style in `settings.learning.subtitleStyle`; the original app keeps
/// the two independent).
///
/// Persisted as the single JSON key `settings.player.subtitleStyle` with a
/// fixed key order: `fontColor`, `backgroundColor`, `backgroundOpacity`,
/// `positionPercent`. Decoding tolerates missing / bad values and falls back
/// per field.
public struct PlayerSubtitleStyle: Sendable, Equatable, Hashable {
    public var fontColor: UInt32
    public var backgroundColor: UInt32
    public var backgroundOpacity: Double
    public var positionPercent: Double

    public init(
        fontColor: UInt32,
        backgroundColor: UInt32,
        backgroundOpacity: Double,
        positionPercent: Double
    ) {
        self.fontColor = fontColor
        self.backgroundColor = backgroundColor
        self.backgroundOpacity = backgroundOpacity
        self.positionPercent = positionPercent
    }

    /// Defaults share the learner style's swatch (original `#D8D8D8` / black
    /// 55%), position pinned 8% above the bottom edge.
    public static let fallback = PlayerSubtitleStyle(
        fontColor: 0xFFD8D8D8,
        backgroundColor: 0xFF000000,
        backgroundOpacity: 0.55,
        positionPercent: 8
    )

    /// Subtitle scale (slider `player_subtitle_scale_slider`).
    public static let minScale = 0.5
    public static let maxScale = 2.0
    public static let scaleStep = 0.05

    /// Position (distance from the bottom, percent): 0 = bottom edge, 40 = mid-lower.
    public static let minPositionPercent = 0.0
    public static let maxPositionPercent = 40.0

    public static let fontColorOptions: [UInt32] = [0xFFFFFFFF, 0xFFD8D8D8, 0xFFFFD60A, 0xFF0A84FF, 0xFF32D74B, 0xFFBF5AF2]
    public static let backgroundOptions: [UInt32] = [0xFF000000, 0xFF1B1B1D, 0xFFFFFFFF, 0xFF0A84FF, 0xFFBF5AF2, 0xFF32D74B]

    /// Clamp the opacity to 0…1 and the position to the allowed range.
    public func clamped() -> PlayerSubtitleStyle {
        var copy = self
        copy.backgroundOpacity = min(max(backgroundOpacity, 0), 1)
        copy.positionPercent = min(max(positionPercent, Self.minPositionPercent), Self.maxPositionPercent)
        return copy
    }

    public func toJson() -> [String: Any] {
        [
            "fontColor": Int(fontColor),
            "backgroundColor": Int(backgroundColor),
            "backgroundOpacity": backgroundOpacity,
            "positionPercent": positionPercent,
        ]
    }

    /// Encoded JSON with the fixed key order.
    public func encode() -> String {
        var out = "{"
        out += "\"fontColor\":\(fontColor),"
        out += "\"backgroundColor\":\(backgroundColor),"
        out += "\"backgroundOpacity\":\(JSONNumber.string(backgroundOpacity)),"
        out += "\"positionPercent\":\(JSONNumber.string(positionPercent))"
        out += "}"
        return out
    }

    public static func fromJson(_ json: [String: Any]) -> PlayerSubtitleStyle {
        func uintOf(_ key: String, _ fallback: UInt32) -> UInt32 {
            guard let value = json[key] else { return fallback }
            if let n = value as? NSNumber, !isCFBoolean(n) { return UInt32(truncatingIfNeeded: n.int64Value) }
            if let s = value as? String, let parsed = UInt32(s) { return parsed }
            return fallback
        }
        func doubleOf(_ key: String, _ fallback: Double) -> Double {
            guard let value = json[key] else { return fallback }
            if let n = value as? NSNumber, !isCFBoolean(n) { return n.doubleValue }
            if let s = value as? String, let parsed = Double(s) { return parsed }
            return fallback
        }
        let style = PlayerSubtitleStyle(
            fontColor: uintOf("fontColor", fallback.fontColor),
            backgroundColor: uintOf("backgroundColor", fallback.backgroundColor),
            backgroundOpacity: doubleOf("backgroundOpacity", fallback.backgroundOpacity),
            positionPercent: doubleOf("positionPercent", fallback.positionPercent)
        )
        return style.clamped()
    }

    /// Decode the persisted string; empty / corrupt input falls back to
    /// `.fallback` (never throws, never interrupts playback).
    public static func decode(_ raw: String?) -> PlayerSubtitleStyle {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .fallback
        }
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let map = object as? [String: Any] else {
            return .fallback
        }
        return fromJson(map)
    }

    public func copyWith(
        fontColor: UInt32? = nil,
        backgroundColor: UInt32? = nil,
        backgroundOpacity: Double? = nil,
        positionPercent: Double? = nil
    ) -> PlayerSubtitleStyle {
        PlayerSubtitleStyle(
            fontColor: fontColor ?? self.fontColor,
            backgroundColor: backgroundColor ?? self.backgroundColor,
            backgroundOpacity: backgroundOpacity ?? self.backgroundOpacity,
            positionPercent: positionPercent ?? self.positionPercent
        )
    }
}
