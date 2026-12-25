import Foundation
import LexinemaCore

/// `external_subtitle_files` — port of `db/external_subtitles_repository.dart`.
///
/// External subtitles (OpenSubtitles downloads / user-attached) are registered
/// by `(source_id, remote_key)`; the `external_subtitle_files_item` index
/// supports "what external subtitles does this file have".
public final class ExternalSubtitlesRepository: Sendable {
    public let db: LexinemaDatabase

    public static let originOpenSubtitles = "opensubtitles"
    public static let originManual = "manual"
    public static let originSidecar = "sidecar"
    /// Server DeliveryUrl remote external track (1.1.1 `downloadRemoteSubtitle`).
    public static let originRemote = "remote"

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    @discardableResult
    public func add(
        sourceId: Int,
        remoteKey: String,
        path: String,
        origin: String,
        language: String,
        title: String
    ) -> Int {
        db.execute(
            "INSERT INTO external_subtitle_files (source_id, remote_key, path, origin, language, title) "
                + "VALUES (?, ?, ?, ?, ?, ?)",
            [
                .int(Int64(sourceId)),
                .text(remoteKey),
                .text(path),
                .text(origin),
                .text(language),
                .text(title),
            ]
        )
        return db.lastInsertRowId
    }

    public func forMedia(_ sourceId: Int, _ remoteKey: String) -> [ExternalSubtitle] {
        db.query(
            "SELECT * FROM external_subtitle_files WHERE source_id = ? AND remote_key = ? ORDER BY added_at ASC",
            [.int(Int64(sourceId)), .text(remoteKey)]
        ).map { ExternalSubtitle.fromRow($0) }
    }

    /// Same path registered twice is a duplicate.
    public func existsPath(_ sourceId: Int, _ remoteKey: String, _ path: String) -> Bool {
        !db.query(
            "SELECT 1 FROM external_subtitle_files WHERE source_id = ? AND remote_key = ? AND path = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey), .text(path)]
        ).isEmpty
    }

    public func remove(_ id: Int) {
        db.execute("DELETE FROM external_subtitle_files WHERE id = ?", [.int(Int64(id))])
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM external_subtitle_files").first?.int("c") ?? 0
    }
}

/// One `external_subtitle_files` row.
public struct ExternalSubtitle: Sendable, Equatable {
    public var id: Int?
    public var sourceId: Int
    public var remoteKey: String
    public var path: String
    public var origin: String
    public var language: String
    public var title: String
    public var addedAt: String?

    public init(
        id: Int? = nil,
        sourceId: Int,
        remoteKey: String,
        path: String,
        origin: String,
        language: String,
        title: String,
        addedAt: String? = nil
    ) {
        self.id = id
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.path = path
        self.origin = origin
        self.language = language
        self.title = title
        self.addedAt = addedAt
    }

    public static func fromRow(_ row: SQLiteRow) -> ExternalSubtitle {
        ExternalSubtitle(
            id: row.int("id"),
            sourceId: row.int("source_id") ?? 0,
            remoteKey: row.string("remote_key") ?? "",
            path: row.string("path") ?? "",
            origin: row.string("origin") ?? "",
            language: row.string("language") ?? "",
            title: row.string("title") ?? "",
            addedAt: row.string("added_at")
        )
    }
}
