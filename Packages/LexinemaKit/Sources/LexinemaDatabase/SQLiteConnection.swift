import Foundation
import SQLite3

/// SQLite error with the failing SQL and the `sqlite3_errmsg` text.
public struct SQLiteError: Error, Sendable, CustomStringConvertible, LocalizedError {
    public let code: Int32
    public let message: String
    public let sql: String?

    public init(code: Int32, message: String, sql: String? = nil) {
        self.code = code
        self.message = message
        self.sql = sql
    }

    public var description: String {
        if let sql { return "SQLite error \(code): \(message) [\(sql)]" }
        return "SQLite error \(code): \(message)"
    }

    public var errorDescription: String? { description }
}

/// A dynamically typed SQLite value.
public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    /// Convenience: bind `Int` directly.
    public static func integer(_ value: Int) -> SQLiteValue { .integer(Int64(value)) }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var intValue: Int64? {
        switch self {
        case .integer(let v): return v
        case .double(let v): return Int64(v)
        case .text(let s): return Int64(s)
        case .blob, .null: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .integer(let v): return Double(v)
        case .double(let v): return v
        case .text(let s): return Double(s)
        case .blob, .null: return nil
        }
    }

    public var stringValue: String? {
        switch self {
        case .text(let s): return s
        case .integer(let v): return String(v)
        case .double(let v): return String(v)
        case .blob, .null: return nil
        }
    }

    public var dataValue: Data? {
        switch self {
        case .blob(let d): return d
        case .text(let s): return Data(s.utf8)
        case .integer, .double, .null: return nil
        }
    }
}

/// One result row, column-name addressed.
public struct SQLiteRow: Sendable {
    public let columns: [String]
    public let values: [SQLiteValue]
    private let index: [String: Int]

    public init(columns: [String], values: [SQLiteValue]) {
        self.columns = columns
        self.values = values
        var map: [String: Int] = [:]
        map.reserveCapacity(columns.count)
        for (i, name) in columns.enumerated() where map[name] == nil {
            map[name] = i
        }
        self.index = map
    }

    init(columns: [String], values: [SQLiteValue], index: [String: Int]) {
        self.columns = columns
        self.values = values
        self.index = index
    }

    public subscript(column: String) -> SQLiteValue {
        guard let i = index[column], i < values.count else { return .null }
        return values[i]
    }

    public subscript(columnIndex: Int) -> SQLiteValue {
        guard columnIndex >= 0, columnIndex < values.count else { return .null }
        return values[columnIndex]
    }

    /// Int column (`NULL` → nil).
    public func int(_ column: String) -> Int? {
        switch self[column] {
        case .integer(let v): return Int(v)
        case .double(let v): return Int(v)
        case .text(let s): return Int(s)
        case .blob, .null: return nil
        }
    }

    public func int64(_ column: String) -> Int64? {
        switch self[column] {
        case .integer(let v): return v
        case .double(let v): return Int64(v)
        case .text(let s): return Int64(s)
        case .blob, .null: return nil
        }
    }

    public func double(_ column: String) -> Double? {
        switch self[column] {
        case .integer(let v): return Double(v)
        case .double(let v): return v
        case .text(let s): return Double(s)
        case .blob, .null: return nil
        }
    }

    public func string(_ column: String) -> String? {
        switch self[column] {
        case .text(let s): return s
        case .integer(let v): return String(v)
        case .double(let v): return String(v)
        case .blob, .null: return nil
        }
    }

    public func data(_ column: String) -> Data? {
        self[column].dataValue
    }

    /// 0/1 or bool-ish integer column.
    public func bool(_ column: String) -> Bool? {
        switch self[column] {
        case .integer(let v): return v != 0
        case .double(let v): return v != 0
        case .text(let s): return s == "1" || s.lowercased() == "true"
        case .blob, .null: return nil
        }
    }

    public func isNull(_ column: String) -> Bool {
        self[column].isNull
    }
}

/// Bindable parameter for a prepared statement.
public enum SQLiteBind: Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public init(_ value: SQLiteValue) {
        switch value {
        case .null: self = .null
        case .integer(let v): self = .int(v)
        case .double(let v): self = .double(v)
        case .text(let v): self = .text(v)
        case .blob(let v): self = .blob(v)
        }
    }

    public static func optionalInt(_ value: Int?) -> SQLiteBind {
        guard let value else { return .null }
        return .int(Int64(value))
    }

    public static func optionalDouble(_ value: Double?) -> SQLiteBind {
        guard let value else { return .null }
        return .double(value)
    }

    public static func optionalText(_ value: String?) -> SQLiteBind {
        guard let value else { return .null }
        return .text(value)
    }

    public static func bool(_ value: Bool) -> SQLiteBind {
        .int(value ? 1 : 0)
    }
}

