import Foundation

/// Per-source, per-section TTL freshness cache over remote media server catalogs.
/// Port of `lib/services/remote_media_catalog_service.dart`.
///
/// Search queries and paginated/filtered `page(...)` calls are intentionally uncached.
public actor RemoteMediaCatalogService {
    private struct CacheEntry<T: Sendable>: Sendable {
        let value: T
        let storedAt: Date
    }

    public let freshness: TimeInterval
    private let clock: @Sendable () -> Date

    private var viewsCache: [String: CacheEntry<[CatalogView]>] = [:]
    private var itemsCache: [String: CacheEntry<[CatalogItem]>] = [:]
    private var filtersCache: [String: CacheEntry<CatalogFilters>] = [:]

    private var nextFlightId: UInt64 = 0
    private var invalidationEpoch: UInt64 = 0
    private var sourceEpochs: [String: UInt64] = [:]
    private var inFlightViews: [String: (id: UInt64, task: Task<[CatalogView], Error>)] = [:]
    private var inFlightItems: [String: (id: UInt64, task: Task<[CatalogItem], Error>)] = [:]
    private var inFlightFilters: [String: (id: UInt64, task: Task<CatalogFilters, Error>)] = [:]

    public init(
        freshness: TimeInterval = 300,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.freshness = freshness
        self.clock = clock
    }

    // MARK: - Emby / Jellyfin

    public func views(for source: JellyfinEmbySource, force: Bool = false) async throws -> [CatalogView] {
        try await cachedViews(sourceId: source.id, force: force) {
            try await source.catalogViews()
        }
    }

    public func items(for source: JellyfinEmbySource, viewId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "view:\(viewId)", force: force) {
            try await source.catalogItems(viewId: viewId)
        }
    }

    public func latest(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "latest", force: force) {
            try await source.latestItems(limit: limit)
        }
    }

    public func latestForView(for source: JellyfinEmbySource, viewId: String, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "latest:\(viewId)", force: force) {
            try await source.latestItems(parentId: viewId, limit: limit)
        }
    }

    public func randomPicks(for source: JellyfinEmbySource, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "random", force: force) {
            try await source.randomItems(limit: limit)
        }
    }

    public func collections(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "collections", force: force) {
            try await source.collectionItems(limit: limit)
        }
    }

    public func topRatedUnwatched(for source: JellyfinEmbySource, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "topRatedUnwatched", force: force) {
            try await source.topRatedUnwatchedItems(limit: limit)
        }
    }

    public func recentlyPlayed(for source: JellyfinEmbySource, limit: Int = 6, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "recentlyPlayed", force: force) {
            try await source.recentlyPlayedItems(limit: limit)
        }
    }

    public func similar(for source: JellyfinEmbySource, itemId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "similar:\(itemId)", force: force) {
            try await source.similarItems(itemId: itemId)
        }
    }

    public func resume(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "resume", force: force) {
            try await source.resumeItems(limit: limit)
        }
    }

    public func favorites(for source: JellyfinEmbySource, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "favorites", force: force) {
            try await source.favoriteItems()
        }
    }

    public func nextUp(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.id, section: "nextUp", force: force) {
            try await source.nextUpItems(limit: limit)
        }
    }

    public func page(
        for source: JellyfinEmbySource,
        parentId: String,
        query: CatalogQuery,
        startIndex: Int = 0,
        limit: Int = 100,
        recursive: Bool = true,
        includeItemTypes: String = "Movie,Series"
    ) async throws -> CatalogPage? {
        try await source.catalogPage(
            parentId: parentId,
            query: query,
            startIndex: startIndex,
            limit: limit,
            recursive: recursive,
            includeItemTypes: includeItemTypes
        )
    }

    public func search(for source: JellyfinEmbySource, term: String, parentId: String? = nil) async throws -> [CatalogItem] {
        try await source.searchItems(term: term, parentId: parentId)
    }

    public func filters(for source: JellyfinEmbySource, parentId: String? = nil) async throws -> CatalogFilters {
        try await source.filters(parentId: parentId)
    }

    public func filtersRelaxed(for source: JellyfinEmbySource, parentId: String, force: Bool = false) async throws -> CatalogFilters {
        let sourceId = source.id
        let key = "\(sourceId):filters:\(parentId)"
        if !force, let hit = filtersCache[key], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        if !force, let existing = inFlightFilters[key] {
            return try await existing.task.value
        }
        let flightId = allocateFlightId()
        let epoch = currentEpoch(for: sourceId)
        let task = Task { try await source.filtersWithFallback(parentId: parentId) }
        inFlightFilters[key] = (flightId, task)
        do {
            let value = try await task.value
            if currentEpoch(for: sourceId) == epoch {
                filtersCache[key] = CacheEntry(value: value, storedAt: clock())
            }
            if inFlightFilters[key]?.id == flightId {
                inFlightFilters.removeValue(forKey: key)
            }
            return value
        } catch {
            if inFlightFilters[key]?.id == flightId {
                inFlightFilters.removeValue(forKey: key)
            }
            throw error
        }
    }

    // MARK: - Plex

    public func views(for source: PlexSource, force: Bool = false) async throws -> [CatalogView] {
        try await cachedViews(sourceId: source.config.id, force: force) {
            try await source.catalogViews()
        }
    }

    public func items(for source: PlexSource, viewId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "view:\(viewId)", force: force) {
            try await source.catalogItems(viewId: viewId)
        }
    }

    public func latest(for source: PlexSource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "latest", force: force) {
            try await source.catalogLatest(limit: limit)
        }
    }

    public func latestForView(for source: PlexSource, viewId: String, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "latest:\(viewId)", force: force) {
            try await source.catalogLatestForView(viewId: viewId, limit: limit)
        }
    }

    public func resume(for source: PlexSource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "resume", force: force) {
            try await source.catalogResume(limit: limit)
        }
    }

    public func nextUp(for source: PlexSource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "nextUp", force: force) {
            try await source.nextUpItems(limit: limit)
        }
    }

    public func similar(for source: PlexSource, itemId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(sourceId: source.config.id, section: "similar:\(itemId)", force: force) {
            try await source.similarItems(itemId: itemId)
        }
    }

    // MARK: - Generic Single-Flight Cache Helpers

    public func cachedViews(
        sourceId: String,
        force: Bool = false,
        load: @escaping @Sendable () async throws -> [CatalogView]
    ) async throws -> [CatalogView] {
        if !force, let hit = viewsCache[sourceId], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        if !force, let existing = inFlightViews[sourceId] {
            return try await existing.task.value
        }
        let flightId = allocateFlightId()
        let epoch = currentEpoch(for: sourceId)
        let task = Task { try await load() }
        inFlightViews[sourceId] = (flightId, task)
        do {
            let value = try await task.value
            if currentEpoch(for: sourceId) == epoch {
                viewsCache[sourceId] = CacheEntry(value: value, storedAt: clock())
            }
            if inFlightViews[sourceId]?.id == flightId {
                inFlightViews.removeValue(forKey: sourceId)
            }
            return value
        } catch {
            if inFlightViews[sourceId]?.id == flightId {
                inFlightViews.removeValue(forKey: sourceId)
            }
            throw error
        }
    }

    public func cachedItems(
        sourceId: String,
        section: String,
        force: Bool = false,
        load: @escaping @Sendable () async throws -> [CatalogItem]
    ) async throws -> [CatalogItem] {
        let key = "\(sourceId):\(section)"
        if !force, let hit = itemsCache[key], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        if !force, let existing = inFlightItems[key] {
            return try await existing.task.value
        }
        let flightId = allocateFlightId()
        let epoch = currentEpoch(for: sourceId)
        let task = Task { try await load() }
        inFlightItems[key] = (flightId, task)
        do {
            let value = try await task.value
            if currentEpoch(for: sourceId) == epoch {
                itemsCache[key] = CacheEntry(value: value, storedAt: clock())
            }
            if inFlightItems[key]?.id == flightId {
                inFlightItems.removeValue(forKey: key)
            }
            return value
        } catch {
            if inFlightItems[key]?.id == flightId {
                inFlightItems.removeValue(forKey: key)
            }
            throw error
        }
    }

    public func invalidate(_ sourceId: String) {
        sourceEpochs[sourceId, default: 0] &+= 1
        viewsCache.removeValue(forKey: sourceId)
        inFlightViews.removeValue(forKey: sourceId)
        let prefix = "\(sourceId):"
        itemsCache = itemsCache.filter { !$0.key.hasPrefix(prefix) }
        filtersCache = filtersCache.filter { !$0.key.hasPrefix(prefix) }
        inFlightItems = inFlightItems.filter { !$0.key.hasPrefix(prefix) }
        inFlightFilters = inFlightFilters.filter { !$0.key.hasPrefix(prefix) }
    }

    public func clear() {
        invalidationEpoch &+= 1
        sourceEpochs.removeAll()
        viewsCache.removeAll()
        itemsCache.removeAll()
        filtersCache.removeAll()
        inFlightViews.removeAll()
        inFlightItems.removeAll()
        inFlightFilters.removeAll()
    }

    private func allocateFlightId() -> UInt64 {
        nextFlightId &+= 1
        return nextFlightId
    }

    private func currentEpoch(for sourceId: String) -> (global: UInt64, source: UInt64) {
        (invalidationEpoch, sourceEpochs[sourceId] ?? 0)
    }
}
