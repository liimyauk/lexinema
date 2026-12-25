import XCTest
@testable import LexinemaCore

/// Support helpers shared by the LexinemaCore tests.
enum TestSupport {
    /// A scratch directory under the system temp dir, unique per test.
    static func makeTempDirectory(_ prefix: String = "lexinema_core_tests") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Fixed wall clock for timestamp tests (local time 2026-10-16 08:58:31.232).
    static func fixedDate() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = DateComponents(year: 2026, month: 10, day: 16, hour: 8, minute: 58, second: 31, nanosecond: 232_000_000)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 1_792_000_000)
    }

    /// Deterministic RNG (SplitMix64) for generated-value tests.
    struct SeededRNG: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}

/// Reads every `.log` file in a `logs` directory, in name order.
enum LogFixtures {
    static func text(inLogsOf dir: URL) -> String {
        let logs = dir.appendingPathComponent("logs")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        var out = ""
        for name in names.sorted() where name.hasSuffix(".log") {
            out += (try? String(contentsOf: logs.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        return out
    }
}

/// A clock that can be advanced between requests in log-timing tests.
final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) { value = start }

    var now: Date { lock.lock(); defer { lock.unlock() }; return value }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

/// Read a fixture from the repo root (`Fixtures/...` or `Resources/...`) relative to the package.
enum Fixtures {
    static var repoRoot: URL {
        // .../Packages/LexinemaKit/Tests/LexinemaCoreTests/<file>
        let file = URL(fileURLWithPath: #filePath)
        return file
            .deletingLastPathComponent() // test folder
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LexinemaKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
    }

    static func text(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
