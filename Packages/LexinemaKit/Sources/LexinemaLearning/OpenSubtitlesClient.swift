import Foundation
import LexinemaSources

/// One subtitle search result from OpenSubtitles.com REST API v1.
public struct OsSubtitleHit: Sendable, Equatable, Hashable {
    public let fileId: Int
    public let release: String
    public let language: String
    public let downloadCount: Int
    public let url: String

    public init(fileId: Int, release: String, language: String, downloadCount: Int, url: String) {
        self.fileId = fileId
        self.release = release
        self.language = language
        self.downloadCount = downloadCount
        self.url = url
    }
}

/// Error thrown by `OpenSubtitlesClient`.
public struct OpenSubtitlesError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// OpenSubtitles.com REST API v1 client (port of `lib/subtitles/opensubtitles.dart`).
public actor OpenSubtitlesClient {
    public static let apiBase = "https://api.opensubtitles.com/api/v1"

    public let apiKey: String
    public let username: String
    public let password: String
    private let transport: any HTTPTransport
    private var token: String?

    public init(
        apiKey: String,
        username: String = "",
        password: String = "",
        transport: (any HTTPTransport)? = nil
    ) {
        self.apiKey = apiKey
        self.username = username
        self.password = password
        self.transport = transport ?? URLSessionHTTPTransport(timeout: 20)
    }

    public var isAuthenticated: Bool { token != nil }

    private var headers: [String: String] {
        var out: [String: String] = [
            "ApiKey": apiKey,
            "User-Agent": "Lexinema/1.0.0",
            "Content-Type": "application/json",
        ]
        if let token {
            out["Authorization"] = "Bearer \(token)"
        }
        return out
    }

    public func login() async -> Bool {
        guard !username.isEmpty, !password.isEmpty,
              let url = URL(string: "\(Self.apiBase)/login"),
              let body = try? JSONSerialization.data(withJSONObject: [
                  "username": username,
                  "password": password,
              ]) else {
            return false
        }
        do {
            let response = try await transport.post(url, headers: headers, body: body)
            guard response.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                  let tok = obj["token"] as? String, !tok.isEmpty else {
                return false
            }
            token = tok
            return true
        } catch {
            return false
        }
    }

    public func search(
        hash: String,
        fileSize: Int,
        fileName: String? = nil,
        languages: String = "zh-CN,en"
    ) async -> [OsSubtitleHit] {
        _ = fileSize
        var components = URLComponents(string: "\(Self.apiBase)/subtitles")
        var items = [
            URLQueryItem(name: "moviehash", value: hash),
            URLQueryItem(name: "languages", value: languages),
        ]
        if let fileName {
            items.append(URLQueryItem(name: "query", value: fileName))
        }
        components?.queryItems = items
        guard let url = components?.url else { return [] }

        do {
            let response = try await transport.get(url, headers: headers)
            guard response.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                  let data = obj["data"] as? [[String: Any]] else {
                return []
            }
            return data.map { row in
                let attrs = (row["attributes"] as? [String: Any]) ?? [:]
                let files = (attrs["files"] as? [[String: Any]]) ?? []
                let fileId = (files.first?["file_id"] as? NSNumber)?.intValue ?? 0
                let release = (attrs["release"] as? String) ?? ""
                let language = (attrs["language"] as? String) ?? ""
                let downloadCount = (attrs["download_count"] as? NSNumber)?.intValue ?? 0
                let url = (attrs["url"] as? String) ?? ""
                return OsSubtitleHit(
                    fileId: fileId,
                    release: release,
                    language: language,
                    downloadCount: downloadCount,
                    url: url
                )
            }
        } catch {
            return []
        }
    }

    public func downloadSubtitle(fileId: Int) async throws -> String {
        guard let url = URL(string: "\(Self.apiBase)/download"),
              let body = try? JSONSerialization.data(withJSONObject: ["file_id": fileId]) else {
            throw OpenSubtitlesError("Invalid download request")
        }
        let response = try await transport.post(url, headers: headers, body: body)
        guard response.statusCode == 200 else {
            throw OpenSubtitlesError("下载字幕失败 HTTP \(response.statusCode)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw OpenSubtitlesError("Invalid download response JSON")
        }
        return (obj["link"] as? String) ?? ""
    }
}

/// Computes the OpenSubtitles 64-bit moviehash (file size + sum of 64-bit little-endian
/// chunks from the first 64 KiB and last 64 KiB, modulo 2^64).
public func movieHash(filePath: String) throws -> String {
    let chunkSize = 65_536
    let url = URL(fileURLWithPath: filePath)
    let attrs = try FileManager.default.attributesOfItem(atPath: filePath)
    let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    var hash: UInt64 = size
    let head = try handle.read(upToCount: chunkSize) ?? Data()
    hash = hashChunk(hash, head)

    let tailOffset: UInt64 = size < UInt64(chunkSize) ? 0 : size - UInt64(chunkSize)
    try handle.seek(toOffset: tailOffset)
    let tail = try handle.read(upToCount: chunkSize) ?? Data()
    hash = hashChunk(hash, tail)

    return String(format: "%016llx", hash)
}

private func hashChunk(_ initial: UInt64, _ data: Data) -> UInt64 {
    var hash = initial
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        let count = raw.count
        var offset = 0
        while offset + 8 <= count {
            let value = base.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            hash = hash &+ UInt64(littleEndian: value)
            offset += 8
        }
    }
    return hash
}
