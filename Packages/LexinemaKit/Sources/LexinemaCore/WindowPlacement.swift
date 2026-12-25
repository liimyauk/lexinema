import Foundation

/// Main window geometry — port of `services/main_window_placement.dart`.
///
/// Persisted contract (measured in the original defaults domain):
/// ```
/// "window.main.placement" = "{\"version\":1,\"x\":56.0,\"y\":426.0,\"width\":720.0,\"height\":520.0,\"scale\":1.0,\"state\":\"normal\"}";
/// ```
/// The value is a **JSON string** (not a plist dictionary), key order is
/// `version, x, y, width, height, scale, state`, and every floating point
/// number carries a `.0`.
public struct WindowPlacement: Sendable, Equatable {
    public var version: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var scale: Double
    /// `normal` / `maximized` / `fullscreen` (the original measured value is `normal`).
    public var state: String

    public static let currentVersion = 1
    public static let normal = "normal"
    public static let maximized = "maximized"
    public static let fullscreen = "fullscreen"

    public init(
        version: Int = WindowPlacement.currentVersion,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        scale: Double = 1.0,
        state: String = WindowPlacement.normal
    ) {
        self.version = version
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scale = scale
        self.state = state
    }

    /// Byte-for-byte form of the original plist value.
    public func toJsonString() -> String {
        var out = "{"
        out += "\"version\":\(version),"
        out += "\"x\":\(JSONNumber.string(x)),"
        out += "\"y\":\(JSONNumber.string(y)),"
        out += "\"width\":\(JSONNumber.string(width)),"
        out += "\"height\":\(JSONNumber.string(height)),"
        out += "\"scale\":\(JSONNumber.string(scale)),"
        out += "\"state\":\(encodeJSONString(state))"
        out += "}"
        return out
    }

    public func toMap() -> [String: Any] {
        [
            "version": version,
            "x": x,
            "y": y,
            "width": width,
            "height": height,
            "scale": scale,
            "state": state,
        ]
    }

    public static func fromMap(_ map: [String: Any]) -> WindowPlacement {
        WindowPlacement(
            version: asInt(map["version"]) ?? currentVersion,
            x: asDouble(map["x"]) ?? 0,
            y: asDouble(map["y"]) ?? 0,
            width: asDouble(map["width"]) ?? 0,
            height: asDouble(map["height"]) ?? 0,
            scale: asDouble(map["scale"]) ?? 1.0,
            state: map["state"] as? String ?? normal
        )
    }

    /// Parse; returns nil when the JSON is malformed or has no usable size
    /// (the original falls back to a default window in that case).
    public static func tryParse(_ json: String?) -> WindowPlacement? {
        guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let map = object as? [String: Any] else {
            return nil
        }
        let placement = fromMap(map)
        if placement.width <= 0 || placement.height <= 0 { return nil }
        return placement
    }

    private static func asInt(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let n = value as? NSNumber, !isCFBoolean(n) { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func asDouble(_ value: Any?) -> Double? {
        guard let value else { return nil }
        if let n = value as? NSNumber, !isCFBoolean(n) { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

/// Window geometry platform capability (SwiftUI/AppKit side reads/writes the
/// real `NSWindow.frame`).
public protocol WindowGeometry: Sendable {
    func capture() async -> WindowPlacement?
    func apply(_ placement: WindowPlacement) async
}

/// Test / headless geometry backend: remembers the placement it was handed.
public final class InMemoryWindowGeometry: WindowGeometry, @unchecked Sendable {
    private let lock = NSLock()
    private var current: WindowPlacement?
    private var applied: [WindowPlacement] = []

    public init(current: WindowPlacement? = nil) {
        self.current = current
    }

    public func capture() async -> WindowPlacement? {
        withLock { current }
    }

    public func apply(_ placement: WindowPlacement) async {
        let mutate: @Sendable () -> Void = { [lock] in
            lock.lock()
            self.applied.append(placement)
            self.current = placement
            lock.unlock()
        }
        mutate()
    }

    /// Placements passed to `apply(_:)`, in order.
    public var appliedPlacements: [WindowPlacement] {
        withLock { applied }
    }

    /// Scoped lock helper — avoids `NSLock` in async contexts.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Reads / writes `window.main.placement` through `SettingsStore`.
public struct MainWindowPlacement: Sendable {
    public let settings: SettingsStore
    public let geometry: WindowGeometry

    public static let key = "window.main.placement"

    public init(settings: SettingsStore, geometry: WindowGeometry? = nil) {
        self.settings = settings
        self.geometry = geometry ?? InMemoryWindowGeometry()
    }

    /// Read back the saved placement (nil when absent / corrupt).
    public func read() async -> WindowPlacement? {
        WindowPlacement.tryParse(settings.raw(MainWindowPlacement.key) as? String)
    }

    /// Persist an explicit placement.
    public func save(_ placement: WindowPlacement) async {
        await settings.setValue(MainWindowPlacement.key, placement.toJsonString())
    }

    /// Capture the current window geometry and persist it; nil when no native
    /// window is available.
    public func captureAndSave() async -> WindowPlacement? {
        guard let placement = await geometry.capture() else { return nil }
        await save(placement)
        return placement
    }

    /// Apply the last saved placement at launch; false when nothing was saved
    /// or the platform could not apply it.
    public func restore() async -> Bool {
        guard let placement = await read() else { return false }
        await geometry.apply(placement)
        return true
    }
}
