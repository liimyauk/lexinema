import Foundation
import CoreFoundation

/// One resolved proxy configuration (system or manual).
public struct ProxySettings: Sendable, Equatable {
    public var enabled: Bool
    /// Proxy host (empty = direct connection).
    public var host: String
    public var port: Int
    public var username: String
    public var password: String
    /// Whether authentication is needed (a username means yes).
    public var requiresAuth: Bool

    public init(
        enabled: Bool = false,
        host: String = "",
        port: Int = 0,
        username: String = "",
        password: String = "",
        requiresAuth: Bool = false
    ) {
        self.enabled = enabled
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.requiresAuth = requiresAuth
    }

    /// Usable: enabled and host + port are complete.
    public var usable: Bool { enabled && !host.isEmpty && port > 0 }

    /// The original log line fragment.
    public func describe() -> String {
        "Applied proxy settings enabled=\(enabled) usable=\(usable) requiresAuth=\(requiresAuth)"
    }

    /// Proxy URL for `URLSession`/`URLRequest`; nil when unusable.
    public var proxyURL: URL? {
        guard usable, let url = URL(string: "http://\(host):\(port)") else { return nil }
        return url
    }

    /// `PROXY host:port` line for `URLSessionConfiguration.connectionProxyDictionary`.
    public var proxyString: String? {
        guard let proxyURL, let host = proxyURL.host, let port = proxyURL.port else { return nil }
        return "PROXY \(host):\(port)"
    }
}

/// Reads the macOS system proxy and builds per-URL session configurations.
///
/// The original app logs the system proxy at launch:
/// ```
/// [lexinema.net] Applied proxy settings enabled=false usable=false requiresAuth=false
/// ```
/// Users can override it in settings (`settings.proxy.*`); a manual override
/// wins over the system proxy, and each source can override the app-wide mode.
public struct ProxyService: Sendable {
    /// Reader for the system proxy: by default
    /// `CFNetworkCopySystemProxySettings()`, injectable for tests.
    public typealias SystemProxyReader = @Sendable () -> ProxySettings

    private let systemReader: SystemProxyReader

    public init(systemReader: @escaping SystemProxyReader = ProxyService.readCFNetworkProxySettings) {
        self.systemReader = systemReader
    }

    /// Read macOS system proxy settings (CFNetwork, the same dictionary
    /// `scutil --proxy` prints).
    public func readSystemProxy() -> ProxySettings {
        systemReader()
    }

    // MARK: - CFNetwork dictionary parsing

    /// Read via `CFNetworkCopySystemProxySettings()`.
    public static func readCFNetworkProxySettings() -> ProxySettings {
        guard let unmanaged = CFNetworkCopySystemProxySettings() else { return ProxySettings() }
        let dictionary = unmanaged.takeRetainedValue() as? [String: Any] ?? [:]
        return parseSystemProxyDictionary(dictionary)
    }

    /// Parse the CFNetwork proxy dictionary (also the `scutil --proxy` value).
    public static func parseSystemProxyDictionary(_ values: [String: Any]) -> ProxySettings {
        func enabled(_ key: String) -> Bool {
            guard let value = values[key] else { return false }
            if let n = value as? NSNumber { return n.intValue == 1 || n.boolValue }
            if let s = value as? String { return s == "1" || s == "true" }
            return false
        }
        func string(_ key: String) -> String? {
            values[key] as? String
        }
        func int(_ key: String) -> Int? {
            if let n = values[key] as? NSNumber { return n.intValue }
            if let s = values[key] as? String { return Int(s) }
            return nil
        }

        let http = enabled("HTTPEnable")
        let https = enabled("HTTPSEnable")
        let socks = enabled("SOCKSEnable")
        let anyEnabled = http || https || socks

        let hosts: [String?] = [
            http ? string("HTTPProxy") : nil,
            https ? string("HTTPSProxy") : nil,
            socks ? string("SOCKSProxy") : nil,
        ]
        let host = hosts.compactMap { $0 }.first { !$0.isEmpty } ?? ""

        let ports: [Int?] = [
            http ? int("HTTPPort") : nil,
            https ? int("HTTPSPort") : nil,
            socks ? int("SOCKSPort") : nil,
        ]
        let port = ports.compactMap { $0 }.first ?? 0

        let username = string("HTTPProxyUsername")
            ?? string("HTTPSProxyUsername")
            ?? string("SOCKSProxyUsername")
            ?? ""

        return ProxySettings(
            enabled: anyEnabled,
            host: host,
            port: port,
            username: username,
            requiresAuth: anyEnabled && !username.isEmpty
        )
    }

    /// Parse the text output of `scutil --proxy` (`key : value` lines).
    public static func parseScutilProxy(_ output: String) -> ProxySettings {
        var values: [String: Any] = [:]
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            guard let index = text.firstIndex(of: ":"), index != text.startIndex else { continue }
            let key = text[text.startIndex..<index].trimmingCharacters(in: .whitespaces)
            let value = text[text.index(after: index)...].trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        return parseSystemProxyDictionary(values)
    }

