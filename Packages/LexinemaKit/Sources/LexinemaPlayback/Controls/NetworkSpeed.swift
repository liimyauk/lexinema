import Foundation

/// Sliding-window network download speed sampler (port of `lib/playback/network_speed.dart`).
public struct NetworkSpeed: Sendable, Equatable {
    public let windowSize: Int
    private var samples: [Double] = []

    public init(windowSize: Int = 5) {
        self.windowSize = max(1, windowSize)
    }

    /// Window average in bytes/sec (0 when empty).
    public var bytesPerSecond: Double {
        guard !samples.isEmpty else { return 0 }
        return samples.reduce(0, +) / Double(samples.count)
    }

    public mutating func add(_ sampleBytesPerSecond: Double) {
        let value = sampleBytesPerSecond.isFinite ? max(0, sampleBytesPerSecond) : 0
        samples.append(value)
        while samples.count > windowSize {
            samples.removeFirst()
        }
    }

    public mutating func clear() {
        samples.removeAll(keepingCapacity: true)
    }

    public func format() -> String {
        Self.formatBytesPerSecond(bytesPerSecond)
    }

    public static func formatBytesPerSecond(_ bytes: Double) -> String {
        guard bytes.isFinite, bytes > 0 else { return "0 B/s" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = bytes
        var unit = 0
        while value >= 1024.0 && unit < units.count - 1 {
            value /= 1024.0
            unit += 1
        }
        let text: String
        if value >= 100 {
            text = String(Int(value.rounded()))
        } else if value >= 10 {
            text = String(format: "%.1f", value)
        } else {
            text = String(format: "%.2f", value)
        }
        return "\(text) \(units[unit])"
    }
}
