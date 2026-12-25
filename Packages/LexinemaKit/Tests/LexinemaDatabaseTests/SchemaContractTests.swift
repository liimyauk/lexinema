import XCTest
@testable import LexinemaDatabase
import LexinemaCore

/// Fixture paths resolved from the package location.
enum DBFixtures {
    static var repoRoot: URL {
        // .../Packages/LexinemaKit/Tests/LexinemaDatabaseTests/<file>
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LexinemaDatabaseTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LexinemaKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
    }

    static func text(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    static func bytes(_ relativePath: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent(relativePath))
    }
}

/// Collects `DbLog` callbacks behind a lock (they may arrive off-thread).
final class DBLogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(subsystem: String, message: String, event: DbEvent)] = []

    func record(_ subsystem: String, _ message: String, _ event: DbEvent) {
        lock.lock()
        entries.append((subsystem, message, event))
        lock.unlock()
    }

    var all: [(subsystem: String, message: String, event: DbEvent)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    var messages: [String] { all.map(\.message) }
    var events: [DbEvent] { all.map(\.event) }
}

/// Runs `sqlite3 <path> .schema` and returns its stdout bytes.
enum SQLiteCLI {
    static func schema(of path: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [path, ".schema"]
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(domain: "sqlite3", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: String(data: errData, encoding: .utf8) ?? "",
            ])
        }
        return data
    }

    static func query(_ path: String, _ sql: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [path, sql]
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(domain: "sqlite3", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: String(data: errData, encoding: .utf8) ?? "",
            ])
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// Schema hard gate: byte-for-byte `sqlite3 .schema` comparison against the
/// golden snapshots, migration paths, and the legacy fallback.
final class SchemaContractTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try makeTempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_db_schema_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func dbPath(_ name: String = "lexinema.sqlite") -> String {
        dir.appendingPathComponent(name).path
    }

    // MARK: Fresh database

    func testFreshDatabaseSchemaIsByteIdenticalToTheGoldenSnapshot() throws {
        let path = dbPath()
        let db = try LexinemaDatabase.open(path)
        XCTAssertEqual(db.userVersion, 9)
        XCTAssertEqual(db.journalMode, "delete")
        XCTAssertTrue(db.foreignKeysEnabled)
        XCTAssertEqual(db.tableNames.count, 13)
        XCTAssertFalse(db.recreated)
        db.close()

        let schema = try SQLiteCLI.schema(of: path)
        let golden = try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql")
        XCTAssertEqual(schema, golden, "fresh v9 .schema differs from the golden snapshot")
        // Also assert the text directly for a readable failure diff.
        XCTAssertEqual(schema.count, golden.count)
        if schema != golden {
            let got = String(data: schema, encoding: .utf8) ?? ""
            let want = String(data: golden, encoding: .utf8) ?? ""
            for (i, (a, b)) in zip(got.split(separator: "\n"), want.split(separator: "\n")).enumerated() where a != b {
                XCTFail("line \(i + 1) differs:\n got: \(a.prefix(200))\nwant: \(b.prefix(200))")
            }
        }
    }

    func testImageCacheDatabaseSchemaIsByteIdenticalToTheGoldenSnapshot() throws {
        let path = dbPath("lexinemaImageCache.db")
        let db = try ImageCacheDatabase.open(path)
        XCTAssertEqual(db.userVersion, 3)
        XCTAssertEqual(db.count(), 0)
        db.close()

        let schema = try SQLiteCLI.schema(of: path)
        let golden = try DBFixtures.bytes("Fixtures/snapshots/orig/db/vidzerImageCache.db.schema.sql")
        XCTAssertEqual(schema, golden, "image cache .schema differs from the golden snapshot")
    }

    // MARK: Migration paths

    func testOpenExistingV9IsIdempotentAndKeepsData() throws {
        let path = dbPath()
        var first = try LexinemaDatabase.open(path)
        first.execute("INSERT INTO sources (type, name, base_url) VALUES ('emby', '客厅', 'http://srv:8096')")
        first.close()

        let logs = DBLogCollector()
        let second = try LexinemaDatabase.open(path, log: { _, message, event in logs.record("", message, event) })
        XCTAssertEqual(second.userVersion, 9)
        XCTAssertFalse(second.recreated)
        XCTAssertEqual(second.query("SELECT * FROM sources").count, 1)
        XCTAssertTrue(logs.messages.contains("Opened library at v9"))
        second.close()

        // The schema text is unchanged after reopening.
        let schema = try SQLiteCLI.schema(of: path)
        let golden = try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql")
        XCTAssertEqual(schema, golden)
    }

    func testRepeatedMigrationsStayIdempotent() throws {
        // Run the migration chain twice over an existing v9 database by
        // calling open and then forcing the as-applied guards.
        let path = dbPath()
        let db = try LexinemaDatabase.open(path)
        let connection = db.connection
        for version in 1...9 {
            for statement in LexinemaTables.migration(forVersion: version) {
                XCTAssertTrue(try LexinemaDatabase.alreadyApplied(connection, statement), statement)
            }
        }
        // Re-running the whole chain does not error (all statements are skipped).
        for version in 1...9 {
            for statement in LexinemaTables.migration(forVersion: version) {
                if try LexinemaDatabase.alreadyApplied(connection, statement) { continue }
                try connection.execute(statement)
            }
        }
        db.close()
        let schema = try SQLiteCLI.schema(of: path)
        XCTAssertEqual(schema, try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql"))
    }

    func testV2ToV9MigrationFillsEverythingAndKeepsData() throws {
        let path = dbPath()
        // Build a v2 database: only the v1 + v2 statement groups.
        let legacy = try SQLiteConnection(path: path)
        for statement in LexinemaTables.migration(forVersion: 1) + LexinemaTables.migration(forVersion: 2) {
            try legacy.execute(statement)
        }
        try legacy.execute("PRAGMA user_version = 2")
        try legacy.execute("INSERT INTO sources (type, name) VALUES ('local', '电影')")
        legacy.close()

        let logs = DBLogCollector()
        let db = try LexinemaDatabase.open(path, log: { _, message, event in logs.record("", message, event) })
        XCTAssertEqual(db.userVersion, 9)
        XCTAssertFalse(db.recreated)
        XCTAssertTrue(logs.messages.contains("Migrated library v2 -> v9"))
        XCTAssertEqual(db.query("SELECT name FROM sources").first?.string("name"), "电影")
        XCTAssertEqual(db.tableNames.count, 13)
        XCTAssertEqual(db.query("PRAGMA table_info(sources)").count, 14)
        XCTAssertEqual(db.journalMode, "delete")
        XCTAssertTrue(db.foreignKeysEnabled)
        db.close()

        let schema = try SQLiteCLI.schema(of: path)
        XCTAssertEqual(schema, try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql"))
    }

    func testV8ToV9UpgradeAppendsDanmakuTableAndIndex() throws {
        let path = dbPath()
        // Build a v8 database: every statement group up to version 8.
        let legacy = try SQLiteConnection(path: path)
        for version in 1...8 {
            for statement in LexinemaTables.migration(forVersion: version) {
                try legacy.execute(statement)
            }
        }
        try legacy.execute("PRAGMA user_version = 8")
        try legacy.execute("INSERT INTO sources (type, name) VALUES ('local', '老库源')")
        let before = try legacy.query(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY rowid"
        ).map { "\($0.string("type") ?? ""):\($0.string("name") ?? "")" }
        legacy.close()

        let db = try LexinemaDatabase.open(path)
        XCTAssertEqual(db.userVersion, 9)
        let after = db.query(
            "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY rowid"
        ).map { "\($0.string("type") ?? ""):\($0.string("name") ?? "")" }
        XCTAssertEqual(Array(after.prefix(before.count)), before, "existing object order must be unchanged")
        XCTAssertEqual(Array(after.dropFirst(before.count)), ["table:danmaku_selections", "index:danmaku_selections_item"])
        XCTAssertEqual(db.query("SELECT name FROM sources").first?.string("name"), "老库源")
        // The v9 DDL matches the source constant minus IF NOT EXISTS (sqlite_master stores the rewritten text).
        let ddl = db.query("SELECT sql FROM sqlite_master WHERE name = 'danmaku_selections'").first?.string("sql") ?? ""
        XCTAssertEqual(ddl, LexinemaTables.danmakuSelections.replacingOccurrences(of: "IF NOT EXISTS ", with: ""))
        XCTAssertTrue(ddl.contains("\"offset_ms\" INTEGER NOT NULL DEFAULT 0"))
        db.close()

        let schema = try SQLiteCLI.schema(of: path)
        XCTAssertEqual(schema, try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql"))
    }

    func testV7ToV8AlterMatchesOriginalEvidence() throws {
        let path = dbPath()
        // Build a genuine v7 database: 12 tables + 8 indexes, `sources` without
        // `connections_json` (the column the v8 ALTER adds).
        let legacy = try SQLiteConnection(path: path)
        for version in 1...7 {
            for statement in LexinemaTables.migration(forVersion: version) {
                try legacy.execute(statement)
            }
        }
        try legacy.execute("PRAGMA user_version = 7")
        let sourceColumnsBefore = try legacy.query("PRAGMA table_info(sources)").compactMap { $0.string("name") }
        XCTAssertEqual(sourceColumnsBefore.count, 13)
        XCTAssertFalse(sourceColumnsBefore.contains("connections_json"), "v7 sources must not have connections_json yet")
        legacy.close()

        let db = try LexinemaDatabase.open(path)
        XCTAssertEqual(db.userVersion, 9)
        // The v8 migration added the column: 13 → 14 columns.
        let sourceColumnsAfter = db.query("PRAGMA table_info(sources)").compactMap { $0.string("name") }
        XCTAssertEqual(sourceColumnsAfter.count, 14)
        XCTAssertEqual(sourceColumnsAfter.last, "connections_json")
        // The rewritten `sources` DDL matches the real 1.1.1 upgrade DB evidence.
        let altered = db.query("SELECT sql FROM sqlite_master WHERE name = 'sources'").first?.string("sql") ?? ""
        let evidence = try DBFixtures.text("Fixtures/evidence/original_db_111_sources_altered.sql")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(altered, evidence)
        XCTAssertEqual(db.query("PRAGMA table_info(sources)").count, 14)
        db.close()

        // The upgraded database ends with the exact golden v9 schema.
        let schema = try SQLiteCLI.schema(of: path)
        XCTAssertEqual(schema, try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql"))
    }

    func testLegacyZeroVersionWithTablesTriggersFallbackRecreationAndLogs() throws {
        let path = dbPath()
        let legacy = try SQLiteConnection(path: path)
        try legacy.execute("CREATE TABLE legacy_stuff (id INTEGER PRIMARY KEY)")
        legacy.close()

        let events = DBLogCollector()
        let db = try LexinemaDatabase.open(path, log: { subsystem, message, event in
            events.record(subsystem, message, event)
        })
        XCTAssertTrue(db.recreated)
        XCTAssertTrue(events.all.contains { $0.message == "Legacy database migration failed; starting with an empty library" && $0.event == .fallback })
        XCTAssertEqual(events.all.first?.subsystem, "lexinema.db")
        XCTAssertEqual(db.userVersion, 9)
        XCTAssertFalse(db.tableNames.contains("legacy_stuff"))
        XCTAssertEqual(db.tableNames.count, 13)
        db.close()

        let schema = try SQLiteCLI.schema(of: path)
        XCTAssertEqual(schema, try DBFixtures.bytes("Fixtures/snapshots/orig120/db/vidzer.sqlite.schema.sql"))
    }

    func testFutureVersionTriggersFallbackRecreation() throws {
        let path = dbPath()
        let legacy = try SQLiteConnection(path: path)
        try legacy.execute("CREATE TABLE t (id INTEGER PRIMARY KEY)")
        try legacy.execute("PRAGMA user_version = 99")
        legacy.close()

        let db = try LexinemaDatabase.open(path)
        XCTAssertTrue(db.recreated)
        XCTAssertEqual(db.userVersion, 9)
        db.close()
    }

    func testMigrationLogsCreatedEventForAFreshLibrary() throws {
        let collector = DBLogCollector()
        let path = dbPath()
        let db = try LexinemaDatabase.open(path, log: { _, message, event in
            collector.record("", message, event)
        })
        XCTAssertEqual(collector.events, [.created])
        XCTAssertTrue(collector.messages[0].hasPrefix("Created library at v9 tables=13"))
        db.close()
    }

    // MARK: Statement constants

    func testCreateStatementsAndMigrationsHaveTheExpectedShape() {
        XCTAssertEqual(LexinemaTables.schemaVersion, 9)
        XCTAssertEqual(LexinemaTables.schemaVersion111, 8)
        XCTAssertEqual(LexinemaTables.imageCacheSchemaVersion, 3)
        XCTAssertEqual(LexinemaTables.migrations.count, 9)
        XCTAssertEqual(LexinemaTables.tableNames.count, 13)
        XCTAssertEqual(LexinemaTables.indexNames.count, 9)
        XCTAssertEqual(lexinemaSchemaVersion, 9)
        XCTAssertEqual(lexinemaImageCacheSchemaVersion, 3)
        XCTAssertEqual(imageCacheObjectTable, LexinemaTables.imageCacheObjectTable)
        XCTAssertEqual(LexinemaTables.addConnectionsJson, "ALTER TABLE \"sources\" ADD COLUMN \"connections_json\" TEXT NULL")
        // Version → group layout mirrors lib/db/tables.dart:
        // v6 = track tables, v7 = 8 indexes, v8 = the connections_json ALTER,
        // v9 = danmaku selections + index.
        XCTAssertEqual(LexinemaTables.migration(forVersion: 6).count, 2)
        XCTAssertEqual(LexinemaTables.migration(forVersion: 7).count, 8)
        XCTAssertEqual(LexinemaTables.migration(forVersion: 8), [LexinemaTables.addConnectionsJson])
        XCTAssertEqual(LexinemaTables.migration(forVersion: 9).count, 2)
        // Statement order (fresh build): the v8 ALTER comes after the v7 index
        // group and before the v9 danmaku table.
        let statements = LexinemaTables.createStatements
        let alterIndex = statements.firstIndex(of: LexinemaTables.addConnectionsJson)!
        let firstIndex = statements.firstIndex(of: LexinemaTables.idxMediaEntriesTmdb)!
        let lastIndex = statements.firstIndex(of: LexinemaTables.idxExternalSubtitleFilesItem)!
        let danmakuIndex = statements.firstIndex(of: LexinemaTables.danmakuSelections)!
        XCTAssertGreaterThan(alterIndex, lastIndex)
        XCTAssertGreaterThan(alterIndex, firstIndex)
        XCTAssertLessThan(alterIndex, danmakuIndex)
        XCTAssertEqual(statements.last, "CREATE INDEX danmaku_selections_item ON danmaku_selections (source_id, remote_key)")
    }

    func testImageCacheDatabaseRecreatesOnVersionMismatch() throws {
        let path = dbPath("lexinemaImageCache.db")
        let db = try ImageCacheDatabase.open(path)
        db.upsert(ImageCacheObject(
            url: "https://image.tmdb.org/t/p/w500/a.jpg",
            key: "tmdb:a",
            relativePath: "lexinemaImageCache/1bb6ee90-c848-11f1-abea-77f53e5ccf78.jpg",
            eTag: "W/\"1\"",
            validTill: 1000,
            touched: 111,
            length: 512
        ))
        XCTAssertEqual(db.count(), 1)
        XCTAssertEqual(db.totalBytes(), 512)
        XCTAssertEqual(db.find("tmdb:a")?.relativePath, "lexinemaImageCache/1bb6ee90-c848-11f1-abea-77f53e5ccf78.jpg")
        db.touch("tmdb:a", touchedMs: 999)
        XCTAssertEqual(db.find("tmdb:a")?.touched, 999)
        XCTAssertEqual(db.objects().first?.key, "tmdb:a")
        XCTAssertEqual(db.oldestFirst().first?.key, "tmdb:a")
        db.remove("tmdb:a")
        XCTAssertEqual(db.count(), 0)
        // Stale version → the cache is rebuilt empty.
        try db.connection.execute("PRAGMA user_version = 1")
        db.close()
        let reopened = try ImageCacheDatabase.open(path)
        XCTAssertEqual(reopened.userVersion, 3)
        XCTAssertEqual(reopened.count(), 0)
        reopened.close()
    }
}
