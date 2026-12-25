import Foundation
import LexinemaCore

/// `danmaku_selections.kind` — the original 1.2.0 `DanmakuSelectionKind`.
///
/// Stored as the enum name (drift `textEnum`, `EnumName` serialisation):
/// * `episode`: a remote episode matched on dandanplay etc. (`api_id` + `episode_id`);
/// * `local`: a user-imported local XML danmaku file (`local_path`);
/// * `manual`: a result after manually picking an episode / keyword (`title` only).
public enum DanmakuSelectionKind: String, Sendable, CaseIterable {
    case episode
    case local
    case manual

    public var wire: String { rawValue }

    public static func fromWire(_ value: String?) -> DanmakuSelectionKind {
        guard let value, let hit = DanmakuSelectionKind(rawValue: value) else { return .manual }
        return hit
    }
}

/// `danmaku_selections` — port of `db/danmaku_selections_repository.dart`.
///
/// Primary key `(source_id, remote_key)`: one media file remembers the danmaku
/// it selected (which source, which episode, whether local, the time offset).
/// The `danmaku_selections_item` index supports the per-media lookup.
///
/// Consistency rules:
/// * `remote_key` comes from the same namespace as `media_versions.remote_key`;
/// * `source_id` is `sources.id` (`ON DELETE CASCADE`);
/// * `offset_ms` is the danmaku time offset (ms, positive = delayed);
/// * re-selecting the same media overwrites (`INSERT … ON CONFLICT … DO UPDATE`,
///   the drift `insertOnConflictUpdate`) and refreshes `updated_at`.
public final class DanmakuSelectionsRepository: Sendable {
    public let db: LexinemaDatabase

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    /// Read a media file's danmaku selection; nil when absent.
    public func forMedia(_ sourceId: Int, _ remoteKey: String) -> DanmakuSelection? {
        db.query(
            "SELECT * FROM danmaku_selections WHERE source_id = ? AND remote_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey)]
        ).first.map { DanmakuSelection.fromRow($0) }
    }

    /// Write (overwrite) a selection. Returns whether the write succeeded —
    /// the caller logs the original error string on failure.
    @discardableResult
    public func save(_ selection: DanmakuSelection) -> Bool {
        do {
            try db.run(
                "INSERT INTO danmaku_selections "
                    + "(source_id, remote_key, kind, api_id, episode_id, title, local_path, offset_ms, updated_at) "
                    + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP) "
                    + "ON CONFLICT (source_id, remote_key) DO UPDATE SET "
                    + "kind = excluded.kind, api_id = excluded.api_id, "
                    + "episode_id = excluded.episode_id, title = excluded.title, "
                    + "local_path = excluded.local_path, offset_ms = excluded.offset_ms, "
                    + "updated_at = CURRENT_TIMESTAMP",
                [
                    .int(Int64(selection.sourceId)),
                    .text(selection.remoteKey),
                    .text(selection.kind.wire),
                    .optionalText(selection.apiId),
                    .optionalInt(selection.episodeId),
                    .text(selection.title),
                    .optionalText(selection.localPath),
                    .int(Int64(selection.offsetMs)),
                ]
            )
            return true
        } catch {
            return false
        }
    }

    /// Change only the time offset (the "danmaku offset" panel).
    @discardableResult
    public func saveOffset(_ sourceId: Int, _ remoteKey: String, _ offsetMs: Int) -> Bool {
        do {
            try db.run(
                "UPDATE danmaku_selections SET offset_ms = ?, updated_at = CURRENT_TIMESTAMP "
                    + "WHERE source_id = ? AND remote_key = ?",
                [.int(Int64(offsetMs)), .int(Int64(sourceId)), .text(remoteKey)]
            )
            return db.updatedRows > 0
        } catch {
            return false
        }
    }

    /// Remove the selection ("remove danmaku").
    @discardableResult
    public func remove(_ sourceId: Int, _ remoteKey: String) -> Bool {
        do {
            try db.run(
                "DELETE FROM danmaku_selections WHERE source_id = ? AND remote_key = ?",
                [.int(Int64(sourceId)), .text(remoteKey)]
            )
            return db.updatedRows > 0
        } catch {
            return false
        }
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM danmaku_selections").first?.int("c") ?? 0
    }

    /// All selections of a source, most recently updated first.
    public func selections(forSource sourceId: Int) -> [DanmakuSelection] {
        db.query(
            "SELECT * FROM danmaku_selections WHERE source_id = ? ORDER BY updated_at DESC",
            [.int(Int64(sourceId))]
        ).map { DanmakuSelection.fromRow($0) }
    }
}

/// One `danmaku_selections` row.
public struct DanmakuSelection: Sendable, Equatable {
    public var sourceId: Int
    public var remoteKey: String
    public var kind: DanmakuSelectionKind
    public var title: String
    /// Danmaku source identifier (an entry of `settings.danmaku.apis`; nil for local imports).
    public var apiId: String?
    /// dandanplay episode number (remote episode selections only).
    public var episodeId: Int?
    /// Imported local XML file path (`kind = local` only).
    public var localPath: String?
    /// Time offset (ms; positive = delayed).
    public var offsetMs: Int
    public var updatedAt: String?

    public init(
        sourceId: Int,
        remoteKey: String,
        kind: DanmakuSelectionKind,
        title: String,
        apiId: String? = nil,
        episodeId: Int? = nil,
        localPath: String? = nil,
        offsetMs: Int = 0,
        updatedAt: String? = nil
    ) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.kind = kind
        self.title = title
        self.apiId = apiId
        self.episodeId = episodeId
        self.localPath = localPath
        self.offsetMs = offsetMs
        self.updatedAt = updatedAt
    }

    public var isRemote: Bool { kind == .episode }

    public func copyWith(offsetMs: Int? = nil) -> DanmakuSelection {
        DanmakuSelection(
            sourceId: sourceId,
            remoteKey: remoteKey,
            kind: kind,
            title: title,
            apiId: apiId,
            episodeId: episodeId,
            localPath: localPath,
            offsetMs: offsetMs ?? self.offsetMs,
            updatedAt: updatedAt
        )
    }

    public static func fromRow(_ row: SQLiteRow) -> DanmakuSelection {
        DanmakuSelection(
            sourceId: row.int("source_id") ?? 0,
            remoteKey: row.string("remote_key") ?? "",
            kind: DanmakuSelectionKind.fromWire(row.string("kind")),
            title: row.string("title") ?? "",
            apiId: row.string("api_id"),
            episodeId: row.int("episode_id"),
            localPath: row.string("local_path"),
            offsetMs: row.int("offset_ms") ?? 0,
            updatedAt: row.string("updated_at")
        )
    }
}
