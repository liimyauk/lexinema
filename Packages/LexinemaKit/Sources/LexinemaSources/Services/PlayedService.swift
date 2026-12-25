import Foundation
import LexinemaDatabase

/// Played / resume sync service (server-first writes, forward-only local progress merge).
public final class PlayedService: Sendable {
    public let media: MediaRepository

    public init(media: MediaRepository) {
        self.media = media
    }

    /// Marks or unmarks played on the server first, then updates local `user_data` if `entryId` is provided.
    public func setPlayed(
        source: JellyfinEmbySource,
        itemId: String,
        played: Bool,
        entryId: Int? = nil
    ) async throws {
        try await source.setPlayed(itemId: itemId, played: played)
        guard let entryId else { return }
        if played {
            media.recordPlayed(entryId)
        } else {
            media.setPlayedFlag(entryId, false)
        }
    }

    /// Merges remote resume position locally without ever moving progress backwards.
    public func mergeProgress(entryId: Int, positionMs: Int) {
        let current = media.userData(entryId).positionMs
        if positionMs > current {
            media.recordPosition(entryId, positionMs)
        }
    }

    public func resumePositionMs(entryId: Int) -> Int {
        media.userData(entryId).positionMs
    }

    public func isPlayed(entryId: Int) -> Bool {
        media.userData(entryId).played
    }
}
