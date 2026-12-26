import Foundation

/// Multi-address connection plan stored in `sources.connections_json`.
/// Port of `lib/sources/plex/plex_connections.dart`.
public struct PlexConnectionPlan: Sendable, Equatable {
    public var candidates: [String]
    public var preferred: String?

    public static let empty = PlexConnectionPlan()

    public init(candidates: [String] = [], preferred: String? = nil) {
        self.candidates = candidates
        self.preferred = (preferred?.isEmpty == true) ? nil : preferred
    }

    public var isEmpty: Bool {
        candidates.isEmpty && preferred == nil
    }

    /// Priority-ordered unique candidates: `preferred` first, then `candidates` preserving order.
    public var ordered: [String] {
        var out: [String] = []
        if let preferred, !preferred.isEmpty {
            out.append(preferred)
        }
        for candidate in candidates where !candidate.isEmpty && !out.contains(candidate) {
            out.append(candidate)
        }
        return out
    }

    public func toJson() -> [String: Any] {
        var out: [String: Any] = ["candidates": candidates]
        if let preferred {
            out["preferred"] = preferred
        }
        return out
    }

    public static func fromJson(_ decoded: Any?) -> PlexConnectionPlan {
        guard let map = decoded as? [String: Any] else { return .empty }
        let list = (map["candidates"] as? [Any])?.map { "\($0)" } ?? []
        let preferredRaw = map["preferred"] as? String
        let preferred = (preferredRaw?.isEmpty == false) ? preferredRaw : nil
        return PlexConnectionPlan(candidates: list, preferred: preferred)
    }
}

/// Decodes `sources.connections_json` safely (invalid JSON returns `.empty`).
public func decodePlexConnections(_ json: String?) -> PlexConnectionPlan {
    guard let json, !json.isEmpty,
          let data = json.data(using: .utf8),
          let decoded = try? JSONSerialization.jsonObject(with: data) else {
        return .empty
    }
    return PlexConnectionPlan.fromJson(decoded)
}

/// Encodes a `PlexConnectionPlan` to a JSON string.
public func encodePlexConnections(_ plan: PlexConnectionPlan) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: plan.toJson(), options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        return "{\"candidates\":[]}"
    }
    return text
}

/// Deduplicates plex.tv connection URIs while preserving order (local before relay).
public func planFromResources(_ uris: [String], preferred: String? = nil) -> PlexConnectionPlan {
    var candidates: [String] = []
    for uri in uris where !uri.isEmpty && !candidates.contains(uri) {
        candidates.append(uri)
    }
    return PlexConnectionPlan(candidates: candidates, preferred: preferred)
}

/// Normalizes a Plex server URL (prepends `http://` if missing, strips trailing slashes).
public func normalizePlexBase(_ raw: String) -> String {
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

/// Probes Plex candidate URLs via `GET <base>/identity`, returning the first HTTP 200 match.
public func probePlexAddresses(
    _ candidates: [String],
    transport: any HTTPTransport,
    token: String? = nil,
    timeout: TimeInterval = 2.0
) async -> String? {
    var mutableHeaders = ["Accept": "application/json"]
    if let token, !token.isEmpty {
        mutableHeaders["X-Plex-Token"] = token
    }
    let headers = mutableHeaders
    for candidate in candidates {
        let base = normalizePlexBase(candidate)
        if base.isEmpty { continue }
        guard let url = URL(string: "\(base)/identity") else { continue }
        do {
            let res = try await withTimeout(seconds: timeout) {
                try await transport.get(url, headers: headers, timeout: timeout)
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

/// Concurrent Plex address probe via `GET <base>/identity`.
/// Preserves candidate order priority when multiple candidates succeed.
public func probePlexAddressesConcurrently(
    _ candidates: [String],
    transport: any HTTPTransport,
    token: String? = nil,
    timeout: TimeInterval = 2.0
) async -> String? {
    let normalized = candidates.map(normalizePlexBase).filter { !$0.isEmpty }
    guard !normalized.isEmpty else { return nil }
    var mutableHeaders = ["Accept": "application/json"]
    if let token, !token.isEmpty {
        mutableHeaders["X-Plex-Token"] = token
    }
    let headers = mutableHeaders
    let results = await withTaskGroup(of: (Int, String?).self) { group in
        for (index, base) in normalized.enumerated() {
            guard let url = URL(string: "\(base)/identity") else { continue }
            group.addTask {
                do {
                    let res = try await withTimeout(seconds: timeout) {
                        try await transport.get(url, headers: headers, timeout: timeout)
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
