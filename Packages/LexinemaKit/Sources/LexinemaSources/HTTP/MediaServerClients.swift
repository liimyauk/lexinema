import Foundation
import LexinemaCore

/// Assembles the standard HTTP transport chain:
/// ```
/// ProxySettings (URLSessionHTTPTransport)
///   └─ StaleConnectionRetryHTTPClient
///        └─ LoggedHTTPTransport (lexinema.source.<type>)
/// ```
public struct MediaServerClients: Sendable {
    public let proxy: ProxySettings?
    public let proxyResolver: (@Sendable () -> ProxySettings?)?
    public let log: AppLog?
    public let connectTimeout: TimeInterval
    public let maxAttempts: Int
    public let userAgent: String

    public init(
        proxy: ProxySettings? = nil,
        proxyResolver: (@Sendable () -> ProxySettings?)? = nil,
        log: AppLog? = nil,
        connectTimeout: TimeInterval = 20,
        maxAttempts: Int = 3,
        userAgent: String = LexinemaHTTP.defaultUserAgent
    ) {
        self.proxy = proxy
        self.proxyResolver = proxyResolver
        self.log = log
        self.connectTimeout = connectTimeout
        self.maxAttempts = maxAttempts
        self.userAgent = userAgent
    }

    public func create(
        subsystem: String,
        prefix: String = "",
        transportFactory: (@Sendable () -> any HTTPTransport)? = nil,
        logged: Bool = true,
        proxyOverride: (@Sendable () -> ProxySettings?)? = nil,
        userAgentOverride: String? = nil
    ) -> any HTTPTransport {
        let timeout = connectTimeout
        let defaultProxy = proxy
        let resolver = proxyResolver
        let effectiveUA = userAgentOverride ?? userAgent
        let factory: @Sendable () -> any HTTPTransport = transportFactory ?? {
            let effective = proxyOverride?() ?? resolver?() ?? defaultProxy
            return URLSessionHTTPTransport(proxy: effective, timeout: timeout, userAgent: effectiveUA)
        }
        let retry = StaleConnectionRetryHTTPClient(
            transportFactory: factory,
            maxAttempts: maxAttempts
        )
        guard logged else { return retry }
        let logger = LoggedRequestLogger(subsystem: subsystem, prefix: prefix, log: log)
        return LoggedHTTPTransport(inner: retry, logger: logger)
    }
}
