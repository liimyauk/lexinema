import Foundation

/// Normalizes a server base URL: trims whitespace, prepends `http://` if missing,
/// and strips trailing slashes.
public func normalizeServerBase(_ raw: String) -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { return value }
    if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
        value = "http://\(value)"
    }
    while value.hasSuffix("/") {
        value.removeLast()
    }
    return value
}

/// Probes candidate Emby/Jellyfin server URLs via `GET <base>/System/Info/Public`.
///
/// Preserves candidate order (preferred address first): returns the first normalized
/// address that responds with HTTP 200, or `nil` if all candidates fail.
public func probeServerAddresses(
    _ candidates: [String],
    transport: any HTTPTransport,
    timeout: TimeInterval = 2.0
) async -> String? {
    for candidate in candidates {
        let base = normalizeServerBase(candidate)
        if base.isEmpty { continue }
        guard let url = URL(string: "\(base)/System/Info/Public") else { continue }
        do {
            let res = try await withTimeout(seconds: timeout) {
                try await transport.get(
                    url,
                    headers: ["Accept": "application/json"],
                    timeout: timeout
                )
            }
            if res.statusCode == 200 {
                return base
            }
        } catch {
            continue
        }
    }
    return nil
}

/// Concurrent address probe returning the highest-priority reachable candidate.
/// Preserves candidate order priority when multiple candidates succeed.
public func probeServerAddressesConcurrently(
    _ candidates: [String],
    transport: any HTTPTransport,
    timeout: TimeInterval = 2.0
) async -> String? {
    let normalized = candidates.map(normalizeServerBase).filter { !$0.isEmpty }
    guard !normalized.isEmpty else { return nil }
    let results = await withTaskGroup(of: (Int, String?).self) { group in
        for (index, base) in normalized.enumerated() {
            guard let url = URL(string: "\(base)/System/Info/Public") else { continue }
            group.addTask {
                do {
                    let res = try await withTimeout(seconds: timeout) {
                        try await transport.get(
                            url,
                            headers: ["Accept": "application/json"],
                            timeout: timeout
                        )
                    }
                    return (index, res.statusCode == 200 ? base : nil)
                } catch {
                    return (index, nil)
                }
            }
        }
        var succeeded: [(Int, String)] = []
        for await (idx, base) in group {
            if let base { succeeded.append((idx, base)) }
        }
        return succeeded
    }
    return results.min(by: { $0.0 < $1.0 })?.1
}

/// Lightweight task timeout helper.
func withTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            throw URLError(.timedOut)
        }
        guard let result = try await group.next() else {
            throw URLError(.timedOut)
        }
        group.cancelAll()
        return result
    }
}
