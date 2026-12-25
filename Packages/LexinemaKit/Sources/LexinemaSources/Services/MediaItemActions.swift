import Foundation
import LexinemaDatabase

/// Server-first media item actions (favorite / played / hide from resume) with local mirror alignment.
/// If the server call throws, local tables remain untouched.
public final class MediaItemActions: Sendable {
    public let favorites: RemoteFavoritesRepository?
    public let media: MediaRepository?

    public init(
        favorites: RemoteFavoritesRepository? = nil,
        media: MediaRepository? = nil
    ) {
        self.favorites = favorites
        self.media = media
    }

    @discardableResult
    public func toggleFavorite(
        source: JellyfinEmbySource,
        sourceRowId: Int,
        itemId: String,
        favorite: Bool
    ) async throws -> Bool {
        let next = try await source.setFavorite(itemId: itemId, favorite: favorite)
        if next {
            favorites?.add(sourceRowId, itemId)
        } else {
            favorites?.remove(sourceRowId, itemId)
        }
        return next
    }

    @discardableResult
    public func setPlayed(
        source: JellyfinEmbySource,
        itemId: String,
        played: Bool,
        entryId: Int? = nil
    ) async throws -> Bool {
        let next = try await source.setPlayed(itemId: itemId, played: played)
        if let entryId {
            if next {
                media?.recordPlayed(entryId)
            } else {
                media?.setPlayedFlag(entryId, false)
            }
        }
        return next
    }

    public func removeFromContinueWatching(
        source: JellyfinEmbySource,
        itemId: String,
        entryId: Int? = nil
    ) async throws {
        try await source.hideFromResume(itemId: itemId)
        if let entryId {
            media?.recordPosition(entryId, 0)
        }
    }
}
