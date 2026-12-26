import Foundation
import LexinemaCore

/// `remote_favorites` — port of `db/remote_favorites_repository.dart`.
///
/// Remote (Emby/Jellyfin/Plex) favorites are recorded by
/// `(source_id, remote_key)`: locally it is only a mirror of server state, the
/// actual favorite action goes to the server.
public final class RemoteFavoritesRepository: Sendable {
    public let db: LexinemaDatabase

    public static let tombstonePrefix = "-"

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    public func add(_ sourceId: Int, _ remoteKey: String) {
        db.execute(
            "INSERT INTO remote_favorites (source_id, remote_key) VALUES (?, ?) "
                + "ON CONFLICT(source_id, remote_key) DO NOTHING",
            [.int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func remove(_ sourceId: Int, _ remoteKey: String) {
        db.execute(
            "DELETE FROM remote_favorites WHERE source_id = ? AND remote_key = ?",
            [.int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func contains(_ sourceId: Int, _ remoteKey: String) -> Bool {
        !db.query(
            "SELECT 1 FROM remote_favorites WHERE source_id = ? AND remote_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey)]
        ).isEmpty
    }

    public func keys(_ sourceId: Int) -> [String] {
        db.query(
            "SELECT remote_key FROM remote_favorites WHERE source_id = ? ORDER BY added_at DESC",
            [.int(Int64(sourceId))]
        ).compactMap { $0.string("remote_key") }
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM remote_favorites").first?.int("c") ?? 0
    }

    /// Reconcile against the server list: returns the keys added / removed.
    public func reconcile(_ sourceId: Int, _ remoteKeys: [String]) -> (added: [String], removed: [String]) {
        let remote = Set(remoteKeys)
        let local = Set(keys(sourceId))
        let added = remote.subtracting(local).sorted()
        let removed = local.subtracting(remote).sorted()
        guard !added.isEmpty || !removed.isEmpty else { return (added, removed) }
        try? db.transaction {
            for key in added {
                add(sourceId, key)
            }
            for key in removed {
                remove(sourceId, key)
            }
        }
        return (added, removed)
    }
}
