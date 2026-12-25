import Foundation
import LexinemaCore

/// Data-layer lifecycle event (why `DbLog` needs an event: the normal launch
/// path has no `[lexinema.db]` lines, only legacy fallback does).
public enum DbEvent: String, Sendable, CaseIterable {
    /// Fresh database created (the original does **not** log this normally).
    case created
    /// Existing database opened (not logged).
    case opened
    /// Migration succeeded (not logged).
    case migrated
    /// Cannot migrate → drop everything and rebuild (the original logs
    /// `Legacy database migration failed; …`).
    case fallback
}

/// Data-layer log callback (subsystem, message, event); injected by the app,
/// nil in tests.
public typealias DbLog = @Sendable (String, String, DbEvent) -> Void

/// The original library database (`lexinema.sqlite`) — port of
/// `lib/db/database.dart`.
///
/// Consistency rules:
/// * file name / location: `<Application Support>/lexinema.sqlite`;
/// * `PRAGMA user_version = 9` (1.1.1 was 8);
/// * `journal_mode = delete` (measured; not WAL);
/// * `foreign_keys = ON`;
/// * `.schema` text and statement order match the original byte for byte.
public final class LexinemaDatabase: @unchecked Sendable {
    public let connection: SQLiteConnection
    /// Absolute database file path.
    public let path: String
    /// Whether the "cannot migrate → rebuild empty" fallback ran.
    public let recreated: Bool

    public static let dbFileName = "lexinema.sqlite"

    private init(connection: SQLiteConnection, path: String, recreated: Bool) {
        self.connection = connection
        self.path = path
        self.recreated = recreated
    }

    deinit {
        connection.close()
    }

    /// Open (creating / migrating as needed) the library database.
    ///
    /// - Throws: `SQLiteError` when the file cannot be opened at all.
    public static func open(_ path: String, log: DbLog? = nil) throws -> LexinemaDatabase {
        let fileManager = FileManager.default
        let existed = fileManager.fileExists(atPath: path)
        let size = (try? fileManager.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        let fresh = !existed || size == 0

        let connection = try SQLiteConnection(path: path)
        do {
            // Explicit `journal_mode = delete` (SQLite's default, written out
            // so it can be asserted).
            try connection.execute("PRAGMA journal_mode = delete")

            let version = try userVersion(of: connection)
            var recreated = false
            if fresh {
                try migrate(connection, from: 0, to: LexinemaTables.schemaVersion)
                let tables = try tableNames(of: connection).count
                log?(
                    "lexinema.db",
                    "Created library at v\(LexinemaTables.schemaVersion) tables=\(tables)",
                    .created
                )
            } else if version == LexinemaTables.schemaVersion {
                log?("lexinema.db", "Opened library at v\(version)", .opened)
            } else if version > 0 && version < LexinemaTables.schemaVersion {
                try migrate(connection, from: version, to: LexinemaTables.schemaVersion)
                log?(
                    "lexinema.db",
                    "Migrated library v\(version) -> v\(LexinemaTables.schemaVersion)",
                    .migrated
                )
            } else {
                // `user_version` 0 with tables present, or a version above the
                // current one: the original starts with an empty library.
                log?(
                    "lexinema.db",
                    "Legacy database migration failed; starting with an empty library",
                    .fallback
                )
                try dropAll(connection)
                try migrate(connection, from: 0, to: LexinemaTables.schemaVersion)
                recreated = true
            }
            try connection.execute("PRAGMA foreign_keys = ON")
            return LexinemaDatabase(connection: connection, path: path, recreated: recreated)
        } catch {
            connection.close()
            throw error
        }
    }

    // MARK: - Introspection

    /// `PRAGMA user_version`.
    public var userVersion: Int {
        (try? Self.userVersion(of: connection)) ?? 0
    }

    /// `PRAGMA journal_mode` (the original = delete).
    public var journalMode: String {
        let rows = (try? connection.query("PRAGMA journal_mode")) ?? []
        return (rows.first?.string("journal_mode") ?? "").lowercased()
    }

    /// `PRAGMA foreign_keys` (on in the original).
    ///
    /// Note: `PRAGMA foreign_keys` is a no-op inside a transaction; the
    /// property reads the flag and reports what SQLite says. A `.schema`
    /// dump made by a separate `sqlite3` process shows `0`, because that
    /// flag is per connection — the DB file itself does not store it.
    public var foreignKeysEnabled: Bool {
        let rows = (try? connection.query("PRAGMA foreign_keys")) ?? []
        return (rows.first?.int(rows.first?.columns.first ?? "foreign_keys") ?? 0) == 1
    }

    /// User table names, sorted.
    public var tableNames: [String] {
        (try? Self.tableNames(of: connection)) ?? []
    }

    /// Last auto-increment rowid.
    public var lastInsertRowId: Int { connection.lastInsertRowId }

    /// Rows affected by the last statement.
    public var updatedRows: Int { connection.updatedRows }

    // MARK: - Query / execute

    public func query(_ sql: String, _ binds: [SQLiteBind] = []) -> [SQLiteRow] {
        (try? connection.query(sql, binds)) ?? []
    }

    /// Throwing query variant for callers that need the error.
    public func select(_ sql: String, _ binds: [SQLiteBind] = []) throws -> [SQLiteRow] {
        try connection.query(sql, binds)
    }

    public func execute(_ sql: String, _ binds: [SQLiteBind] = []) {
        try? connection.execute(sql, binds)
    }

    /// Throwing execute variant.
    public func run(_ sql: String, _ binds: [SQLiteBind] = []) throws {
        try connection.execute(sql, binds)
    }

    /// Transaction wrapper; rolls back and rethrows on error.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try connection.transaction(body)
    }

