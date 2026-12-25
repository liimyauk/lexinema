import XCTest
@testable import LexinemaCore

/// SecureStore contract tests (memory keychain backend; the `security` CLI
/// semantics are reproduced by the backend's error model).
final class SecureStoreTests: XCTestCase {
    func testDefaultNamingContract() {
        XCTAssertEqual(SecureStore.defaultService, "lexinema-desktop")
        XCTAssertEqual(SecureStore.defaultKeyPrefix, "lexinema-v1.")
        XCTAssertEqual(SecureStore.legacyService, "vidzer-clone")
        XCTAssertEqual(SecureStore.renamedLegacyService, "vidzer-desktop")
        XCTAssertEqual(SecureStore.renamedLegacyPrefix, "vidzer-v1.")
        let store = SecureStore(backend: MemoryKeychainBackend())
        XCTAssertEqual(store.key("settings.proxy.password"), "lexinema-v1.settings.proxy.password")
    }

    func testBase64RoundTripWithChineseAndSpecialCharacters() async throws {
        let keychain = MemoryKeychainBackend()
        let store = SecureStore(backend: keychain)
        let secret = "s3cret值!@#$%^&*()_+ {\"json\": true} 密码"
        try await store.write("acc", secret)
        let __lhs1 = await store.read("acc")
        let __rhs1 = secret
        XCTAssertEqual(__lhs1, __rhs1)
        // Stored value is UTF-8 Base64 (pure ASCII).
        let raw = try XCTUnwrap(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.acc"))
        XCTAssertEqual(raw, Data(secret.utf8).base64EncodedString())
        XCTAssertTrue(raw.allSatisfy { $0.isASCII })
    }

    func testReadDecodesLegacyNonBase64Verbatim() async throws {
        let keychain = MemoryKeychainBackend()
        let store = SecureStore(service: "svc", keyPrefix: "", backend: keychain)
        keychain.setRawValue(service: "svc", account: "acc", value: Data("s3cret值".utf8).base64EncodedString())
        let __lhs2 = await store.read("acc")
        let __rhs2 = "s3cret值"
        XCTAssertEqual(__lhs2, __rhs2)
        keychain.setRawValue(service: "svc", account: "acc", value: "plain-text")
        let __lhs3 = await store.read("acc")
        let __rhs3 = "plain-text"
        XCTAssertEqual(__lhs3, __rhs3)
        keychain.remove(service: "svc", account: "acc")
        let __v1 = await store.read("acc")
        XCTAssertNil(__v1)
        keychain.setRawValue(service: "svc", account: "acc", value: "   ")
        let __v2 = await store.read("acc")
        XCTAssertNil(__v2)
    }

    func testWriteUsesPrefixedAccountAndBase64AndEmptyMeansDelete() async throws {
        let keychain = MemoryKeychainBackend()
        let store = SecureStore(backend: keychain)
        try await store.write("source:emby-1:password", "pw")
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"),
            Data("pw".utf8).base64EncodedString()
        )
        try await store.write("source:emby-1:password", "")
        XCTAssertNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"))
    }

    func testDeleteKeepsAbsentAsSuccess() async {
        let keychain = MemoryKeychainBackend()
        let store = SecureStore(backend: keychain)
        await store.delete("never-existed") // no crash
        await store.delete("never-existed")
    }

    func testWriteFailurePropagates() async {
        let keychain = MemoryKeychainBackend(failure: .interactionNotAllowed)
        let store = SecureStore(backend: keychain)
        do {
            try await store.write("acc", "v")
            XCTFail("expected write to throw")
        } catch {
            XCTAssertTrue("\(error)".contains("interactionNotAllowed"))
        }
    }

    func testMigrateFromLegacyClone() async {
        let keychain = MemoryKeychainBackend()
        keychain.setRawValue(service: "vidzer-clone", account: "source:emby-1:password",
                             value: Data("legacy-pw".utf8).base64EncodedString())
        let store = SecureStore(backend: keychain)
        await store.migrateFromLegacy()
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"),
            Data("legacy-pw".utf8).base64EncodedString()
        )
        XCTAssertNil(keychain.rawValue(service: "vidzer-clone", account: "source:emby-1:password"))

