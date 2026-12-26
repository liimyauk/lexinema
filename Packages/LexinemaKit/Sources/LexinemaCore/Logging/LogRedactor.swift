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
        guard Self.mayContainSensitiveAssignment(message) else { return message }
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
        guard containsSensitiveHint(text) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return sensitiveFieldRegex.firstMatch(in: text, options: [], range: range) != nil
    }

    // MARK: - Fast ASCII pre-checks

    private static let sensitiveStems: [[UInt8]] = [
        Array("pass".utf8),
        Array("pwd".utf8),
        Array("secr".utf8),
        Array("toke".utf8),
        Array("api".utf8),
        Array("cred".utf8),
        Array("sess".utf8),
        Array("auth".utf8),
        Array("cook".utf8),
    ]

    /// True only when the message contains `:` or `=` AND at least one ASCII
    /// stem matching `authHeaderRegex` / `kvRegex` / `queryParamRegex`.
    private static func mayContainSensitiveAssignment(_ text: String) -> Bool {
        var hasDelimiter = false
        for byte in text.utf8 {
            if byte == 0x3A /* ':' */ || byte == 0x3D /* '=' */ {
                hasDelimiter = true
                break
            }
        }
        guard hasDelimiter else { return false }
        return containsSensitiveHint(text)
    }

    /// Case-insensitive ASCII byte scan for any sensitive stem before invoking regexes.
    private static func containsSensitiveHint(_ text: String) -> Bool {
        return text.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            containsSensitiveHint(bytes: buf.baseAddress, count: buf.count)
        } ?? {
            let bytes = Array(text.utf8)
            return bytes.withUnsafeBufferPointer { buf in
                containsSensitiveHint(bytes: buf.baseAddress, count: buf.count)
            }
        }()
    }

    private static func containsSensitiveHint(bytes: UnsafePointer<UInt8>?, count: Int) -> Bool {
        guard let bytes, count >= 3 else { return false }
        for i in 0..<count {
            let c = asciiLower(bytes[i])
            // Quick dispatch on first character of each stem.
            switch c {
            case 0x70 /* p */:
                if matchStem(bytes, count: count, at: i, stem: sensitiveStems[0])
                    || matchStem(bytes, count: count, at: i, stem: sensitiveStems[1]) {
                    return true
                }
            case 0x73 /* s */:
                if matchStem(bytes, count: count, at: i, stem: sensitiveStems[2])
                    || matchStem(bytes, count: count, at: i, stem: sensitiveStems[6]) {
                    return true
                }
            case 0x74 /* t */:
                if matchStem(bytes, count: count, at: i, stem: sensitiveStems[3]) {
                    return true
                }
            case 0x61 /* a */:
                if matchStem(bytes, count: count, at: i, stem: sensitiveStems[4])
                    || matchStem(bytes, count: count, at: i, stem: sensitiveStems[7]) {
                    return true
                }
            case 0x63 /* c */:
                if matchStem(bytes, count: count, at: i, stem: sensitiveStems[5])
                    || matchStem(bytes, count: count, at: i, stem: sensitiveStems[8]) {
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 32) : byte
    }

    @inline(__always)
    private static func matchStem(_ bytes: UnsafePointer<UInt8>, count: Int, at index: Int, stem: [UInt8]) -> Bool {
        let len = stem.count
        if index + len > count { return false }
        for j in 1..<len where asciiLower(bytes[index + j]) != stem[j] {
            return false
        }
        return true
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
