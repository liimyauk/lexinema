import Foundation
import LexinemaCore

/// `sources` / `file_browser_preferences` — port of `db/sources_repository.dart`.
///
/// Source configuration lives in the `sources` table (not `app.json`);
/// `local_paths_json` stores multi-directory lists, `credential_ref` only
/// references the keychain password (same as the original).
public final class SourcesRepository: Sendable {
    public let db: LexinemaDatabase

    /// Source type strings (original `sources/*` module names).
    public static let types: [String] = [
        "local", "smb", "ftp", "webdav", "nfs", "emby", "jellyfin", "plex", "bridge",
    ]

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    public func all() -> [SourceRow] {
        db.query("SELECT * FROM sources ORDER BY sort_order ASC, id ASC").map { SourceRow.fromRow($0) }
    }

    public func byId(_ id: Int) -> SourceRow? {
        db.query("SELECT * FROM sources WHERE id = ? LIMIT 1", [.int(Int64(id))])
            .first.map { SourceRow.fromRow($0) }
    }

    public func byType(_ type: String) -> [SourceRow] {
        db.query(
            "SELECT * FROM sources WHERE type = ? ORDER BY sort_order ASC, id ASC",
            [.text(type)]
        ).map { SourceRow.fromRow($0) }
    }

    /// Insert and return the new id.
    @discardableResult
    public func insert(_ source: SourceRow) -> Int {
        db.execute(
            "INSERT INTO sources (type, name, base_url, local_path, local_paths_json, "
                + "credential_ref, remote_user_id, needs_reauth, enabled, show_in_sidebar, "
                + "sort_order, connections_json, created_at) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP))",
            [
                .text(source.type),
                .text(source.name),
                .optionalText(source.baseUrl),
                .optionalText(source.localPath),
                .optionalText(source.localPathsJson),
                .optionalText(source.credentialRef),
                .optionalText(source.remoteUserId),
                .bool(source.needsReauth),
                .bool(source.enabled),
                .bool(source.showInSidebar),
                .int(Int64(source.sortOrder)),
                .optionalText(source.connectionsJson),
                .optionalText(source.createdAt),
            ]
        )
        return db.lastInsertRowId
    }

    public func update(_ source: SourceRow) {
        db.execute(
            "UPDATE sources SET type = ?, name = ?, base_url = ?, local_path = ?, "
                + "local_paths_json = ?, credential_ref = ?, remote_user_id = ?, "
                + "needs_reauth = ?, enabled = ?, show_in_sidebar = ?, sort_order = ?, "
                + "connections_json = ? "
                + "WHERE id = ?",
            [
                .text(source.type),
                .text(source.name),
                .optionalText(source.baseUrl),
                .optionalText(source.localPath),
                .optionalText(source.localPathsJson),
                .optionalText(source.credentialRef),
                .optionalText(source.remoteUserId),
                .bool(source.needsReauth),
                .bool(source.enabled),
                .bool(source.showInSidebar),
                .int(Int64(source.sortOrder)),
                .optionalText(source.connectionsJson),
                .int(Int64(source.id ?? 0)),
            ]
        )
    }

    /// Delete (`media_versions` / `scrape_queue` / preferences cascade via FK).
    public func delete(_ id: Int) {
        db.execute("DELETE FROM sources WHERE id = ?", [.int(Int64(id))])
    }

    public func setNeedsReauth(_ id: Int, _ value: Bool) {
        db.execute(
            "UPDATE sources SET needs_reauth = ? WHERE id = ?",
            [.bool(value), .int(Int64(id))]
        )
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM sources").first?.int("c") ?? 0
    }

    // MARK: - file_browser_preferences

    public func preferences(_ sourceId: Int) -> FileBrowserPreferences {
        let rows = db.query(
            "SELECT * FROM file_browser_preferences WHERE source_id = ? LIMIT 1",
            [.int(Int64(sourceId))]
        )
        guard let first = rows.first else { return FileBrowserPreferences(sourceId: sourceId) }
        return FileBrowserPreferences.fromRow(first)
    }

    public func savePreferences(_ prefs: FileBrowserPreferences) {
        db.execute(
            "INSERT INTO file_browser_preferences (source_id, folder_view, layout, sort, sort_descending) "
                + "VALUES (?, ?, ?, ?, ?) "
                + "ON CONFLICT(source_id) DO UPDATE SET folder_view = excluded.folder_view, "
                + "layout = excluded.layout, sort = excluded.sort, sort_descending = excluded.sort_descending",
            [
                .int(Int64(prefs.sourceId)),
                .bool(prefs.folderView),
                .text(prefs.layout),
                .text(prefs.sort),
                .bool(prefs.sortDescending),
            ]
        )
    }
}