    public func close() {
        connection.close()
    }

    // MARK: - Internal

    static func userVersion(of connection: SQLiteConnection) throws -> Int {
        let rows = try connection.query("PRAGMA user_version")
        return rows.first?.int("user_version") ?? 0
    }

    static func tableNames(of connection: SQLiteConnection) throws -> [String] {
        try connection
            .query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
            .compactMap { $0.string("name") }
    }

    /// Run each version's statements; `migrations[v]` is the group for `v + 1`.
    ///
    /// Idempotency hardening (1.2.1): a user who downgraded and upgraded again
    /// may already have some columns / indexes; `ALTER TABLE ... ADD COLUMN`
    /// and `CREATE [UNIQUE] INDEX` are skipped when `PRAGMA table_info` /
    /// `sqlite_master` says they exist. The final `sqlite_master` DDL text is
    /// unchanged.
    static func migrate(_ connection: SQLiteConnection, from: Int, to: Int) throws {
        if from >= to { return }
        try connection.transaction {
            for version in from..<to {
                for statement in LexinemaTables.migrations[version] {
                    if try alreadyApplied(connection, statement) { continue }
                    try connection.execute(statement)
                }
            }
            try connection.execute("PRAGMA user_version = \(to)")
        }
    }

    static func alreadyApplied(_ connection: SQLiteConnection, _ statement: String) throws -> Bool {
        let trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        if let (table, column) = alterAddColumn(trimmed) {
            let columns = try connection.query("PRAGMA table_info(\"\(table)\")")
            return columns.contains { $0.string("name")?.lowercased() == column.lowercased() }
        }
        if let indexName = createIndexName(trimmed) {
            let rows = try connection.query(
                "SELECT 1 FROM sqlite_master WHERE type='index' AND name = ?", [.text(indexName)]
            )
            return !rows.isEmpty
        }
        // `CREATE TABLE [IF NOT EXISTS] "name" (...)` — a table that already
        // exists must not be recreated (the `IF NOT EXISTS` would hide it, but
        // skipping is the point of the guard and keeps the migration cheap).
        if let tableName = createTableName(trimmed) {
            let rows = try connection.query(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?", [.text(tableName)]
            )
            return !rows.isEmpty
        }
        return false
    }

    /// `CREATE TABLE [IF NOT EXISTS] "name" (...)` → name.
    static func createTableName(_ statement: String) -> String? {
        let pattern = #"^\s*CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?"?(\w+)"?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = statement as NSString
        guard let match = regex.firstMatch(in: statement, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    /// `ALTER TABLE "x" ADD COLUMN "y" ...` → (x, y).
    static func alterAddColumn(_ statement: String) -> (table: String, column: String)? {
        let pattern = #"^\s*ALTER\s+TABLE\s+"?(\w+)"?\s+ADD\s+COLUMN\s+"?(\w+)"?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = statement as NSString
        guard let match = regex.firstMatch(in: statement, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    /// `CREATE [UNIQUE] INDEX [IF NOT EXISTS] name ...` → name.
    static func createIndexName(_ statement: String) -> String? {
        let pattern = #"^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?"?(\w+)"?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = statement as NSString
        guard let match = regex.firstMatch(in: statement, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    /// Drop every user table / index (and reset the version) before rebuilding.
    static func dropAll(_ connection: SQLiteConnection) throws {
        let objects = try connection.query(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'"
        )
        try connection.transaction {
            for row in objects {
                let type = row.string("type") ?? ""
                let name = row.string("name") ?? ""
                switch type {
                case "table":
                    try connection.execute("DROP TABLE IF EXISTS \"\(name)\"")
                case "index":
                    try connection.execute("DROP INDEX IF EXISTS \"\(name)\"")
                case "view":
                    try connection.execute("DROP VIEW IF EXISTS \"\(name)\"")
                case "trigger":
                    try connection.execute("DROP TRIGGER IF EXISTS \"\(name)\"")
                default:
                    break
                }
            }
            try connection.execute("PRAGMA user_version = 0")
        }
    }
}
