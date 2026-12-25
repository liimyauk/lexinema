import Foundation

/// Log redaction — port of `services/logging/log_redactor.dart`.
///
/// The log file is an acceptance artefact (the diff harness reads it), so it
/// must neither miss lines nor leak credentials. The original masks HTTP
/// headers, query strings and form fields.
public struct LogRedactor: Sendable {
    public let mask: String

    public init(mask: String = "***") {
        self.mask = mask
    }

    /// Sensitive field names (case-insensitive), non-capturing so group numbers
    /// of the enclosing patterns stay stable.
    public static let sensitiveFieldPattern =
        "(?:password|passwd|pwd|secret|token|api[_-]?key|apikey|credential|session)"

    private static let sensitiveFieldRegex = try! NSRegularExpression(
        pattern: sensitiveFieldPattern,
        options: [.caseInsensitive]
    )

    /// `Authorization` / `Cookie` style headers: keep the header name, mask the
    /// whole rest of the line.
    private static let authHeaderRegex = try! NSRegularExpression(
        pattern: #"\b(authorization|proxy-authorization|cookie|set-cookie)\b\s*[:=]\s*[^\n]+"#,
        options: [.caseInsensitive]
    )

    /// `key=value` / `"key": "value"` / `key: value` (quotes around the key kept).
    private static let kvRegex = try! NSRegularExpression(
        pattern: "([\"']?[A-Za-z0-9_.-]*"
            + sensitiveFieldPattern
            + "[\"']?[A-Za-z0-9_.-]*)"
            + #"(\s*[:=]\s*)"#
            + #"("[^"]*"|'[^']*'|[^\s,;&]+)"#,
        options: [.caseInsensitive]
    )

    /// `?a=1&token=xxx` style query parameters.
    private static let queryParamRegex = try! NSRegularExpression(
        pattern: "([?&][A-Za-z0-9_.-]*" + sensitiveFieldPattern + "[A-Za-z0-9_.-]*=[^&\\s]*)",
        options: [.caseInsensitive]
    )

    /// Mask one log message.
    public func redact(_ message: String) -> String {
        if message.isEmpty { return message }
        var out = message
        out = replace(LogRedactor.authHeaderRegex, in: out) { groups in
            "\(groups[1]): \(mask)"
        }
        out = replace(LogRedactor.kvRegex, in: out) { groups in
            "\(groups[1])\(groups[2])\(mask)"
        }
        out = replace(LogRedactor.queryParamRegex, in: out) { groups in
            let first = groups[1].split(separator: "=", maxSplits: 1).first.map(String.init) ?? groups[1]
            return "\(first)=\(mask)"
        }
        return out
    }

    /// Mask HTTP header values (names kept for contract comparison).
    public func redactHeaders(_ headers: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        out.reserveCapacity(headers.count)
        for (key, value) in headers {
            if LogRedactor.matchesSensitive(key) {
                out[key] = mask
            } else {
                out[key] = redact(value)
            }
        }
        return out
    }

    /// Mask sensitive query parameters and the user info of a URI.
    ///
    /// The query is rebuilt as an already-encoded string (not re-encoded via
    /// `URLComponents`), so the mask stays readable (`***`, not `%2A%2A%2A`) and
    /// matches the contract strings.
    public func redactURI(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let hasQuery = !(components.percentEncodedQuery ?? "").isEmpty
        let userInfo = components.percentEncodedUser ?? ""
        if !hasQuery && userInfo.isEmpty { return url }
        if !userInfo.isEmpty {
            // Mask the whole `user:password` pair (dropping the trailing `:password`),
            // like Dart's `uri.replace(userInfo: '***')`, which yields `http://***@host/...`.
            components.percentEncodedUser = mask
            components.percentEncodedPassword = nil
        }
        if hasQuery, let query = components.percentEncodedQuery {
            let masked = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
                guard let index = pair.firstIndex(of: "=") else { return String(pair) }
                let rawKey = String(pair[pair.startIndex..<index])
                let value = String(pair[pair.index(after: index)...])
                let key = rawKey.removingPercentEncoding ?? rawKey
                return LogRedactor.matchesSensitive(key) ? "\(key)=\(mask)" : "\(rawKey)=\(value)"
            }.joined(separator: "&")
            components.percentEncodedQuery = masked
        }
        return components.url ?? url
    }

    /// Whether the text contains a sensitive field name.
    public static func matchesSensitive(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return sensitiveFieldRegex.firstMatch(in: text, options: [], range: range) != nil
    }

    // MARK: - Internal regex plumbing

    private func replace(
        _ regex: NSRegularExpression,
        in text: String,
        _ transform: ([String]) -> String
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            var groups: [String] = []
            for i in 0..<match.numberOfRanges {
                let r = match.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }
}
