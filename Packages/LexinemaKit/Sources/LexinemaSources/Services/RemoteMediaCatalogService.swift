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

    public init(
        freshness: TimeInterval = 300,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.freshness = freshness
        self.clock = clock
    }

    public func views(for source: JellyfinEmbySource, force: Bool = false) async throws -> [CatalogView] {
        try await cachedViews(key: source.id, force: force) {
            try await source.catalogViews()
        }
    }

    public func items(for source: JellyfinEmbySource, viewId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):view:\(viewId)", force: force) {
            try await source.catalogItems(viewId: viewId)
        }
    }

    public func latest(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):latest", force: force) {
            try await source.latestItems(limit: limit)
        }
    }

    public func latestForView(for source: JellyfinEmbySource, viewId: String, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):latest:\(viewId)", force: force) {
            try await source.latestItems(parentId: viewId, limit: limit)
        }
    }

    public func randomPicks(for source: JellyfinEmbySource, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):random", force: force) {
            try await source.randomItems(limit: limit)
        }
    }

    public func collections(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):collections", force: force) {
            try await source.collectionItems(limit: limit)
        }
    }

    public func topRatedUnwatched(for source: JellyfinEmbySource, limit: Int = 16, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):topRatedUnwatched", force: force) {
            try await source.topRatedUnwatchedItems(limit: limit)
        }
    }

    public func recentlyPlayed(for source: JellyfinEmbySource, limit: Int = 6, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):recentlyPlayed", force: force) {
            try await source.recentlyPlayedItems(limit: limit)
        }
    }

    public func similar(for source: JellyfinEmbySource, itemId: String, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):similar:\(itemId)", force: force) {
            try await source.similarItems(itemId: itemId)
        }
    }

    public func resume(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):resume", force: force) {
            try await source.resumeItems(limit: limit)
        }
    }

    public func favorites(for source: JellyfinEmbySource, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):favorites", force: force) {
            try await source.favoriteItems()
        }
    }

    public func nextUp(for source: JellyfinEmbySource, limit: Int = 20, force: Bool = false) async throws -> [CatalogItem] {
        try await cachedItems(key: "\(source.id):nextUp", force: force) {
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
        let key = "\(source.id):filters:\(parentId)"
        if !force, let hit = filtersCache[key], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        let value = try await source.filtersWithFallback(parentId: parentId)
        filtersCache[key] = CacheEntry(value: value, storedAt: clock())
        return value
    }

    public func invalidate(_ sourceId: String) {
        viewsCache.removeValue(forKey: sourceId)
        let prefix = "\(sourceId):"
        itemsCache = itemsCache.filter { !$0.key.hasPrefix(prefix) }
        filtersCache = filtersCache.filter { !$0.key.hasPrefix(prefix) }
    }

    public func clear() {
        viewsCache.removeAll()
        itemsCache.removeAll()
        filtersCache.removeAll()
    }

    private func cachedViews(
        key: String,
        force: Bool,
        load: () async throws -> [CatalogView]
    ) async throws -> [CatalogView] {
        if !force, let hit = viewsCache[key], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        let value = try await load()
        viewsCache[key] = CacheEntry(value: value, storedAt: clock())
        return value
    }

    private func cachedItems(
        key: String,
        force: Bool,
        load: () async throws -> [CatalogItem]
    ) async throws -> [CatalogItem] {
        if !force, let hit = itemsCache[key], clock().timeIntervalSince(hit.storedAt) < freshness {
            return hit.value
        }
        let value = try await load()
        itemsCache[key] = CacheEntry(value: value, storedAt: clock())
        return value
    }
}
