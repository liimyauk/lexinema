import Foundation
import LexinemaCore

/// Transport-agnostic HTTP request value type.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval?

    public init(
        method: String = "GET",
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval? = nil
    ) {
        self.method = method.uppercased()
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    public func toURLRequest() -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        req.httpBody = body
        if let timeout {
            req.timeoutInterval = timeout
        }
        return req
    }
}

/// Transport-agnostic HTTP response value type.
public struct HTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    /// Header names normalized to lowercase for consistent lookup.
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        var normalized: [String: String] = [:]
        normalized.reserveCapacity(headers.count)
        for (k, v) in headers {
            normalized[k.lowercased()] = v
        }
        self.headers = normalized
        self.body = body
    }

    public var bodyString: String {
        String(data: body, encoding: .utf8) ?? ""
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public static func from(data: Data, response: URLResponse) -> HTTPResponse {
        guard let http = response as? HTTPURLResponse else {
            return HTTPResponse(statusCode: 0, headers: [:], body: data)
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers["\(k)".lowercased()] = "\(v)"
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}

/// Injectable HTTP transport protocol so all sources & services are testable offline.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public extension HTTPTransport {
    func get(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> HTTPResponse {
        try await send(HTTPRequest(method: "GET", url: url, headers: headers, timeout: timeout))
    }

    func head(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> HTTPResponse {
        try await send(HTTPRequest(method: "HEAD", url: url, headers: headers, timeout: timeout))
    }

    func post(_ url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval? = nil) async throws -> HTTPResponse {
        try await send(HTTPRequest(method: "POST", url: url, headers: headers, body: body, timeout: timeout))
    }

    func delete(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> HTTPResponse {
        try await send(HTTPRequest(method: "DELETE", url: url, headers: headers, timeout: timeout))
    }
}

/// Production `HTTPTransport` backed by `URLSession` and optional `ProxySettings`.
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let ownsSession: Bool
    public let userAgent: String

    public init(session: URLSession, userAgent: String = LexinemaHTTP.defaultUserAgent) {
        self.session = session
        self.ownsSession = false
        self.userAgent = userAgent
    }

    public init(configuration: URLSessionConfiguration, userAgent: String = LexinemaHTTP.defaultUserAgent) {
        self.session = URLSession(configuration: configuration)
        self.ownsSession = true
        self.userAgent = userAgent
    }

    public convenience init(
        proxy: ProxySettings? = nil,
        timeout: TimeInterval = 20,
        userAgent: String = LexinemaHTTP.defaultUserAgent
    ) {
        let base = URLSessionConfiguration.default
        let config: URLSessionConfiguration
        if let proxy {
            config = ProxyService.sessionConfiguration(for: proxy, base: base, timeout: timeout)
        } else {
            config = (base.copy() as? URLSessionConfiguration) ?? base
            config.timeoutIntervalForRequest = timeout
        }
        self.init(configuration: config, userAgent: userAgent)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = request.toURLRequest()
        let hasExplicitUserAgent = request.headers.keys.contains { $0.lowercased() == "user-agent" }
        if !hasExplicitUserAgent && !userAgent.isEmpty {
            urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        let (data, response) = try await session.data(for: urlRequest)
        return HTTPResponse.from(data: data, response: response)
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }
}

/// Logging decorator using `LexinemaCore.LoggedRequestLogger`.
public struct LoggedHTTPTransport: HTTPTransport, Sendable {
    public let inner: any HTTPTransport
    public let logger: LoggedRequestLogger

    public init(inner: any HTTPTransport, logger: LoggedRequestLogger) {
        self.inner = inner
        self.logger = logger
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let started = Date()
        do {
            let response = try await inner.send(request)
            logger.logResponse(
                method: request.method,
                url: request.url,
                statusCode: response.statusCode,
                startedAt: started
            )
            return response
        } catch {
            logger.logFailure(
                method: request.method,
                url: request.url,
                error: error,
                startedAt: started
            )
            throw error
        }
    }
}
