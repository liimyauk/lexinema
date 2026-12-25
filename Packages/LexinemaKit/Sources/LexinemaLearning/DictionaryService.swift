import Foundation
import LexinemaCore
import LexinemaDatabase

/// Dictionary lookup service backed by `LearningCacheRepository` (`dictionary_cache`).
///
/// Uses bare lowercase word keys (e.g. `"hello"`) so lookups stay disjoint from
/// any other cache rows. Never caches empty results and coalesces concurrent
/// lookups for the same word.
public actor DictionaryService {
    public static let subsystem = "lexinema.learning"
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60

    public let repository: LearningCacheRepository
    public let client: DictionaryClient
    public let log: AppLog?
    public let maxAge: TimeInterval
    private let clock: @Sendable () -> Date

    private var memoryCache: [String: DictionaryEntry] = [:]
    private var inFlight: [String: Task<DictionaryEntry, Error>] = [:]

    public init(
        repository: LearningCacheRepository,
        client: DictionaryClient = DictionaryClient(),
        log: AppLog? = nil,
        maxAge: TimeInterval = DictionaryService.defaultMaxAge,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.client = client
        self.log = log
        self.maxAge = maxAge
        self.clock = clock
    }

    public func lookup(_ word: String) async throws -> DictionaryEntry {
        let key = Self.cacheKey(for: word)
        guard !key.isEmpty else {
            throw DictionaryError("\(DictionaryClient.lookupFailed): empty word")
        }

        if let mem = memoryCache[key], mem.hasContent {
            return mem
        }

        if let cachedJson = repository.dictionaryEntry(key),
           let fetchedAtMs = repository.dictionaryFetchedAt(key) {
            let entry = DictionaryEntry.decode(cachedJson, fallbackWord: word)
            let fetchedDate = Date(timeIntervalSince1970: Double(fetchedAtMs) / 1000.0)
            let isFresh = fetchedDate > clock().addingTimeInterval(-maxAge)
            if entry.hasContent && isFresh {
                memoryCache[key] = entry
                return entry
            }
        }

        if let existing = inFlight[key] {
            return try await existing.value
        }

        let client = self.client
        let task = Task<DictionaryEntry, Error> {
            try await client.lookup(word)
        }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }

        let entry = try await task.value
        guard entry.hasContent else {
            throw DictionaryError("\(DictionaryClient.lookupFailed): empty result")
        }

        memoryCache[key] = entry
        let nowMs = Int((clock().timeIntervalSince1970 * 1000.0).rounded())
        repository.putDictionaryEntry(
            cacheKey: key,
            entryJson: entry.encode(),
            fetchedAtMs: nowMs
        )
        return entry
    }

    public var cachedCount: Int {
        repository.dictionaryCount()
    }

    public func clearMemory() {
        memoryCache.removeAll()
    }

    /// Bare lowercase word key (e.g. `"hello"`), used only for dictionary rows.
    public static func cacheKey(for word: String) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
