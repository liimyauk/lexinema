import Foundation

/// Telemetry — port of `services/telemetry_service.dart`.
///
/// Only the persisted contract is recoverable (measured in the original defaults):
/// ```
/// telemetry.installId   = "zR9lKK16-TO3s0K-Nsz2wQ"   // 8-6-6 base62, first launch
/// telemetry.lastPingDay = "2026-10-16"                // ISO day, once per day
/// settings.telemetry.enabled                          // "send anonymous usage data"
/// ```
/// The keys' generation timing, shape and once-per-day budget are replicated,
/// **no network request is made** (the `/v1/telemetry/ping` host and fields are
/// unknown). The switch defaults to true (the original machine never touched
/// it yet had both keys written).
public struct TelemetryService: Sendable {
    public static let subsystem = "lexinema.telemetry"

    public let settings: SettingsStore
    private let generator: @Sendable () -> String

    /// `installId` shape: 8-6-6 groups (measured from the sample).
    public static let groupLengths = [8, 6, 6]

    public static let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

    public init(settings: SettingsStore, generator: (@Sendable () -> String)? = nil) {
        self.settings = settings
        self.generator = generator ?? { TelemetryService.generateInstallId() }
    }

    /// Launch initialisation: generate `telemetry.installId` on first launch;
    /// when the switch is on, write `telemetry.lastPingDay` once per day.
    public func initialize(now: @Sendable () -> Date = { Date() }) async {
        if settings.telemetryInstallId == nil {
            await settings.setTelemetryInstallId(generator())
        }
        guard settings.telemetryEnabled else { return }
        let today = TelemetryService.formatDay(now())
        if settings.telemetryLastPingDay != today {
            // Placeholder ping: no request is sent; only the "pinged today"
            // budget is recorded.
            await settings.setTelemetryLastPingDay(today)
        }
    }

    /// `zR9lKK16-TO3s0K-Nsz2wQ` shape: three base62 groups joined by `-`.
    public static func generateInstallId(using random: some RandomNumberGenerator = SystemRandomNumberGenerator()) -> String {
        var rng = random
        var groups: [String] = []
        groups.reserveCapacity(groupLengths.count)
        for length in groupLengths {
            var group = ""
            group.reserveCapacity(length)
            for _ in 0..<length {
                let index = Int.random(in: 0..<alphabet.count, using: &rng)
                group.append(alphabet[alphabet.index(alphabet.startIndex, offsetBy: index)])
            }
            groups.append(group)
        }
        return groups.joined(separator: "-")
    }

    /// `2026-10-16` (local calendar day, zero-padded).
    public static func formatDay(_ time: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: time)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
