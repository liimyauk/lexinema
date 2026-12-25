import Foundation
import LexinemaCore

/// `track_selections` — port of `db/track_selections_repository.dart`.
///
/// The player remembers the audio track ordinal for each file and the
/// "subtitle choice": either an ordinal or an external subtitle path
/// (`subtitle_path`).
public final class TrackSelectionsRepository: Sendable {
    public let db: LexinemaDatabase

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    public func get(_ sourceId: Int, _ remoteKey: String) -> TrackSelection {
        let rows = db.query(
            "SELECT * FROM track_selections WHERE source_id = ? AND remote_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey)]
        )
        guard let first = rows.first else {
            return TrackSelection(sourceId: sourceId, remoteKey: remoteKey)
        }
        return TrackSelection.fromRow(first)
    }

    public func save(_ selection: TrackSelection) {
        db.execute(
            "INSERT INTO track_selections (source_id, remote_key, audio_ordinal, "
                + "subtitle_remembered, subtitle_ordinal, subtitle_path, updated_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP) "
                + "ON CONFLICT(source_id, remote_key) DO UPDATE SET "
                + "audio_ordinal = excluded.audio_ordinal, subtitle_remembered = excluded.subtitle_remembered, "
                + "subtitle_ordinal = excluded.subtitle_ordinal, subtitle_path = excluded.subtitle_path, "
                + "updated_at = CURRENT_TIMESTAMP",
            [
                .int(Int64(selection.sourceId)),
                .text(selection.remoteKey),
                .optionalInt(selection.audioOrdinal),
                .bool(selection.subtitleRemembered),
                .optionalInt(selection.subtitleOrdinal),
                .optionalText(selection.subtitlePath),
            ]
        )
    }

    public func saveAudio(_ sourceId: Int, _ remoteKey: String, _ audioOrdinal: Int?) {
        let current = get(sourceId, remoteKey)
        save(TrackSelection(
            sourceId: sourceId,
            remoteKey: remoteKey,
            audioOrdinal: audioOrdinal,
            subtitleRemembered: current.subtitleRemembered,
            subtitleOrdinal: current.subtitleOrdinal,
            subtitlePath: current.subtitlePath
        ))
    }

    public func saveSubtitle(_ sourceId: Int, _ remoteKey: String, ordinal: Int? = nil, path: String? = nil) {
        let current = get(sourceId, remoteKey)
        save(TrackSelection(
            sourceId: sourceId,
            remoteKey: remoteKey,
            audioOrdinal: current.audioOrdinal,
            subtitleRemembered: true,
            subtitleOrdinal: ordinal,
            subtitlePath: path
        ))
    }

    public func clear(_ sourceId: Int, _ remoteKey: String) {
        db.execute(
            "DELETE FROM track_selections WHERE source_id = ? AND remote_key = ?",
            [.int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM track_selections").first?.int("c") ?? 0
    }
}

/// One `track_selections` row.
public struct TrackSelection: Sendable, Equatable {
    public var sourceId: Int
    public var remoteKey: String
    public var audioOrdinal: Int?
    public var subtitleRemembered: Bool
    public var subtitleOrdinal: Int?
    public var subtitlePath: String?
    public var updatedAt: String?

    public init(
        sourceId: Int,
        remoteKey: String,
        audioOrdinal: Int? = nil,
        subtitleRemembered: Bool = false,
        subtitleOrdinal: Int? = nil,
        subtitlePath: String? = nil,
        updatedAt: String? = nil
    ) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.audioOrdinal = audioOrdinal
        self.subtitleRemembered = subtitleRemembered
        self.subtitleOrdinal = subtitleOrdinal
        self.subtitlePath = subtitlePath
        self.updatedAt = updatedAt
    }

    public static func fromRow(_ row: SQLiteRow) -> TrackSelection {
        TrackSelection(
            sourceId: row.int("source_id") ?? 0,
            remoteKey: row.string("remote_key") ?? "",
            audioOrdinal: row.int("audio_ordinal"),
            subtitleRemembered: (row.int("subtitle_remembered") ?? 0) != 0,
            subtitleOrdinal: row.int("subtitle_ordinal"),
            subtitlePath: row.string("subtitle_path"),
            updatedAt: row.string("updated_at")
        )
    }
}
