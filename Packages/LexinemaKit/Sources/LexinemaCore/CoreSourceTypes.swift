import Foundation
import CoreFoundation

/// Strictly distinguishes JSON booleans (`CFBoolean`) from numeric `NSNumber`
/// values (`0` / `1`) on Darwin, where `NSNumber(value: 1) is Bool` evaluates
/// to `true`.
func isCFBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
}

func strictBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, isCFBoolean(number) else { return nil }
    return number.boolValue
}

/// Source type — mirrors `sources/media_source.dart`'s `SourceKind`.
///
/// `remoteFiles` maps to the original `remote_files` wire string (the bridge
/// source); every other case is the enum name.
public enum SourceKind: String, Sendable, CaseIterable {
    case local
    case smb
    case ftp
    case webdav
    case nfs
    case emby
    case jellyfin
    case plex
    case remoteFiles

    /// Persisted / DB string; `remoteFiles` maps to `remote_files`.
    public var wire: String {
        self == .remoteFiles ? "remote_files" : rawValue
    }

    /// Server-type sources (REST + WebSocket, library views).
    public var isServer: Bool {
        self == .emby || self == .jellyfin || self == .plex
    }

    /// File-type sources (file-tree browsing). The bridge source is neither.
    public var isFile: Bool {
        !isServer && self != .remoteFiles
    }

    public var label: String {
        switch self {
        case .local: return S.sourceKindLocal
        case .smb: return "SMB"
        case .ftp: return "FTP"
        case .webdav: return "WebDAV"
        case .nfs: return "NFS"
        case .emby: return "Emby"
        case .jellyfin: return "Jellyfin"
        case .plex: return "Plex"
        case .remoteFiles: return S.sourceKindRemoteFiles
        }
    }

    public static func fromString(_ value: String) -> SourceKind {
        switch value {
        case "remote_files", "remoteFiles", "bridge":
            return .remoteFiles
        default:
            return SourceKind(rawValue: value) ?? .local
        }
    }
}

/// Legacy-free helpers matching the Dart top-level functions.
public func sourceKindWire(_ kind: SourceKind) -> String { kind.wire }
public func sourceKindFromString(_ value: String) -> SourceKind { SourceKind.fromString(value) }
public func isServerSourceKind(_ kind: SourceKind) -> Bool { kind.isServer }
public func isFileSourceKind(_ kind: SourceKind) -> Bool { kind.isFile }

/// One browsable entry (directory or file).
public struct RemoteEntry: Sendable, Equatable {
    public var path: String
    public var name: String
    public var isDir: Bool
    public var size: Int?

    public init(path: String, name: String, isDir: Bool, size: Int? = nil) {
        self.path = path
        self.name = name
        self.isDir = isDir
        self.size = size
    }

    public var playable: Bool {
        if isDir { return false }
        let exts: Set<String> = [
            "mp4", "mkv", "avi", "mov", "webm", "ts", "m2ts", "mts", "flv",
            "wmv", "mpg", "mpeg", "m4v", "ogv", "3gp", "rmvb", "vob",
        ]
        guard let dot = name.lastIndex(of: ".") else { return false }
        let ext = name[name.index(after: dot)...].lowercased()
        return exts.contains(ext)
    }
}

/// Result of `openEntry`: a local path or an authenticated upstream URL.
public struct StreamTarget: Sendable, Equatable, Hashable {
    public var localPath: String?
    public var url: String?
    public var headers: [String: String]
    public var cacheIdentity: String?
    public var knownLength: Int64?

    public init(
        localPath: String? = nil,
        url: String? = nil,
        headers: [String: String] = [:],
        cacheIdentity: String? = nil,
        knownLength: Int64? = nil
    ) {
        self.localPath = localPath
        self.url = url
        self.headers = headers
        self.cacheIdentity = cacheIdentity
        self.knownLength = knownLength
    }

    public var isLocal: Bool { localPath != nil }

