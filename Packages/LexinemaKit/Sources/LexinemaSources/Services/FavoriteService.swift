import Foundation
import LexinemaDatabase

/// Server-authoritative favorites service backed by `RemoteFavoritesRepository` local mirror.
public final class FavoriteService: Sendable {
    public let repository: RemoteFavoritesRepository

    public init(repository: RemoteFavoritesRepository) {
        self.repository = repository
    }

    /// Fetches server favorites and reconciles them into the local mirror table.
    public func refresh(source: JellyfinEmbySource, sourceRowId: Int) async throws -> [CatalogItem] {
        let items = try await source.favoriteItems()
        _ = repository.reconcile(sourceRowId, items.map(\.id))
        return items
    }

    public func isFavorite(sourceRowId: Int, itemId: String) -> Bool {
        repository.contains(sourceRowId, itemId)
    }

    public func keys(sourceRowId: Int) -> [String] {
        repository.keys(sourceRowId)
    }
}