/// Lightweight thread-safe SQLite wrapper (system `SQLite3`, no dependencies).
///
/// * one connection per instance, serialised behind a single lock (recursive
///   so a `transaction { ... }` body can call `query`/`execute`/`transaction`
///   again);
/// * callers outside a transaction get an implicit transaction around a
///   single write so a statement is never half-applied.
public final class SQLiteConnection: @unchecked Sendable {
    private static let maxCachedStatements = 128

    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var depth = 0
    private var statementCache: [String: OpaquePointer] = [:]
    private var statementOrder: [String] = []

    public let path: String

    /// Open (or create) a database file; `path` may be `:memory:`.
    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let parent = (path as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                try FileManager.default.createDirectory(
                    atPath: parent, withIntermediateDirectories: true
                )
            }
        }
        var db: OpaquePointer?
        // Access is strictly serialized by `self.lock`, so NOMUTEX avoids redundant SQLite mutexes.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let status = sqlite3_open_v2(path, &db, flags, nil)
        guard status == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let db { sqlite3_close(db) }
            throw SQLiteError(code: status, message: message)
        }
        handle = db
        // Wait for a transient lock instead of failing immediately.
        sqlite3_busy_timeout(db, 5_000)
        // Non-persistent connection-level tuning (does not affect `.schema` or `journal_mode`).
        _ = sqlite3_exec(db, "PRAGMA temp_store = MEMORY; PRAGMA cache_size = -16000; PRAGMA mmap_size = 67108864;", nil, nil, nil)
    }

    deinit {
        for (_, stmt) in statementCache {
            sqlite3_finalize(stmt)
        }
        statementCache.removeAll()
        statementOrder.removeAll()
        if let handle {
            sqlite3_close(handle)
        }
    }

    /// Close the underlying handle (idempotent).
    public func close() {
        withLock {
            for (_, stmt) in statementCache {
                sqlite3_finalize(stmt)
            }
            statementCache.removeAll()
            statementOrder.removeAll()
            if let handle {
                sqlite3_close(handle)
                self.handle = nil
            }
        }
    }

    private var isClosed: Bool {
        handle == nil
    }

    // MARK: - Query / execute

    /// Run a SELECT and return all rows.
    public func query(_ sql: String, _ binds: [SQLiteBind] = []) throws -> [SQLiteRow] {
        try withLock {
            guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "connection is closed", sql: sql) }
            let prepared = try prepareLocked(sql, handle: handle)
            let statement = prepared.statement
            defer {
                if prepared.cached {
                    sqlite3_reset(statement)
                } else {
                    sqlite3_finalize(statement)
                }
            }
            try bindLocked(statement, binds, sql: sql, handle: handle)
            var rows: [SQLiteRow] = []
            let columnCount = Int(sqlite3_column_count(statement))
            var names: [String] = []
            names.reserveCapacity(columnCount)
            var columnIndex: [String: Int] = [:]
            columnIndex.reserveCapacity(columnCount)
            for i in 0..<columnCount {
                let name = String(cString: sqlite3_column_name(statement, Int32(i)))
                names.append(name)
                if columnIndex[name] == nil {
                    columnIndex[name] = i
                }
            }
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_ROW {
                    var values: [SQLiteValue] = []
                    values.reserveCapacity(columnCount)
                    for i in 0..<columnCount {
                        values.append(SQLiteConnection.value(from: statement, column: Int32(i)))
                    }
                    rows.append(SQLiteRow(columns: names, values: values, index: columnIndex))
                } else if status == SQLITE_DONE {
                    break
                } else {
                    throw sqliteError(handle: handle, code: status, sql: sql)
                }
            }
            return rows
        }
    }

    /// Run a statement that returns no rows (INSERT / UPDATE / DELETE / DDL).
    public func execute(_ sql: String, _ binds: [SQLiteBind] = []) throws {
        try withLock {
            guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "connection is closed", sql: sql) }
            try executeLocked(sql, binds: binds, handle: handle)
        }
    }

    /// Run several statements in one implicit transaction.
    public func executeScript(_ statements: [String]) throws {
        try withLock {
            guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "connection is closed") }
            try beginLocked(handle)
            do {
                for sql in statements {
                    try executeLocked(sql, binds: [], handle: handle)
                }
                try commitLocked(handle)
            } catch {
                _ = try? rollbackLocked(handle)
                throw error
            }
        }
    }

    // MARK: - Rows affected

    /// Last auto-generated rowid.
    public var lastInsertRowId: Int {
        withLock {
            guard let handle else { return 0 }
            return Int(sqlite3_last_insert_rowid(handle))
        }
    }

    /// Rows modified by the most recent statement.
    public var updatedRows: Int {
        withLock {
            guard let handle else { return 0 }
            return Int(sqlite3_changes(handle))
        }
    }

    // MARK: - Transactions

    /// Run `body` inside a transaction; roll back and rethrow on error.
    ///
    /// Nested calls join the outer transaction (a failure rolls the whole
    /// outer block back).
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try withLock {
            guard let handle else { throw SQLiteError(code: SQLITE_MISUSE, message: "connection is closed") }
            if depth == 0 {
                try beginLocked(handle)
            }
            depth += 1
            do {
                let result = try body()
                depth -= 1
                if depth == 0 { try commitLocked(handle) }
                return result
            } catch {
                depth -= 1
                if depth == 0 { _ = try? rollbackLocked(handle) }
                throw error
            }
        }
    }

    private func beginLocked(_ handle: OpaquePointer) throws {
        try execSimple("BEGIN IMMEDIATE", handle: handle)
    }

    private func commitLocked(_ handle: OpaquePointer) throws {
        try execSimple("COMMIT", handle: handle)
    }

    private func rollbackLocked(_ handle: OpaquePointer) throws {
        try execSimple("ROLLBACK", handle: handle)
    }

    private func execSimple(_ sql: String, handle: OpaquePointer) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if status != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errorMessage { sqlite3_free(errorMessage) }
            throw SQLiteError(code: status, message: message, sql: sql)
        }
    }

    // MARK: - Internal

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private static func shouldCacheStatement(_ sql: String) -> Bool {
        var idx = sql.utf8.startIndex
        let end = sql.utf8.endIndex
        while idx < end {
            let b = sql.utf8[idx]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                idx = sql.utf8.index(after: idx)
            } else {
                break
            }
        }
        guard idx < end else { return false }
        var prefix = ""
        prefix.reserveCapacity(8)
        while idx < end && prefix.count < 8 {
            let b = sql.utf8[idx]
            if (b >= 0x41 && b <= 0x5A) {
                prefix.append(Character(UnicodeScalar(b + 32)))
            } else if (b >= 0x61 && b <= 0x7A) {
                prefix.append(Character(UnicodeScalar(b)))
            } else {
                break
            }
            idx = sql.utf8.index(after: idx)
        }
        switch prefix {
        case "pragma", "create", "alter", "drop", "vacuum", "begin", "commit", "rollback":
            return false
        default:
            return true
        }
    }

    private func prepareLocked(_ sql: String, handle: OpaquePointer) throws -> (statement: OpaquePointer, cached: Bool) {
        if let cached = statementCache[sql] {
            if statementOrder.last != sql, let pos = statementOrder.firstIndex(of: sql) {
                statementOrder.remove(at: pos)
                statementOrder.append(sql)
            }
            return (cached, true)
        }
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            throw sqrtError(handle: handle, code: status, sql: sql)
        }
        if Self.shouldCacheStatement(sql) {
            if statementCache.count >= Self.maxCachedStatements, !statementOrder.isEmpty {
                let evictedKey = statementOrder.removeFirst()
                if let evictedStmt = statementCache.removeValue(forKey: evictedKey) {
                    sqlite3_finalize(evictedStmt)
                }
            }
            statementCache[sql] = statement
            statementOrder.append(sql)
            return (statement, true)
        }
        return (statement, false)
    }

    private func executeLocked(_ sql: String, binds: [SQLiteBind], handle: OpaquePointer) throws {
        let prepared = try prepareLocked(sql, handle: handle)
        let statement = prepared.statement
        defer {
            if prepared.cached {
                sqlite3_reset(statement)
            } else {
                sqlite3_finalize(statement)
            }
        }
        try bindLocked(statement, binds, sql: sql, handle: handle)
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW { continue }
            if status == SQLITE_DONE { return }
            throw sqliteError(handle: handle, code: status, sql: sql)
        }
    }

    private func bindLocked(
        _ statement: OpaquePointer, _ binds: [SQLiteBind], sql: String, handle: OpaquePointer
    ) throws {
        // Reset bindings from a previous use of the cached statement.
        sqlite3_clear_bindings(statement)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, bind) in binds.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch bind {
            case .null:
                status = sqlite3_bind_null(statement, index)
            case .int(let value):
                status = sqlite3_bind_int64(statement, index, value)
            case .double(let value):
                status = sqlite3_bind_double(statement, index, value)
            case .text(let value):
                status = sqlite3_bind_text(statement, index, value, -1, transient)
            case .blob(let data):
                status = data.withUnsafeBytes { raw in
                    sqlite3_bind_blob(statement, index, raw.baseAddress, Int32(raw.count), transient)
                }
            }
            if status != SQLITE_OK {
                throw sqliteError(handle: handle, code: status, sql: sql)
            }
        }
    }

    private static func value(from statement: OpaquePointer, column: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            return .double(sqlite3_column_double(statement, column))
        case SQLITE_TEXT:
            if let text = sqlite3_column_text(statement, column) {
                return .text(String(cString: text))
            }
            return .text("")
        case SQLITE_BLOB:
            let length = Int(sqlite3_column_bytes(statement, column))
            if let bytes = sqlite3_column_blob(statement, column), length > 0 {
                return .blob(Data(bytes: bytes, count: length))
            }
            return .blob(Data())
        default:
            return .null
        }
    }

    private func sqliteError(handle: OpaquePointer, code: Int32, sql: String) -> SQLiteError {
        SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)), sql: sql)
    }

    /// Used before a statement is prepared (the handle may already be closed).
    private func sqrtError(handle: OpaquePointer, code: Int32, sql: String) -> SQLiteError {
        SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)), sql: sql)
    }
}