        // Idempotent: a second run finds nothing under the legacy service.
        await store.migrateFromLegacy()
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"),
            Data("legacy-pw".utf8).base64EncodedString()
        )
    }

    func testMigrateRenamedServiceStripsPrefixWithoutDoublePrefix() async {
        let keychain = MemoryKeychainBackend()
        keychain.setRawValue(
            service: "vidzer-desktop",
            account: "vidzer-v1.source:emby-9:password",
            value: Data("migrated-pw".utf8).base64EncodedString()
        )
        let store = SecureStore(backend: keychain)
        await store.migrateRenamedService()
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-9:password"),
            Data("migrated-pw".utf8).base64EncodedString()
        )
        XCTAssertNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.lexinema-v1.source:emby-9:password"))
        XCTAssertNil(keychain.rawValue(service: "vidzer-desktop", account: "vidzer-v1.source:emby-9:password"))
    }

    func testMigrateAllLegacySuccessMovesBothServices() async {
        let keychain = MemoryKeychainBackend()
        keychain.setRawValue(
            service: "vidzer-desktop",
            account: "vidzer-v1.source:emby-1:password",
            value: Data("pw-one".utf8).base64EncodedString()
        )
        keychain.setRawValue(
            service: "vidzer-clone",
            account: "source:emby-2:password",
            value: Data("pw-two".utf8).base64EncodedString()
        )
        // Accounts outside the renamed prefix are left alone.
        keychain.setRawValue(service: "vidzer-desktop", account: "other-account", value: "x")

        let store = SecureStore(backend: keychain)
        let ok = await store.migrateAllLegacy()
        XCTAssertTrue(ok)
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"),
            Data("pw-one".utf8).base64EncodedString()
        )
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-2:password"),
            Data("pw-two".utf8).base64EncodedString()
        )
        XCTAssertNil(keychain.rawValue(service: "vidzer-desktop", account: "vidzer-v1.source:emby-1:password"))
        XCTAssertNil(keychain.rawValue(service: "vidzer-clone", account: "source:emby-2:password"))
        XCTAssertNotNil(keychain.rawValue(service: "vidzer-desktop", account: "other-account"))
        let __lhs4 = await store.read("source:emby-1:password")
        let __rhs4 = "pw-one"
        XCTAssertEqual(__lhs4, __rhs4)
    }

    func testMigrateAllLegacyReturnsFalseWhenOldEntriesAreUnreadable() async {
        // The dump can enumerate entries, but reading the old service fails
        // (interaction denied) — the migration must NOT report success and the
        // old entries must stay.
        let keychain = MemoryKeychainBackend(
            failingReads: ["vidzer-v1.source:emby-1:password", "source:emby-2:password"]
        )
        keychain.setRawValue(
            service: "vidzer-desktop",
            account: "vidzer-v1.source:emby-1:password",
            value: Data("pw-one".utf8).base64EncodedString()
        )
        keychain.setRawValue(
            service: "vidzer-clone",
            account: "source:emby-2:password",
            value: Data("pw-two".utf8).base64EncodedString()
        )
        let store = SecureStore(backend: keychain)
        let ok = await store.migrateAllLegacy()
        XCTAssertFalse(ok)
        XCTAssertNotNil(keychain.rawValue(service: "vidzer-desktop", account: "vidzer-v1.source:emby-1:password"))
        XCTAssertNotNil(keychain.rawValue(service: "vidzer-clone", account: "source:emby-2:password"))
        XCTAssertNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-1:password"))
        XCTAssertNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-2:password"))
    }

    func testMigrateAllLegacyMissingEntriesAreSkippedAsSuccess() async {
        // Enumerated but gone (item not found): safe to skip, the pass succeeds.
        let keychain = MemoryKeychainBackend()
        keychain.setRawValue(service: "vidzer-clone", account: "ghost", value: "")
        let store = SecureStore(backend: keychain)
        // Empty raw value reads as missing.
        let __v = await store.migrateAllLegacy()
        XCTAssertTrue(__v)
    }

    func testMigrateAllLegacyDeleteFailureReturnsFalse() async {
        let keychain = MemoryKeychainBackend(failingDeletes: ["source:emby-3:password"])
        keychain.setRawValue(
            service: "vidzer-clone",
            account: "source:emby-3:password",
            value: Data("pw".utf8).base64EncodedString()
        )
        let store = SecureStore(backend: keychain)
        let __v = await store.migrateAllLegacy()
        XCTAssertFalse(__v)
        // The value was copied (target absent → written) but the old entry
        // could not be removed, so the failure is reported.
        XCTAssertNotNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-3:password"))
    }

    func testMigrateAllLegacyDoesNotOverwriteAnUnreadableTargetOrDeleteTheOldEntry() async {
        let keychain = MemoryKeychainBackend(
            failingReads: ["lexinema-v1.source:emby-4:password"]
        )
        keychain.setRawValue(
            service: "vidzer-clone",
            account: "source:emby-4:password",
            value: Data("old".utf8).base64EncodedString()
        )
        keychain.setRawValue(
            service: "lexinema-desktop",
            account: "lexinema-v1.source:emby-4:password",
            value: Data("new".utf8).base64EncodedString()
        )
        let store = SecureStore(backend: keychain)
        let __v = await store.migrateAllLegacy()
        XCTAssertFalse(__v)
        XCTAssertEqual(
            keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.source:emby-4:password"),
            Data("new".utf8).base64EncodedString()
        )
        XCTAssertNotNil(keychain.rawValue(service: "vidzer-clone", account: "source:emby-4:password"))
    }

    func testDumpKeychainParserHandlesBothServiceForms() {
        let dump = """
        keychain: "/Users/x/Library/Keychains/login.keychain-db"
        attributes:
            "acct"<blob>="lexinema-v1.source:emby-1:password"
            "svce"<blob>="vidzer-desktop"
        keychain: "/Users/x/Library/Keychains/login.keychain-db"
        attributes:
            "acct"<blob>="source:emby-2:password"
            0x00000007 <blob>="vidzer-clone"
        """
        let map = KeychainDumpParser.accountsByService(dump, services: ["vidzer-desktop", "vidzer-clone"])
        XCTAssertEqual(map["vidzer-desktop"], ["lexinema-v1.source:emby-1:password"])
        XCTAssertEqual(map["vidzer-clone"], ["source:emby-2:password"])
    }

    func testLegacyAccountsByServicesReturnsNilWhenBackendFails() {
        let keychain = MemoryKeychainBackend(failure: .backendFailure("dump failed"))
        let store = SecureStore(backend: keychain)
        XCTAssertNil(store.legacyAccountsByServices(["vidzer-clone"]))
        XCTAssertTrue(store.legacyAccounts(legacyService: "vidzer-clone").isEmpty)
    }
}
