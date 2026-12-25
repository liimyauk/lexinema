import Foundation
import Security

/// Keychain backend abstraction: the production implementation talks to
/// `Security.framework`; tests plug in ``MemoryKeychainBackend``.
public protocol KeychainBackend: Sendable {
    /// Read the raw stored value (nil when absent or unreadable).
    /// `throwAuth` lets callers distinguish "not found" from "locked / denied".
    func read(service: String, account: String) throws -> String?
    /// Write (replace when present).
    func write(service: String, account: String, value: String) throws
    /// Delete (absent is success).
    func delete(service: String, account: String) throws
    /// Enumerate accounts per service from a single keychain dump.
    func accountsByService(_ services: Set<String>) throws -> [String: [String]]
}

/// Errors thrown by a keychain backend; `notFound` is the `errSecItemNotFound`
/// (exit 44) case that migrations treat as "safe to skip".
public enum KeychainBackendError: Error, Sendable, Equatable {
    case notFound
    case interactionNotAllowed
    case authenticationFailed
    case unexpectedStatus(Int32)
    case backendFailure(String)

    /// Whether this is the "item does not exist" error.
    public var isNotFound: Bool {
        if case .notFound = self { return true }
        if case .unexpectedStatus(44) = self { return true }
        if case .unexpectedStatus(-25300) = self { return true }
        return false
    }
}

// MARK: - Memory backend