    // MARK: - Effective proxy

    /// Effective proxy for a request: global `settings.proxyMode`, optionally
    /// overridden per source (`SourceProxyMode.follow` = app setting).
    public static func effectiveProxy(
        mode: ProxyMode,
        sourceOverride: SourceProxyMode?,
        systemProxy: ProxySettings,
        host: String,
        port: Int,
        username: String,
        requiresAuthOverride: Bool? = nil
    ) -> ProxySettings {
        let effectiveMode: ProxyMode
        switch sourceOverride {
        case nil, .follow:
            effectiveMode = mode
        case .system:
            effectiveMode = .system
        case .custom:
            effectiveMode = .custom
        case .off:
            effectiveMode = .off
        }
        switch effectiveMode {
        case .off:
            return ProxySettings(enabled: false)
        case .system:
            return systemProxy
        case .custom:
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            return ProxySettings(
                enabled: !trimmedHost.isEmpty && port > 0,
                host: trimmedHost,
                port: port,
                username: trimmedUser,
                requiresAuth: requiresAuthOverride ?? !trimmedUser.isEmpty
            )
        }
    }

    /// `URLSessionConfiguration` honouring `proxy` (direct when nil/unusable).
    ///
    /// The configuration is always a `copy()` of `base`, so callers sharing a
    /// template configuration never see it mutated in place.
    public static func sessionConfiguration(
        for proxy: ProxySettings,
        base: URLSessionConfiguration = .default,
        timeout: TimeInterval? = nil
    ) -> URLSessionConfiguration {
        let configuration = (base.copy() as? URLSessionConfiguration) ?? base
        if let timeout {
            configuration.timeoutIntervalForRequest = timeout
        }
        configuration.connectionProxyDictionary = proxyDictionary(for: proxy)
        return configuration
    }

    /// The `connectionProxyDictionary` for a resolved proxy, or `nil` when the
    /// system should decide.
    ///
    /// * usable proxy (enabled + host + port) → explicit HTTP/HTTPS dictionary
    ///   (with credentials when required);
    /// * otherwise → `[:]` (direct connection, ignores the system proxy).
    public static func proxyDictionary(for proxy: ProxySettings) -> [AnyHashable: Any] {
        guard let url = proxy.proxyURL, let host = url.host, let port = url.port else {
            return [:]
        }
        var dictionary: [AnyHashable: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": host,
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": host,
            "HTTPSPort": port,
            "SOCKSEnable": 0,
        ]
        if proxy.requiresAuth, !proxy.username.isEmpty {
            dictionary["ProxyUsername"] = proxy.username
            dictionary["ProxyPassword"] = proxy.password
        }
        return dictionary
    }

    /// The mode that actually applies to a source: the source override when
    /// set (`.follow` = app-wide mode), otherwise the app-wide mode.
    public static func effectiveMode(
        mode: ProxyMode,
        sourceOverride: SourceProxyMode?
    ) -> ProxyMode {
        switch sourceOverride {
        case nil, .follow:
            return mode
        case .system:
            return .system
        case .custom:
            return .custom
        case .off:
            return .off
        }
    }

    /// Build a configuration for a *source* using the store's settings and the
    /// cached system proxy.
    ///
    /// The three modes map to three distinct `connectionProxyDictionary`
    /// states so the system proxy stack is never flattened:
    /// * `.system` → `nil`: leave it to CFNetwork (system HTTP/HTTPS/SOCKS,
    ///   PAC and the bypass list keep working);
    /// * `.off` → `[:]`: explicit direct connection, ignoring the system proxy;
    /// * `.custom` → the manual host/port/auth dictionary (or `[:]` when the
    ///   manual values are incomplete).
    public static func sessionConfiguration(
        for sourceOverride: SourceProxyMode?,
        settings: SettingsStore,
        systemProxy: ProxySettings,
        base: URLSessionConfiguration = .default
    ) -> URLSessionConfiguration {
        let configuration = (base.copy() as? URLSessionConfiguration) ?? base
        let mode = effectiveMode(mode: settings.proxyMode, sourceOverride: sourceOverride)
        switch mode {
        case .system:
            // `nil` lets the URL loading system apply the macOS system proxy
            // (HTTP, HTTPS, SOCKS, PAC and the exception/bypass list).
            configuration.connectionProxyDictionary = nil
        case .off:
            // Explicit empty dictionary = direct connection, no system proxy.
            configuration.connectionProxyDictionary = [:]
        case .custom:
            let proxy = effectiveProxy(
                mode: .custom,
                sourceOverride: sourceOverride,
                systemProxy: systemProxy,
                host: settings.proxyHost,
                port: settings.proxyPort,
                username: settings.proxyUsername
            )
            configuration.connectionProxyDictionary = proxyDictionary(for: proxy)
        }
        return configuration
    }
}
