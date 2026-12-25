import Foundation

/// Network-layer error types and messages — port of
/// `services/network_exception.dart`.
///
/// The original normalises "can't reach the source" failures into one message
/// shown in the UI: `Could not reach the source. Check the address and your network.`

/// Source unreachable (wrong address / network down / service not running).
public struct SourceUnreachableError: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
    public let detail: String
    public let uri: String?

    /// The original message, verbatim.
    public static let message = "Could not reach the source. Check the address and your network."

    public init(detail: String, uri: String? = nil) {
        self.detail = detail
        self.uri = uri
    }

    public var errorDescription: String? { Self.message }
    public var description: String { "\(Self.message) (\(detail))" }
}

/// Session establishment failure (login / handshake / protocol negotiation).
public struct SessionEstablishError: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
    public let target: String
    public let detail: String?

    public init(target: String, detail: String? = nil) {
        self.target = target
        self.detail = detail
    }

    /// The original message prefix (`Failed to establish session with `).
    public var description: String {
        "\(failedToEstablishSession)\(target)\(detail.map { ": \($0)" } ?? "")"
    }

    public var errorDescription: String? { description }
}

/// The original `Failed to establish session with ` prefix — thrown by
/// smb/ftp sources during the session phase.
public let failedToEstablishSession = "Failed to establish session with "

/// Fragments that identify a stale connection (case-insensitive).
///
/// Deliberately limited to "the peer closed the connection" cases — DNS /
/// timeout / certificate errors are NOT retried (they would only delay the
/// failure feedback).
public let staleConnectionFragments: [String] = [
    "connection closed before full header was received",
    "connection closed",
    "connection reset by peer",
    "broken pipe",
    "software caused connection abort",
    "connection abort",
    "connection terminated",
    "connection was closed",
    "socket has been closed",
    "connection pool is empty",
]

/// Whether the error text is a stale-connection error.
public func isStaleConnectionError(_ error: Error) -> Bool {
    isStaleConnectionError(text: "\(error)")
}

/// Text-level overload (the Dart side inspects `toString()`).
public func isStaleConnectionError(text: String) -> Bool {
    let lower = text.lowercased()
    return staleConnectionFragments.contains { lower.contains($0) }
}

/// Categorised network failure used across sources.
public enum NetworkErrorCategory: String, Sendable, CaseIterable {
    case unreachable
    case unauthorized
    case notFound
    case timeout
    case staleConnection
    case certificate
    case proxy
    case cancelled
    case unknown

    /// Localised message for the UI; `unreachable` uses the original sentence.
    public var message: String {
        switch self {
        case .unreachable, .timeout, .staleConnection, .proxy, .unknown, .cancelled:
            return SourceUnreachableError.message
        case .unauthorized:
            return S.currentLanguage == .simplifiedChinese
                ? "未授权：请检查账号或密码。"
                : "Not authorised. Check the account or password."
        case .notFound:
            return S.currentLanguage == .simplifiedChinese
                ? "未找到该内容。"
                : "The requested item was not found."
        case .certificate:
            return S.currentLanguage == .simplifiedChinese
                ? "证书校验失败。"
                : "Certificate verification failed."
        }
    }
}

/// Classify an arbitrary error into the shared network error vocabulary.
public func classifyNetworkError(_ error: Error) -> NetworkErrorCategory {
    if let unreachable = error as? SourceUnreachableError { return .unreachable }
    if let urlError = error as? URLError {
        switch urlError.code {
        case .timedOut: return .timeout
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet,
             .dnsLookupFailed, .secureConnectionFailed, .cannotLoadFromNetwork:
            return isStaleConnectionError(error) ? .staleConnection : .unreachable
        case .cancelled: return .cancelled
        case .userAuthenticationRequired, .userCancelledAuthentication: return .unauthorized
        case .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: return .certificate
        case .badURL, .unsupportedURL: return .unreachable
        default: return .unknown
        }
    }
    if isStaleConnectionError(error) { return .staleConnection }
    return .unknown
}

/// Human readable message for a network error (localised for non-original
/// categories; `unreachable` keeps the verbatim original sentence).
public func localizedNetworkErrorMessage(_ error: Error) -> String {
    classifyNetworkError(error).message
}