/// In-memory keychain for tests: stores raw values keyed by
/// `(service, account)`, with an optional scripted failure mode.
public final class MemoryKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    /// Raw stored values; account is the full account name (prefix included).
    private var entries: [String: [String: String]] = [:]

    /// When set, every operation fails with this error (simulates a locked
    /// keychain / denied interaction).
    private let failure: KeychainBackendError?
    /// Accounts (full name) whose read fails with `failure`.
    private let failingReads: Set<String>
    /// Accounts (full name) whose delete fails with `failure`.
    private let failingDeletes: Set<String>

    public init(
        failure: KeychainBackendError? = nil,
        failingReads: Set<String> = [],
        failingDeletes: Set<String> = []
    ) {
        self.failure = failure
        self.failingReads = failingReads
        self.failingDeletes = failingDeletes
    }

    // MARK: Test helpers

    /// Raw value stored for `(service, account)`.
    public func rawValue(service: String, account: String) -> String? {
        withLock { entries[service]?[account] }
    }

    /// Seed an entry directly (bypasses the API under test).
    public func setRawValue(service: String, account: String, value: String) {
        withLock { entries[service, default: [:]][account] = value }
    }

    /// All accounts of a service.
    public func accounts(service: String) -> [String] {
        withLock { Array(entries[service]?.keys ?? [:].keys).sorted() }
    }

    /// Remove every account of a service.
    public func removeService(_ service: String) {
        withLock { entries[service] = nil }
    }

    /// Remove one account.
    public func remove(service: String, account: String) {
        withLock { entries[service]?[account] = nil }
    }

    public func allEntries() -> [String: [String: String]] {
        withLock { entries }
    }

    // MARK: KeychainBackend

    /// Whether one of the scripted-failure sets targets this account. Test
    /// code writes the logical key (`source:emby-1:password`); the store's
    /// legacy reads pass the full account (`vidzer-v1.source:emby-1:password`),
    /// so compare on the suffix after the version prefix as well.
    private func isFailing(_ set: Set<String>, _ account: String) -> Bool {
        if set.contains(account) { return true }
        // Names are `<prefix><logical key>`. Test fixtures name the logical
        // key, so also match any account whose trailing segment after a
        // version prefix equals the requested entry.
        for entry in set {
            if account == entry { return true }
            if account.hasSuffix("." + entry) { return true }
        }
        return false
    }

    public func read(service: String, account: String) throws -> String? {
        if isFailing(failingReads, account) {
            throw failure ?? .interactionNotAllowed
        }
        if failure == .interactionNotAllowed { throw failure! }
        return withLock { entries[service]?[account] }
    }

    public func write(service: String, account: String, value: String) throws {
        if let failure { throw failure }
        withLock { entries[service, default: [:]][account] = value }
    }

    public func delete(service: String, account: String) throws {
        if isFailing(failingDeletes, account) {
            throw failure ?? .interactionNotAllowed
        }
        if failure == .interactionNotAllowed { throw failure! }
        withLock { entries[service]?[account] = nil }
    }

    public func accountsByService(_ services: Set<String>) throws -> [String: [String]] {
        if let failure { throw failure }
        return withLock {
            var out: [String: [String]] = [:]
            for service in services {
                out[service] = Array(entries[service]?.keys ?? [:].keys).sorted()
            }
            return out
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - Security.framework backend

/// Production keychain backend using `Security.framework`.
public struct SecurityFrameworkKeychainBackend: KeychainBackend {
    public init() {}

    public func read(service: String, account: String) throws -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw KeychainBackendError.interactionNotAllowed }
        if status == errSecAuthFailed { throw KeychainBackendError.authenticationFailed }
        guard status == errSecSuccess else { throw KeychainBackendError.unexpectedStatus(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    public func write(service: String, account: String, value: String) throws {
        let data = Data(value.utf8)
        let query = baseQuery(service: service, account: account)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainBackendError.unexpectedStatus(addStatus)
            }
            return
        }
        throw KeychainBackendError.unexpectedStatus(updateStatus)
    }

    public func delete(service: String, account: String) throws {
        let status = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        throw KeychainBackendError.unexpectedStatus(status)
    }

    /// The production backend cannot cheaply enumerate a single service's
    /// accounts (the `security dump-keychain` path is the CLI one); reads the
    /// login keychain dump text when available and parses it the same way.
    public func accountsByService(_ services: Set<String>) throws -> [String: [String]] {
        // Enumerate via `security dump-keychain` (read-only, no interaction
        // for generic passwords the user owns) and parse the blocks.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["dump-keychain"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            throw KeychainBackendError.backendFailure("\(error)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw KeychainBackendError.unexpectedStatus(process.terminationStatus)
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return KeychainDumpParser.accountsByService(text, services: services)
    }

    private func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Parses `security dump-keychain` output into accounts per service.
///
/// Service names appear either as `"svce"<blob>="..."` or, for entries added by
/// old `add-generic-password` calls, as `0x00000007 <blob>="..."`; accounts
/// appear as `"acct"<blob>="..."`. Blocks start with `keychain: `.
public enum KeychainDumpParser {
    private static let svceRegex = try! NSRegularExpression(pattern: #""svce"<blob>="(.*)""#)
    private static let svceHexRegex = try! NSRegularExpression(pattern: #"0x00000007 <blob>="(.*)""#)
    private static let acctRegex = try! NSRegularExpression(pattern: #""acct"<blob>="(.*)""#)

    public static func accountsByService(_ dump: String, services: Set<String>) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for service in services { out[service] = [] }
        var service: String?
        var account: String?

        func flush() {
            if let service, let account, out[service] != nil {
                out[service]?.append(account)
            }
            service = nil
            account = nil
        }

        for line in dump.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("keychain: ") {
                flush()
                continue
            }
            if service == nil {
                if let hit = firstMatch(svceRegex, line) ?? firstMatch(svceHexRegex, line) {
                    service = hit
                    continue
                }
            }
            if account == nil, let hit = firstMatch(acctRegex, line) {
                account = hit
            }
        }
        flush()
        return out
    }

    private static func firstMatch(_ regex: NSRegularExpression, _ line: String) -> String? {
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let range = match.range(at: 1)
        return range.location == NSNotFound ? nil : ns.substring(with: range)
    }
}

// MARK: - SecureStore

/// Keychain secret store — port of `lib/store/secure_store.dart`.
///
/// Naming contract (aligned with the original `flutter_secure_storage` pool):
/// * `service = "lexinema-desktop"`
/// * `account = "lexinema-v1.<key>"`
///
/// Values are stored UTF-8 → Base64 (pure ASCII, so non-ASCII passwords survive
/// the keychain round-trip); legacy non-Base64 entries are returned verbatim.
public struct SecureStore: Sendable {
    /// The original `flutter_secure_storage` service name.
    public static let defaultService = "lexinema-desktop"
    /// The original versioned key prefix.
    public static let defaultKeyPrefix = "lexinema-v1."
    /// Service name before P12 (a migration source).
    public static let legacyService = "vidzer-clone"
    /// Service name / prefix before the P20.2 rename (`vidzer-desktop` + `vidzer-v1.`).
    public static let renamedLegacyService = "vidzer-desktop"
    public static let renamedLegacyPrefix = "vidzer-v1."

    public let service: String
    public let keyPrefix: String
    public let backend: KeychainBackend

    public init(
        service: String = SecureStore.defaultService,
        keyPrefix: String = SecureStore.defaultKeyPrefix,
        backend: KeychainBackend? = nil
    ) {
        self.service = service
        self.keyPrefix = keyPrefix
        self.backend = backend ?? SecurityFrameworkKeychainBackend()
    }

    /// The actual keychain account name (prefix included).
    public func key(_ account: String) -> String { "\(keyPrefix)\(account)" }

    /// Read; nil when missing or unreadable.
    ///
    /// A non-Base64 legacy value is returned verbatim.
    public func read(_ account: String) async -> String? {
        guard let raw = try? backend.read(service: service, account: key(account)) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let decoded = decodeBase64(trimmed) { return decoded }
        return trimmed
    }

    /// Write; empty value is equivalent to delete.
    ///
    /// - Throws: when the backend rejects the write (never silently drops a
    ///   credential).
    public func write(_ account: String, _ value: String) async throws {
        if value.isEmpty {
            await delete(account)
            return
        }
        let encoded = Data(value.utf8).base64EncodedString()
        try backend.write(service: service, account: key(account), value: encoded)
    }

    /// Delete; an absent entry is success.
    public func delete(_ account: String) async {
        _ = try? backend.delete(service: service, account: key(account))
    }

    // MARK: - Legacy migration

    /// Read a legacy entry while distinguishing "missing" from "exists but unreadable".
    ///
    /// `find-generic-password` non-zero exits can mean either "gone" or "the
    /// keychain is locked / interaction is disabled"; the latter must be
    /// reported to the caller so a completion marker is never set over a skip.
    private func readLegacy(
        _ store: SecureStore, _ fullAccount: String
    ) -> (value: String?, missing: Bool) {
        do {
            let raw = try store.backend.read(service: store.service, account: fullAccount)
            guard let raw else { return (nil, true) }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return (nil, true) }
            if let decoded = decodeBase64(trimmed) { return (decoded, false) }
            return (trimmed, false)
        } catch let error as KeychainBackendError where error.isNotFound {
            return (nil, true)
        } catch {
            // Locked / denied / unexpected exit: not missing, not readable.
            return (nil, false)
        }
    }

    private func deleteLegacy(_ store: SecureStore, _ fullAccount: String) -> Bool {
        do {
            try store.backend.delete(service: store.service, account: fullAccount)
            return true
        } catch let error as KeychainBackendError where error.isNotFound {
            return true
        } catch {
            return false
        }
    }

    private func backendAccounts(services: Set<String>) -> [String: [String]]? {
        do {
            return try backend.accountsByService(services)
        } catch {
            return nil
        }
    }

    /// Accounts under the old service names (single `dump-keychain` parse).
    public func legacyAccountsByServices(_ services: Set<String>) -> [String: [String]]? {
        backendAccounts(services: services)
    }

    /// All accounts under the legacy service name.
    public func legacyAccounts(legacyService: String = SecureStore.legacyService) -> [String] {
        let map = backendAccounts(services: [legacyService])
        return map?[legacyService] ?? []
    }

    /// Migrate both historical service names in one pass; returns whether
    /// everything succeeded.
    ///
    /// `vidzer-desktop` accounts carry the old `vidzer-v1.` prefix (stripped on
    /// migration); `vidzer-clone` accounts are already un-prefixed. A read that
    /// returns "missing" (item not found) is skipped safely; any other failure
    /// (locked keychain, auth denied, delete rejected) makes the result `false`
    /// and never deletes the old entry.
    public func migrateAllLegacy() async -> Bool {
        let grouped = backendAccounts(services: [Self.renamedLegacyService, Self.legacyService])
        guard let grouped else { return false }
        var allSucceeded = true

        let renamedLegacy = SecureStore(
            service: Self.renamedLegacyService, keyPrefix: "", backend: backend
        )
        for fullAccount in grouped[Self.renamedLegacyService] ?? [] {
            guard fullAccount.hasPrefix(Self.renamedLegacyPrefix) else { continue }
            let old = readLegacy(renamedLegacy, fullAccount)
            if old.missing { continue }
            if old.value == nil || old.value!.isEmpty {
                // Entry exists but can't be read (locked / interaction denied /
                // auth failure): the migration is incomplete — report failure.
                allSucceeded = false
                continue
            }
            let account = String(fullAccount.dropFirst(Self.renamedLegacyPrefix.count))
            let existing = readLegacy(self, key(account))
            if !existing.missing, existing.value == nil {
                // Target slot exists but is unreadable (ACL denied): don't
                // overwrite and don't delete the old copy.
                allSucceeded = false
                continue
            }
            if (existing.value ?? "").isEmpty {
                do {
                    try await write(account, old.value!)
                } catch {
                    allSucceeded = false
                    continue
                }
            }
            if !deleteLegacy(renamedLegacy, fullAccount) {
                allSucceeded = false
            }
        }

        let legacy = SecureStore(
            service: Self.legacyService, keyPrefix: "", backend: backend
        )
        for account in grouped[Self.legacyService] ?? [] {
            let old = readLegacy(legacy, account)
            if old.missing { continue }
            if old.value == nil || old.value!.isEmpty {
                allSucceeded = false
                continue
            }
            let existing = readLegacy(self, key(account))
            if !existing.missing, existing.value == nil {
                allSucceeded = false
                continue
            }
            if (existing.value ?? "").isEmpty {
                do {
                    try await write(account, old.value!)
                } catch {
                    allSucceeded = false
                    continue
                }
            }
            if !deleteLegacy(legacy, account) {
                allSucceeded = false
            }
        }
        return allSucceeded
    }

    /// One-time migration from `vidzer-desktop` / `vidzer-v1.` → current
    /// service / prefix. Single-entry failures don't stop the rest.
    public func migrateRenamedService() async {
        let legacy = SecureStore(
            service: Self.renamedLegacyService, keyPrefix: "", backend: backend
        )
        for fullAccount in legacyAccounts(legacyService: Self.renamedLegacyService) {
            do {
                guard fullAccount.hasPrefix(Self.renamedLegacyPrefix) else { continue }
                // Legacy values were stored as UTF-8 Base64; decode the legacy
                // payload before re-encoding it for the new naming.
                let old = readLegacy(legacy, fullAccount)
                guard let value = old.value, !value.isEmpty else { continue }
                let account = String(fullAccount.dropFirst(Self.renamedLegacyPrefix.count))
                let existing = await read(account)
                if existing == nil || existing!.isEmpty {
                    try await write(account, value)
                }
                try legacy.backend.delete(service: legacy.service, account: fullAccount)
            } catch {
                // One entry failing doesn't affect the rest.
            }
        }
    }

    /// One-time migration from `vidzer-clone` (no prefix) → current naming.
    public func migrateFromLegacy(legacyService: String = SecureStore.legacyService) async {
        let legacy = SecureStore(service: legacyService, keyPrefix: "", backend: backend)
        for account in legacyAccounts(legacyService: legacyService) {
            do {
                // Legacy values were stored as UTF-8 Base64; decode before
                // re-encoding them for the new naming.
                let old = readLegacy(legacy, account)
                guard let value = old.value, !value.isEmpty else { continue }
                let existing = await read(account)
                if existing == nil || existing!.isEmpty {
                    try await write(account, value)
                }
                try legacy.backend.delete(service: legacy.service, account: account)
            } catch {
                // One entry failing doesn't affect the rest.
            }
        }
    }

    // MARK: - Decoding

    private func decodeBase64(_ text: String) -> String? {
        guard let data = Data(base64Encoded: text, options: []) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