/// One `sources` row.
public struct SourceRow: Sendable, Equatable {
    public var id: Int?
    public var type: String
    public var name: String
    public var baseUrl: String?
    public var localPath: String?
    public var localPathsJson: String?
    public var credentialRef: String?
    public var remoteUserId: String?
    public var needsReauth: Bool
    public var enabled: Bool
    public var showInSidebar: Bool
    public var sortOrder: Int
    /// Connection candidate JSON (1.1.1 `connections_json`: Plex multi-address
    /// candidates + preferred address).
    public var connectionsJson: String?
    public var createdAt: String?

    public init(
        id: Int? = nil,
        type: String,
        name: String,
        baseUrl: String? = nil,
        localPath: String? = nil,
        localPathsJson: String? = nil,
        credentialRef: String? = nil,
        remoteUserId: String? = nil,
        needsReauth: Bool = false,
        enabled: Bool = true,
        showInSidebar: Bool = true,
        sortOrder: Int = 0,
        connectionsJson: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.baseUrl = baseUrl
        self.localPath = localPath
        self.localPathsJson = localPathsJson
        self.credentialRef = credentialRef
        self.remoteUserId = remoteUserId
        self.needsReauth = needsReauth
        self.enabled = enabled
        self.showInSidebar = showInSidebar
        self.sortOrder = sortOrder
        self.connectionsJson = connectionsJson
        self.createdAt = createdAt
    }

    public static func fromRow(_ row: SQLiteRow) -> SourceRow {
        SourceRow(
            id: row.int("id"),
            type: row.string("type") ?? "",
            name: row.string("name") ?? "",
            baseUrl: row.string("base_url"),
            localPath: row.string("local_path"),
            localPathsJson: row.string("local_paths_json"),
            credentialRef: row.string("credential_ref"),
            remoteUserId: row.string("remote_user_id"),
            needsReauth: (row.int("needs_reauth") ?? 0) != 0,
            enabled: (row.int("enabled") ?? 1) != 0,
            showInSidebar: (row.int("show_in_sidebar") ?? 1) != 0,
            sortOrder: row.int("sort_order") ?? 0,
            connectionsJson: row.string("connections_json"),
            createdAt: row.string("created_at")
        )
    }

    public func copyWith(
        id: Int? = nil,
        credentialRef: String? = nil,
        remoteUserId: String? = nil,
        connectionsJson: String? = nil
    ) -> SourceRow {
        SourceRow(
            id: id ?? self.id,
            type: type,
            name: name,
            baseUrl: baseUrl,
            localPath: localPath,
            localPathsJson: localPathsJson,
            credentialRef: credentialRef ?? self.credentialRef,
            remoteUserId: remoteUserId ?? self.remoteUserId,
            needsReauth: needsReauth,
            enabled: enabled,
            showInSidebar: showInSidebar,
            sortOrder: sortOrder,
            connectionsJson: connectionsJson ?? self.connectionsJson,
            createdAt: createdAt
        )
    }
}

/// One `file_browser_preferences` row.
public struct FileBrowserPreferences: Sendable, Equatable {
    public var sourceId: Int
    public var folderView: Bool
    public var layout: String
    public var sort: String
    public var sortDescending: Bool

    public init(
        sourceId: Int,
        folderView: Bool = false,
        layout: String = "grid",
        sort: String = "name",
        sortDescending: Bool = false
    ) {
        self.sourceId = sourceId
        self.folderView = folderView
        self.layout = layout
        self.sort = sort
        self.sortDescending = sortDescending
    }

    public func copyWith(
        folderView: Bool? = nil,
        layout: String? = nil,
        sort: String? = nil,
        sortDescending: Bool? = nil
    ) -> FileBrowserPreferences {
        FileBrowserPreferences(
            sourceId: sourceId,
            folderView: folderView ?? self.folderView,
            layout: layout ?? self.layout,
            sort: sort ?? self.sort,
            sortDescending: sortDescending ?? self.sortDescending
        )
    }

    public static func fromRow(_ row: SQLiteRow) -> FileBrowserPreferences {
        FileBrowserPreferences(
            sourceId: row.int("source_id") ?? 0,
            folderView: (row.int("folder_view") ?? 0) != 0,
            layout: row.string("layout") ?? "grid",
            sort: row.string("sort") ?? "name",
            sortDescending: (row.int("sort_descending") ?? 0) != 0
        )
    }
}
