import CryptoKit
import Foundation
import LexinemaSources

/// Local poster/backdrop image store persisted under `<supportDir>/metadata/posters/`
/// (port of `lib/scraper/poster_store.dart`).
public final class PosterStore: @unchecked Sendable {
    public static let dirName = "metadata/posters"
    private static let maxKnownExisting = 2048

    public let supportDirectory: URL
    private let transport: any HTTPTransport
    private let lock = NSLock()
    private var tmpSeq: Int = 0
    private var knownExisting: Set<String> = []

    public init(supportDirectory: URL, transport: (any HTTPTransport)? = nil) {
        self.supportDirectory = supportDirectory
        self.transport = transport ?? URLSessionHTTPTransport(timeout: 20)
    }

    public var directory: URL {
        supportDirectory.appendingPathComponent(Self.dirName, isDirectory: true)
    }

    public func clearResolveCache() {
        lock.withLock {
            knownExisting.removeAll()
        }
    }

    /// Downloads `url` and writes it atomically; returns relative `poster_ref`
    /// (`metadata/posters/<md5><ext>`). Reuses existing files without re-downloading.
    public func save(urlString: String) async -> String? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let fileName = Self.fileName(for: urlString)
        let targetURL = directory.appendingPathComponent(fileName)
        let relativeRef = "\(Self.dirName)/\(fileName)"

        if FileManager.default.fileExists(atPath: targetURL.path) {
            rememberExisting(targetURL.path)
            return relativeRef
        }

        let seq: Int = lock.withLock {
            tmpSeq += 1
            return tmpSeq
        }
        let tmpURL = directory.appendingPathComponent(
            "\(fileName).\(Int64(Date().timeIntervalSince1970 * 1_000_000)).\(seq).tmp"
        )

        do {
            let response = try await transport.get(url, timeout: 20)
            guard response.statusCode == 200, !response.body.isEmpty else {
                return nil
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try response.body.write(to: tmpURL, options: [.atomic])
            if FileManager.default.fileExists(atPath: targetURL.path) {
                try? FileManager.default.removeItem(at: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: targetURL)
            }
            rememberExisting(targetURL.path)
            return relativeRef
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return nil
        }
    }

    /// Resolves a stored relative (or absolute) `poster_ref` to a local file URL if present.
    public func resolve(_ posterRef: String?) -> URL? {
        guard let posterRef, !posterRef.isEmpty else { return nil }
        let fileURL: URL
        if posterRef.hasPrefix("/") {
            fileURL = URL(fileURLWithPath: posterRef)
        } else {
            fileURL = supportDirectory.appendingPathComponent(posterRef)
        }
        let cached = lock.withLock { knownExisting.contains(fileURL.path) }
        if cached { return fileURL }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            rememberExisting(fileURL.path)
            return fileURL
        }
        return nil
    }

    private func rememberExisting(_ path: String) {
        lock.withLock {
            if knownExisting.count >= Self.maxKnownExisting {
                knownExisting.removeAll()
            }
            knownExisting.insert(path)
        }
    }

    /// Stable MD5 hash filename matching Dart's `md5.convert(utf8.encode(url))`.
    public static func fileName(for urlString: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(urlString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex)\(fileExtension(of: urlString))"
    }

    private static func fileExtension(of urlString: String) -> String {
        let path = (URL(string: urlString)?.path ?? urlString).lowercased()
        for ext in [".jpg", ".jpeg", ".png", ".webp"] where path.hasSuffix(ext) {
            return ext
        }
        return ".jpg"
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
