import Foundation

/// Logged HTTP helper — port of `services/logging/logged_http_client.dart`.
///
/// Every media-server request leaves one line on `lexinema.source.<type>`:
/// success at INFO, failures (HTTP 4xx/5xx or a network error) at WARN, with
/// the same shape:
/// ```
/// INFO  [lexinema.source.jellyfin] source=1 GET Users/1/Views 200 (12 ms)
/// WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName 401 (1019 ms)
/// ```
public struct LoggedRequestLogger: Sendable {
    public let subsystem: String
    /// Line prefix; media sources pass `source=<id> `.
    public let prefix: String
    private let log: AppLog?
    private let redactor: LogRedactor
    private let clock: @Sendable () -> Date

    public init(
        subsystem: String = "lexinema.net",
        prefix: String = "",
        log: AppLog? = nil,
        redactor: LogRedactor? = nil,
        clock: (@Sendable () -> Date)? = nil
    ) {
        self.subsystem = subsystem
        self.prefix = prefix
        self.log = log
        self.redactor = redactor ?? LogRedactor()
        self.clock = clock ?? { Date() }
    }

    /// `POST Users/AuthenticateByName?x=1` (redacted).
    public func describe(method: String, url: URL) -> String {
        let uri = redactor.redactURI(url)
        var path = uri.path
        if path.hasPrefix("/") { path.removeFirst() }
        let pathText = path.isEmpty ? "/" : path
        let query = uri.query ?? ""
        let queryText = query.isEmpty ? "" : "?\(query)"
        return "\(method.uppercased()) \(pathText)\(queryText)"
    }

    /// Log a finished request. 4xx/5xx are WARN (the original treats them as
    /// failures), 2xx/3xx INFO; the status and elapsed time are always kept.
    public func logResponse(method: String, url: URL, statusCode: Int, startedAt: Date) {
        guard let log = resolvedLog else { return }
        let target = describe(method: method, url: url)
        let elapsed = elapsedSince(startedAt)
        let line = "\(prefix)\(target) \(statusCode) (\(elapsed) ms)"
        if statusCode >= 400 {
            log.warn(subsystem, line)
        } else {
            log.info(subsystem, line)
        }
    }

    /// Log a request that threw.
    public func logFailure(method: String, url: URL, error: Error, startedAt: Date) {
        guard let log = resolvedLog else { return }
        let target = describe(method: method, url: url)
        let elapsed = elapsedSince(startedAt)
        log.warn(subsystem, "\(prefix)\(target) failed (\(elapsed) ms) error=\(error)")
    }

    /// Elapsed milliseconds since `startedAt`.
    public func elapsedSince(_ startedAt: Date) -> Int {
        Int((clock().timeIntervalSince(startedAt) * 1000).rounded())
    }

    /// The explicit log, or the process-wide instance, or nil (drop the line).
    private var resolvedLog: AppLog? {
        if let log { return log }
        return AppLog.shared.instance
    }
}

extension AppLog {
    /// Whether a real log instance is installed (so callers can skip work).
    public static var isActive: Bool { shared.instance != nil }
}

/// Structured JSON snippet for the log (already redacted).
public func redactedJson(_ value: Any, redactor: LogRedactor? = nil) -> String {
    let text: String
    if let string = value as? String {
        text = string
    } else if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let encoded = String(data: data, encoding: .utf8) {
        text = encoded
    } else {
        text = "\(value)"
    }
    return (redactor ?? LogRedactor()).redact(text)
}

/// Small logging facade around `URLSession` for the Swift network layer.
///
/// Mirrors `LoggedHttpClient.send(_:)`: the log line is written once the
/// response arrives (or the request throws), never per streamed chunk.
public struct LoggedURLSession: Sendable {
    public let session: URLSession
    public let logger: LoggedRequestLogger

    public init(session: URLSession = .shared, logger: LoggedRequestLogger = LoggedRequestLogger()) {
        self.session = session
        self.logger = logger
    }

    /// Perform `request`, logging one line on completion or failure.
    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let started = Date()
        let method = request.httpMethod ?? "GET"
        let url = request.url ?? URL(string: "about:blank")!
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            logger.logResponse(method: method, url: url, statusCode: status, startedAt: started)
            return (data, response)
        } catch {
            logger.logFailure(method: method, url: url, error: error, startedAt: started)
            throw error
        }
    }
}
