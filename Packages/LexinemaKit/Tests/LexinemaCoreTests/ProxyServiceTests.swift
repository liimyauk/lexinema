import XCTest
@testable import LexinemaCore

/// Proxy decision tests: system proxy reading (injected dictionary), manual
/// override, per-source override and session configuration.
final class ProxyServiceTests: XCTestCase {
    func testNoProxyLineMatchesTheOriginalLaunchLog() {
        let settings = ProxySettings()
        XCTAssertEqual(
            settings.describe(),
            "Applied proxy settings enabled=false usable=false requiresAuth=false"
        )
        XCTAssertFalse(settings.usable)
        XCTAssertNil(settings.proxyURL)
        XCTAssertNil(settings.proxyString)
    }

    func testParseScutilOutputHttpProxy() {
        let output = """
        <dictionary> {
          HTTPEnable : 1
          HTTPPort : 7890
          HTTPProxy : 127.0.0.1
          HTTPSEnable : 1
          HTTPSPort : 7890
          HTTPSProxy : 127.0.0.1
          SOCKSEnable : 0
          ExceptionsList : <array> {
            0 : *.local
          }
        }
        """
        let settings = ProxyService.parseScutilProxy(output)
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.host, "127.0.0.1")
        XCTAssertEqual(settings.port, 7890)
        XCTAssertTrue(settings.usable)
        XCTAssertFalse(settings.requiresAuth)
        XCTAssertEqual(settings.proxyURL?.absoluteString, "http://127.0.0.1:7890")
        XCTAssertEqual(settings.describe(), "Applied proxy settings enabled=true usable=true requiresAuth=false")
    }

    func testParseScutilAuthProxyAndSocksFallback() {
        let auth = ProxyService.parseScutilProxy("""
        <dictionary> {
          HTTPEnable : 1
          HTTPPort : 3128
          HTTPProxy : proxy.corp
          HTTPProxyUsername : alice
        }
        """)
        XCTAssertTrue(auth.requiresAuth)
        XCTAssertEqual(auth.username, "alice")

        let socks = ProxyService.parseScutilProxy("""
        <dictionary> {
          SOCKSEnable : 1
          SOCKSPort : 1080
          SOCKSProxy : 127.0.0.1
        }
        """)
        XCTAssertTrue(socks.enabled)
        XCTAssertEqual(socks.port, 1080)
        XCTAssertEqual(socks.proxyURL?.absoluteString, "http://127.0.0.1:1080")
    }

    func testEnabledButMissingHostIsUsableFalse() {
        let settings = ProxyService.parseScutilProxy("HTTPEnable : 1\n")
        XCTAssertTrue(settings.enabled)
        XCTAssertFalse(settings.usable)
        XCTAssertEqual(settings.describe(), "Applied proxy settings enabled=true usable=false requiresAuth=false")
    }

    func testParseCFNetworkDictionaryNumbersAndStrings() {
        let dictionary: [String: Any] = [
            "HTTPEnable": NSNumber(value: 1),
            "HTTPProxy": "10.0.0.1",
            "HTTPPort": NSNumber(value: 8080),
            "HTTPSEnable": NSNumber(value: 0),
        ]
        let settings = ProxyService.parseSystemProxyDictionary(dictionary)
        XCTAssertTrue(settings.enabled)
        XCTAssertEqual(settings.host, "10.0.0.1")
        XCTAssertEqual(settings.port, 8080)
        XCTAssertNil(ProxyService.parseSystemProxyDictionary([:]).proxyURL)
    }

    func testInjectedSystemReaderIsUsed() {
        let service = ProxyService(systemReader: { ProxySettings(enabled: true, host: "sys.proxy", port: 1080) })
        XCTAssertEqual(service.readSystemProxy().host, "sys.proxy")
        XCTAssertTrue(service.readSystemProxy().usable)
    }

    func testEffectiveProxyModes() {
        let system = ProxySettings(enabled: true, host: "sys", port: 1080)

        // App mode off → direct regardless of anything.
        let off = ProxyService.effectiveProxy(
            mode: .off, sourceOverride: nil, systemProxy: system,
            host: "custom", port: 8888, username: ""
        )
        XCTAssertFalse(off.enabled)
        XCTAssertNil(off.proxyURL)

        // App mode system → the system proxy.
        let sys = ProxyService.effectiveProxy(
            mode: .system, sourceOverride: nil, systemProxy: system,
            host: "custom", port: 8888, username: ""
        )
        XCTAssertEqual(sys, system)

        // App mode custom → manual host/port, requiresAuth from username.
        let custom = ProxyService.effectiveProxy(
            mode: .custom, sourceOverride: nil, systemProxy: system,
            host: "  custom  ", port: 8888, username: ""
        )
        XCTAssertTrue(custom.enabled)
        XCTAssertEqual(custom.host, "custom")
        XCTAssertEqual(custom.port, 8888)
        XCTAssertFalse(custom.requiresAuth)

        // Custom with username requires auth.
        let customAuth = ProxyService.effectiveProxy(
            mode: .custom, sourceOverride: nil, systemProxy: system,
            host: "custom", port: 8888, username: "bob"
        )
        XCTAssertTrue(customAuth.requiresAuth)

        // Custom without host/port → enabled=false.
        let incomplete = ProxyService.effectiveProxy(
            mode: .custom, sourceOverride: nil, systemProxy: system,
            host: "", port: 0, username: "bob"
        )
        XCTAssertFalse(incomplete.enabled)
        XCTAssertFalse(incomplete.usable)
    }

    func testSourceOverrideWinsOverAppMode() {
        let system = ProxySettings(enabled: true, host: "sys", port: 1080)
        // App mode custom but source says off.
        let overrideOff = ProxyService.effectiveProxy(
            mode: .custom, sourceOverride: .off, systemProxy: system,
            host: "custom", port: 8888, username: ""
        )
        XCTAssertFalse(overrideOff.enabled)
        // App mode off but source says system.
        let overrideSystem = ProxyService.effectiveProxy(
            mode: .off, sourceOverride: .system, systemProxy: system,
            host: "custom", port: 8888, username: ""
        )
        XCTAssertEqual(overrideSystem, system)
        // Follow = app setting.
        let follow = ProxyService.effectiveProxy(
            mode: .system, sourceOverride: .follow, systemProxy: system,
            host: "custom", port: 8888, username: ""
        )
        XCTAssertEqual(follow, system)
    }

    func testSessionConfigurationCarriesProxyDictionaryAndAuth() {
        let proxy = ProxySettings(
            enabled: true, host: "p.host", port: 9090,
            username: "u", password: "p", requiresAuth: true
        )
        let config = ProxyService.sessionConfiguration(for: proxy)
        let dictionary = config.connectionProxyDictionary ?? [:]
        XCTAssertEqual(dictionary["HTTPEnable"] as? Int, 1)
        XCTAssertEqual(dictionary["HTTPProxy"] as? String, "p.host")
        XCTAssertEqual(dictionary["HTTPPort"] as? Int, 9090)
        XCTAssertEqual(dictionary["HTTPSEnable"] as? Int, 1)
        XCTAssertEqual(dictionary["HTTPSProxy"] as? String, "p.host")
        XCTAssertEqual(dictionary["HTTPSPort"] as? Int, 9090)
        XCTAssertEqual(dictionary["ProxyUsername"] as? String, "u")
        XCTAssertEqual(dictionary["ProxyPassword"] as? String, "p")

        // Unusable proxy clears the dictionary (direct connection).
        let direct = ProxyService.sessionConfiguration(for: ProxySettings())
        XCTAssertEqual((direct.connectionProxyDictionary ?? [:]).count, 0)
    }

    func testSessionConfigurationForSourceReadsStoreSettings() async {
        let backend = MemoryPrefsBackend([
            SettingsStore.keyProxyMode: "custom",
            SettingsStore.keyProxyHost: "manual.host",
            SettingsStore.keyProxyPort: 7000,
            SettingsStore.keyProxyUsername: "alice",
        ])
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()

        let system = ProxySettings(enabled: true, host: "sys", port: 1080)
        let config = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system)
        let dictionary = config.connectionProxyDictionary ?? [:]
        XCTAssertEqual(dictionary["HTTPProxy"] as? String, "manual.host")
        XCTAssertEqual(dictionary["HTTPPort"] as? Int, 7000)
        XCTAssertEqual(dictionary["ProxyUsername"] as? String, "alice")

        // Source override off wins.
        let offConfig = ProxyService.sessionConfiguration(for: .off, settings: store, systemProxy: system)
        XCTAssertEqual((offConfig.connectionProxyDictionary ?? [:]).count, 0)
    }

    func testEffectiveModeMapping() {
        XCTAssertEqual(ProxyService.effectiveMode(mode: .system, sourceOverride: nil), .system)
        XCTAssertEqual(ProxyService.effectiveMode(mode: .off, sourceOverride: .follow), .off)
        XCTAssertEqual(ProxyService.effectiveMode(mode: .off, sourceOverride: .system), .system)
        XCTAssertEqual(ProxyService.effectiveMode(mode: .off, sourceOverride: .custom), .custom)
        XCTAssertEqual(ProxyService.effectiveMode(mode: .custom, sourceOverride: .off), .off)
    }

    func testSystemModeLeavesConnectionProxyDictionaryNilSoCFNetworkAppliesTheSystemProxy() async {
        // A system proxy with SOCKS/PAC + exceptions must not be flattened into
        // a hard-coded HTTP/HTTPS dictionary: `nil` lets CFNetwork handle it.
        let backend = MemoryPrefsBackend([SettingsStore.keyProxyMode: "system"])
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        let system = ProxySettings(enabled: true, host: "sys", port: 1080)

        let base = URLSessionConfiguration.ephemeral
        base.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "sentinel", "HTTPPort": 1]
        let config = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system, base: base)
        XCTAssertNil(config.connectionProxyDictionary, "system mode must leave CFNetwork in charge")
        XCTAssertNotNil(base.connectionProxyDictionary, "base must not be mutated in place")
        XCTAssertEqual(base.connectionProxyDictionary?["HTTPProxy"] as? String, "sentinel")

        // A per-source `.system` override behaves the same even when the app mode is custom.
        await store.setProxyMode(.custom)
        let explicit = ProxyService.sessionConfiguration(for: .system, settings: store, systemProxy: system, base: base)
        XCTAssertNil(explicit.connectionProxyDictionary)
    }

    func testOffModeSetsAnExplicitEmptyDictionaryToBypassTheSystemProxy() async {
        let backend = MemoryPrefsBackend([SettingsStore.keyProxyMode: "off"])
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        let system = ProxySettings(enabled: true, host: "sys", port: 1080)

        let config = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system)
        let dictionary = try? XCTUnwrap(config.connectionProxyDictionary)
        XCTAssertNotNil(dictionary, "off mode must be an explicit dictionary, not nil")
        XCTAssertEqual(dictionary?.count, 0)

        // A source `.off` override wins over an app-wide custom mode.
        await store.setProxyMode(.custom)
        await store.setProxyHost("manual.host")
        await store.setProxyPort(7000)
        let override = ProxyService.sessionConfiguration(for: .off, settings: store, systemProxy: system)
        XCTAssertEqual(override.connectionProxyDictionary?.count, 0)
    }

    func testCustomModeBuildsTheManualDictionaryAndFallsBackToDirectWhenIncomplete() async {
        let backend = MemoryPrefsBackend([
            SettingsStore.keyProxyMode: "custom",
            SettingsStore.keyProxyHost: " manual.host ",
            SettingsStore.keyProxyPort: 7000,
        ])
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        let system = ProxySettings(enabled: true, host: "sys", port: 1080)

        let config = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system)
        let dictionary = config.connectionProxyDictionary ?? [:]
        XCTAssertEqual(dictionary["HTTPEnable"] as? Int, 1)
        XCTAssertEqual(dictionary["HTTPProxy"] as? String, "manual.host")
        XCTAssertEqual(dictionary["HTTPPort"] as? Int, 7000)
        XCTAssertEqual(dictionary["HTTPSEnable"] as? Int, 1)
        XCTAssertEqual(dictionary["HTTPSProxy"] as? String, "manual.host")
        XCTAssertEqual(dictionary["HTTPSPort"] as? Int, 7000)
        XCTAssertNil(dictionary["ProxyUsername"])

        // Incomplete custom values → explicit direct connection, never the system proxy.
        await store.setProxyHost("")
        let incomplete = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system)
        XCTAssertEqual(incomplete.connectionProxyDictionary?.count, 0)

        await store.setProxyHost("manual.host")
        await store.setProxyUsername("bob")
        let authenticated = ProxyService.sessionConfiguration(for: nil, settings: store, systemProxy: system)
        XCTAssertEqual(authenticated.connectionProxyDictionary?["ProxyUsername"] as? String, "bob")
    }

    func testSessionConfigurationNeverMutatesTheBaseConfiguration() {
        let base = URLSessionConfiguration.ephemeral
        base.timeoutIntervalForRequest = 5
        base.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "original", "HTTPPort": 9]
        let proxy = ProxySettings(enabled: true, host: "p.host", port: 9090)

        let config = ProxyService.sessionConfiguration(for: proxy, base: base, timeout: 42)
        XCTAssertEqual(config.timeoutIntervalForRequest, 42)
        XCTAssertEqual(config.connectionProxyDictionary?["HTTPProxy"] as? String, "p.host")
        // The template is untouched.
        XCTAssertEqual(base.timeoutIntervalForRequest, 5)
        XCTAssertEqual(base.connectionProxyDictionary?["HTTPProxy"] as? String, "original")
        XCTAssertEqual(base.connectionProxyDictionary?["HTTPPort"] as? Int, 9)
        XCTAssertFalse(config === base)

        // The returning copy is independent of the template afterwards.
        config.connectionProxyDictionary = [:]
        XCTAssertEqual(base.connectionProxyDictionary?["HTTPProxy"] as? String, "original")
    }
}
