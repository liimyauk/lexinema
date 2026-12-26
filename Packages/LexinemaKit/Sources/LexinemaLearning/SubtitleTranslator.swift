import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources

/// Dual-channel subtitle & word translator (port of `lib/learning/subtitle_translator.dart`).
///
/// 1. Primary: `https://translate.google.com/translate_a/single` (`client=gtx`)
/// 2. Fallback: `https://edge.microsoft.com/translate/translatetext` (Bearer from `/translate/auth`,
///    refreshed once on HTTP 401).
///
/// Persists results in `translation_cache` with LRU eviction bounded by `maxCacheBytes` (default 8 MiB)
/// and coalesces concurrent identical `(text, to)` requests.
public actor SubtitleTranslator {
    public static let subsystem = "lexinema.learning"
    public static let failedToReadCache = "Failed to read translation cache"
    public static let failedToWriteCache = "Failed to write translation cache"
    public static let defaultMaxCacheBytes = 8 * 1024 * 1024

    private static let maxMemoryCacheEntries = 256
    private static let touchFlushThreshold = 64

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"

    public let repository: LearningCacheRepository
    public let transport: any HTTPTransport
    public let log: AppLog?
    public let maxCacheBytes: Int
    public let timeout: TimeInterval
    private let clock: @Sendable () -> Date

    private var inFlight: [String: Task<String, Never>] = [:]
    private var memoryCache: [String: String] = [:]
    private var memoryOrder: [String] = []
    private var memoryHead = 0
    /// Coalesced LRU `last_access_ms` updates deferred off the cache-hit hot path and
    /// flushed before eviction (or when reaching `touchFlushThreshold` / explicit flush).
    private var pendingTouches: [String: Int] = [:]
    private var edgeToken: String?

    public init(
        repository: LearningCacheRepository,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        maxCacheBytes: Int = SubtitleTranslator.defaultMaxCacheBytes,
        timeout: TimeInterval = 8,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.transport = transport ?? URLSessionHTTPTransport(timeout: timeout)
        self.log = log
        self.maxCacheBytes = maxCacheBytes
        self.timeout = timeout
        self.clock = clock
    }

    public func translate(_ text: String, to: String = "zh-CN") async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let key = "\(to)::\(trimmed)"

        if let memHit = memoryCache[key] {
            recordTouch(key)
            return memHit
        }

        if let cached = repository.translation(key) {
            cacheInMemory(key, value: cached)
            recordTouch(key)
            return cached
        }

        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task<String, Never> {
            await self.translateRemote(key: key, trimmed: trimmed, to: to)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }

    /// Flushes deferred LRU `last_access_ms` updates to SQLite in a single transaction.
    public func flushPendingTouches() {
        guard !pendingTouches.isEmpty else { return }
        let touches = pendingTouches
        pendingTouches.removeAll(keepingCapacity: true)
        if touches.count == 1, let (key, ms) = touches.first {
            repository.touchTranslation(key, nowMs: ms)
            return
        }
        try? repository.db.transaction {
            for (key, ms) in touches {
                repository.touchTranslation(key, nowMs: ms)
            }
        }
    }

    public func translateAll(_ texts: [String], to: String = "zh-CN") async -> [String] {
        var results: [String] = []
        results.reserveCapacity(texts.count)
        for text in texts {
            results.append(await translate(text, to: to))
        }
        return results
    }

    public static func cacheKey(text: String, to: String) -> String {
        "\(to)::\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    // MARK: - Remote channels

    private func translateRemote(key: String, trimmed: String, to: String) async -> String {
        var output = await translateViaGoogle(trimmed, to: to)
        if output.isEmpty {
            output = await translateViaEdge(trimmed, to: to)
        }
        guard !output.isEmpty else { return "" }

        pendingTouches.removeValue(forKey: key)
        repository.putTranslation(cacheKey: key, translation: output, nowMs: nowMs())
        cacheInMemory(key, value: output)
        flushPendingTouches()
        let evicted = repository.evictTranslations(maxBytes: maxCacheBytes)
        if evicted > 0 {
            memoryCache.removeAll(keepingCapacity: true)
            memoryOrder.removeAll(keepingCapacity: true)
            memoryHead = 0
        }
        return output
    }

    private func recordTouch(_ key: String) {
        pendingTouches[key] = nowMs()
        if pendingTouches.count >= Self.touchFlushThreshold {
            flushPendingTouches()
        }
    }

    private func cacheInMemory(_ key: String, value: String) {
        guard maxCacheBytes > 0 else { return }
        if memoryCache.updateValue(value, forKey: key) == nil {
            memoryOrder.append(key)
            if memoryCache.count > Self.maxMemoryCacheEntries {
                let evicted = memoryOrder[memoryHead]
                memoryHead += 1
                memoryCache.removeValue(forKey: evicted)
                if memoryHead >= 64 && memoryHead * 2 >= memoryOrder.count {
                    memoryOrder.removeFirst(memoryHead)
                    memoryHead = 0
                }
            }
        }
    }

    private func translateViaGoogle(_ text: String, to: String) async -> String {
        var components = URLComponents(string: "https://translate.google.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: to),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text),
        ]
        guard let url = components?.url else { return "" }

        do {
            let response = try await transport.get(
                url,
                headers: ["User-Agent": Self.userAgent],
                timeout: timeout
            )
            guard response.statusCode == 200 else { return "" }
            guard let top = try JSONSerialization.jsonObject(with: response.body) as? [Any],
                  let segments = top.first as? [Any] else {
                return ""
            }
            var buffer = ""
            for seg in segments {
                if let pair = seg as? [Any], let piece = pair.first as? String {
                    buffer += piece
                }
            }
            return buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }

    private func translateViaEdge(_ text: String, to: String) async -> String {
        if edgeToken == nil {
            edgeToken = await fetchEdgeToken()
        }
        guard let token = edgeToken, !token.isEmpty else { return "" }

        var components = URLComponents(string: "https://edge.microsoft.com/translate/translatetext")
        components?.queryItems = [
            URLQueryItem(name: "from", value: "auto"),
            URLQueryItem(name: "to", value: to),
        ]
        guard let url = components?.url,
              let body = try? JSONSerialization.data(withJSONObject: [["Text": text]]) else {
            return ""
        }

        do {
            let first = try await transport.post(
                url,
                headers: [
                    "Authorization": "Bearer \(token)",
                    "Content-Type": "application/json",
                ],
                body: body,
                timeout: timeout
            )
            if first.statusCode == 401 {
                edgeToken = await fetchEdgeToken()
                guard let refreshed = edgeToken, !refreshed.isEmpty else { return "" }
                let retry = try await transport.post(
                    url,
                    headers: [
                        "Authorization": "Bearer \(refreshed)",
                        "Content-Type": "application/json",
                    ],
                    body: body,
                    timeout: timeout
                )
                return parseEdgeResponse(retry)
            }
            return parseEdgeResponse(first)
        } catch {
            return ""
        }
    }

    private func fetchEdgeToken() async -> String? {
        guard let url = URL(string: "https://edge.microsoft.com/translate/auth") else { return nil }
        do {
            let response = try await transport.get(url, timeout: timeout)
            guard response.statusCode == 200 else { return nil }
            let token = response.bodyString.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        } catch {
            return nil
        }
    }

    private func parseEdgeResponse(_ response: HTTPResponse) -> String {
        guard response.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: response.body) as? [[String: Any]],
              let first = list.first,
              let translations = first["Translations"] as? [[String: Any]] else {
            return ""
        }
        return translations.compactMap { $0["Text"] as? String }.joined()
    }

    private func nowMs() -> Int {
        Int((clock().timeIntervalSince1970 * 1000.0).rounded())
    }
}