    /// Dart `jsonEncode` of the headers map (empty map → `{}`).
    public var headersJSON: String {
        guard let data = try? JSONSerialization.data(withJSONObject: headers, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

/// Source configuration (persisted in `sources` / legacy `app.json`).
public struct SourceConfig: Sendable, Equatable {
    public var id: String
    public var kind: SourceKind
    public var name: String
    /// Local: directory; remote: host / URL.
    public var address: String
    public var username: String
    public var password: String
    public var extra: [String: String]

    public init(
        id: String,
        kind: SourceKind,
        name: String,
        address: String,
        username: String = "",
        password: String = "",
        extra: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.address = address
        self.username = username
        self.password = password
        self.extra = extra
    }

    public func toJson() -> [String: Any] {
        [
            "id": id,
            "kind": kind.wire,
            "name": name,
            "address": address,
            "username": username,
            "password": password,
            "extra": extra,
        ] as [String: Any]
    }

    public static func fromJson(_ json: [String: Any]) -> SourceConfig {
        var extra: [String: String] = [:]
        if let raw = json["extra"] as? [String: Any] {
            for (key, value) in raw {
                if let string = value as? String {
                    extra[key] = string
                } else if let number = value as? NSNumber {
                    if isCFBoolean(number) {
                        extra[key] = number.boolValue ? "true" : "false"
                    } else {
                        extra[key] = number.stringValue
                    }
                }
            }
        }
        return SourceConfig(
            id: json["id"] as? String ?? "",
            kind: SourceKind.fromString(json["kind"] as? String ?? "local"),
            name: json["name"] as? String ?? "",
            address: json["address"] as? String ?? "",
            username: json["username"] as? String ?? "",
            password: json["password"] as? String ?? "",
            extra: extra
        )
    }
}

/// Playback queue entry — the player's unified model.
public struct QueueItem: Sendable, Equatable {
    public var key: String
    public var title: String
    public var target: StreamTarget
    public var posterUrl: String?
    /// Source id + remote item id when originating from a catalog source
    /// (Emby/Jellyfin), for playback reporting; nil for local/FTP.
    public var sourceId: String?
    public var remoteItemId: String?
    /// Whether the entry goes through the playback-cache endpoint.
    public var throughCache: Bool
    /// Resume position (server `UserData.PlaybackPositionTicks`); nil = from start.
    public var startPosition: TimeInterval?
    /// Media metadata used when writing `media_entries`.
    public var entryKind: String?
    /// Source type string (`local`/`smb`/`emby`…); favorites filter uses it.
    public var sourceType: String?
    public var year: Int?
    public var overview: String?
    public var seriesId: String?
    public var seriesName: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?

    public init(
        key: String,
        title: String,
        target: StreamTarget,
        posterUrl: String? = nil,
        sourceId: String? = nil,
        remoteItemId: String? = nil,
        throughCache: Bool = false,
        startPosition: TimeInterval? = nil,
        entryKind: String? = nil,
        sourceType: String? = nil,
        year: Int? = nil,
        overview: String? = nil,
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) {
        self.key = key
        self.title = title
        self.target = target
        self.posterUrl = posterUrl
        self.sourceId = sourceId
        self.remoteItemId = remoteItemId
        self.throughCache = throughCache
        self.startPosition = startPosition
        self.entryKind = entryKind
        self.sourceType = sourceType
        self.year = year
        self.overview = overview
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
    }

    /// Dictionary form; optional fields are omitted the same way the Dart map
    /// literal omits null / default entries.
    public func toJson() -> [String: Any] {
        var out: [String: Any] = [
            "key": key,
            "title": title,
            "localPath": target.localPath ?? NSNull(),
            "url": target.url ?? NSNull(),
            "headers": target.headers,
            "posterUrl": posterUrl ?? NSNull(),
        ]
        if let sourceId { out["sourceId"] = sourceId }
        if let remoteItemId { out["remoteItemId"] = remoteItemId }
        if throughCache { out["throughCache"] = true }
        if let startPosition, startPosition > 0 {
            out["startPositionMs"] = Int((startPosition * 1000).rounded())
        }
        if let entryKind { out["entryKind"] = entryKind }
        if let sourceType { out["sourceType"] = sourceType }
        return out
    }

    public static func fromJson(_ json: [String: Any]) -> QueueItem {
        let headers = (json["headers"] as? [String: String]) ?? [:]
        let startMs = json["startPositionMs"] as? Int
        return QueueItem(
            key: json["key"] as? String ?? "",
            title: json["title"] as? String ?? "",
            target: StreamTarget(
                localPath: json["localPath"] as? String,
                url: json["url"] as? String,
                headers: headers
            ),
            posterUrl: json["posterUrl"] as? String,
            sourceId: json["sourceId"] as? String,
            remoteItemId: json["remoteItemId"] as? String,
            throughCache: strictBool(json["throughCache"]) == true,
            startPosition: startMs.map { TimeInterval($0) / 1000 },
            entryKind: json["entryKind"] as? String,
            sourceType: json["sourceType"] as? String
        )
    }
}

/// Stable queue identity signature: `jsonEncode([key, localPath, url])`.
///
/// Lives in `LexinemaCore` so the database, sources and playback layers can
/// share it without circular dependencies.
public func queueItemSignature(_ item: QueueItem) -> String {
    func stringOrNull(_ value: String?) -> String {
        guard let value else { return "null" }
        return encodeJSONString(value)
    }
    return "[\(encodeJSONString(item.key)),\(stringOrNull(item.target.localPath)),\(stringOrNull(item.target.url))]"
}

/// Minimal JSON string encoder matching `dart:convert`'s escaping for the
/// characters that can appear in keys and URLs.
func encodeJSONString(_ value: String) -> String {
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
