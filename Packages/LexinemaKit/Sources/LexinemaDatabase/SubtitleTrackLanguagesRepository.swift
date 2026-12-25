import Foundation
import LexinemaCore

/// `subtitle_track_languages` — port of
/// `db/subtitle_track_languages_repository.dart`.
///
/// Container subtitle tracks often have no language tag; the original runs a
/// language detection once and stores the result (`track_key` + `languages`
/// JSON array) so playback doesn't re-detect.
public final class SubtitleTrackLanguagesRepository: Sendable {
    public let db: LexinemaDatabase

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    public func languages(_ sourceId: Int, _ remoteKey: String, _ trackKey: String) -> [String]? {
        let rows = db.query(
            "SELECT languages FROM subtitle_track_languages "
                + "WHERE source_id = ? AND remote_key = ? AND track_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey), .text(trackKey)]
        )
        guard let first = rows.first else { return nil }
        return Self.decode(first.string("languages"))
    }

    public func save(_ sourceId: Int, _ remoteKey: String, _ trackKey: String, _ languages: [String]) {
        let json = encodeJSONStringList(languages)
        db.execute(
            "INSERT INTO subtitle_track_languages (source_id, remote_key, track_key, languages) "
                + "VALUES (?, ?, ?, ?) "
                + "ON CONFLICT(source_id, remote_key, track_key) DO UPDATE SET "
                + "languages = excluded.languages, detected_at = CURRENT_TIMESTAMP",
            [.int(Int64(sourceId)), .text(remoteKey), .text(trackKey), .text(json)]
        )
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM subtitle_track_languages").first?.int("c") ?? 0
    }

    /// Decode the stored JSON array (bad values → empty list).
    static func decode(_ json: String?) -> [String] {
        guard let json, !json.isEmpty else { return [] }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data),
              let list = decoded as? [Any] else {
            return []
        }
        return list.map { "\($0)" }
    }
}

/// JSON array of strings matching Dart's `jsonEncode(List<String>)`.
func encodeJSONStringList(_ list: [String]) -> String {
    "[" + list.map { jsonEncodedString($0) }.joined(separator: ",") + "]"
}

/// JSON string literal with `dart:convert`-compatible escaping.
func jsonEncodedString(_ value: String) -> String {
    var out = "\""
    for scalar in value.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        default:
            if scalar.value < 0x20 {
                out += String(format: "\\u%04x", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }
    out += "\""
    return out
}
