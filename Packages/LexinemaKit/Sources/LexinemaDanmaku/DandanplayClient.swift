import Foundation
import LexinemaCore
import LexinemaSources

/// Error thrown when a dandanplay API request fails.
public struct DandanplayError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String = DandanplayClient.failedToLoadMessage) {
        self.message = message
    }

    public var description: String { message }
}

/// Dandanplay API v2 client (port of `lib/danmaku/dandanplay_client.dart`).
public final class DandanplayClient: Sendable {
    public static let defaultApiBase = "https://api.dandanplay.net"
    public static let subsystem = "lexinema.danmaku"
    public static let failedToLoadMessage = "Failed to load danmaku"

    public let apiBase: String
    private let transport: any HTTPTransport
    private let log: AppLog?

    public init(
        apiBase: String? = nil,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil
    ) {
        let trimmed = (apiBase ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self.apiBase = Self.defaultApiBase
        } else {
            self.apiBase = trimmed.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        }
        self.transport = transport ?? URLSessionHTTPTransport(timeout: 15)
        self.log = log
    }

    /// Matches a file name against `/api/v2/match` (`matchMode=fileNameOnly`).
    public func match(fileName: String) async throws -> [DanmakuMatch] {
        guard let url = URL(string: "\(apiBase)/api/v2/match"),
              let body = try? JSONSerialization.data(withJSONObject: [
                  "fileName": fileName,
                  "matchMode": "fileNameOnly",
              ]) else {
            logFailure()
            throw DandanplayError()
        }

        let response: HTTPResponse
        do {
            response = try await transport.post(
                url,
                headers: ["Content-Type": "application/json"],
                body: body
            )
        } catch {
            logFailure()
            throw DandanplayError()
        }

        guard response.statusCode == 200 else {
            logFailure()
            throw DandanplayError()
        }

        guard let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let matches = obj["matches"] as? [[String: Any]] else {
            return []
        }

        return matches.compactMap { row in
            guard let episodeId = (row["episodeId"] as? NSNumber)?.intValue, episodeId != 0 else {
                return nil
            }
            let animeTitle = (row["animeTitle"] as? String) ?? ""
            let episodeTitle = (row["episodeTitle"] as? String) ?? ""
            return DanmakuMatch(episodeId: episodeId, animeTitle: animeTitle, episodeTitle: episodeTitle)
        }
    }

    /// Fetches danmaku comments for `episodeId`, sorted by appearance time.
    /// `chConvert`: `0` = original, `1` = simplified, `2` = traditional.
    public func comments(episodeId: Int, chConvert: Int = 0) async throws -> [DanmakuComment] {
        var components = URLComponents(string: "\(apiBase)/api/v2/comment/\(episodeId)")
        components?.queryItems = [
            URLQueryItem(name: "withRelated", value: "true"),
            URLQueryItem(name: "chConvert", value: "\(chConvert)"),
        ]
        guard let url = components?.url else {
            logFailure()
            throw DandanplayError()
        }

        let response: HTTPResponse
        do {
            response = try await transport.get(url)
        } catch {
            logFailure()
            throw DandanplayError()
        }

        guard response.statusCode == 200 else {
            logFailure()
            throw DandanplayError()
        }

        guard let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let list = obj["comments"] as? [[String: Any]] else {
            return []
        }

        var out: [DanmakuComment] = []
        out.reserveCapacity(list.count)
        for row in list {
            let p = (row["p"] as? String) ?? ""
            let text = (row["m"] as? String) ?? ""
            guard !p.isEmpty, !text.isEmpty else { continue }
            out.append(DanmakuComment.fromDandanplay(p: p, text: text))
        }
        out.sort { $0.timeMs < $1.timeMs }
        return out
    }

    private func logFailure() {
        if let log {
            log.warn(Self.subsystem, Self.failedToLoadMessage)
        } else {
            AppLog.w(Self.subsystem, Self.failedToLoadMessage)
        }
    }
}
