import AppKit
import CoreGraphics
import Foundation
import ImageIO
import LexinemaDatabase
import LexinemaScraper
import SwiftUI

// MARK: - ImageLoaderCache

/// Shared memory cache, disk cache bridge (`ImageCacheService` + `PosterStore`),
/// in-flight request deduplicator, and ImageIO thumbnail downsampler.
@MainActor
public final class ImageLoaderCache {
    public static let shared = ImageLoaderCache()

    public static let defaultCountLimit = 500
    public static let defaultTotalCostLimit = 220 * 1024 * 1024
    public static let defaultMaxPixelSize: CGFloat = 1200

    private let memoryCache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private let session: URLSession

    public init(
        countLimit: Int = ImageLoaderCache.defaultCountLimit,
        totalCostLimit: Int = ImageLoaderCache.defaultTotalCostLimit,
        session: URLSession? = nil
    ) {
        memoryCache.countLimit = countLimit
        memoryCache.totalCostLimit = totalCostLimit
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 20
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config)
        }
    }

    public func clearMemory() {
        memoryCache.removeAllObjects()
    }

    public func peek(url: String, maxPixelSize: CGFloat = defaultMaxPixelSize) -> NSImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        return memoryCache.object(forKey: key as NSString)
    }

    /// Load an image via: memory NSCache -> local file / PosterStore -> ImageCacheService -> URLSession.
    public func load(
        url: String,
        headers: [String: String] = [:],
        maxPixelSize: CGFloat = defaultMaxPixelSize,
        imageCache: ImageCacheService? = nil,
        posterStore: PosterStore? = nil
    ) async -> NSImage? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = cacheKey(url: trimmed, maxPixelSize: maxPixelSize)
        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }

        if let existing = inFlight[key] {
            guard let cg = await existing.value else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }

        let session = self.session
        let task = Task<CGImage?, Never> { @MainActor [weak self] in
            // Execute all disk I/O, network download, and ImageIO downsampling off the main actor.
            let cg = await Task.detached(priority: .userInitiated) {
                await Self.fetchAndDownsampleCG(
                    url: trimmed,
                    headers: headers,
                    maxPixelSize: maxPixelSize,
                    imageCache: imageCache,
                    posterStore: posterStore,
                    session: session
                )
            }.value
            guard let self, let cg else { return nil }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            let cost = Self.estimatedCost(image)
            self.memoryCache.setObject(image, forKey: key as NSString, cost: cost)
            return cg
        }
        inFlight[key] = task
        let cgResult = await task.value
        inFlight.removeValue(forKey: key)
        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }
        guard let cgResult else { return nil }
        return NSImage(cgImage: cgResult, size: NSSize(width: cgResult.width, height: cgResult.height))
    }

    private nonisolated static func fetchAndDownsampleCG(
        url: String,
        headers: [String: String],
        maxPixelSize: CGFloat,
        imageCache: ImageCacheService?,
        posterStore: PosterStore?,
        session: URLSession
    ) async -> CGImage? {
        // 1. Local file path or file:// URL
        if url.hasPrefix("file://"), let fileURL = URL(string: url) {
            return Self.downsampleCG(url: fileURL, maxPixelSize: maxPixelSize)
        }
        if url.hasPrefix("/") {
            let fileURL = URL(fileURLWithPath: url)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                return Self.downsampleCG(url: fileURL, maxPixelSize: maxPixelSize)
            }
            return nil
        }

        // 2. Relative PosterStore reference
        if !url.hasPrefix("http://"), !url.hasPrefix("https://"),
           let posterStore, let resolved = posterStore.resolve(url) {
            return Self.downsampleCG(url: resolved, maxPixelSize: maxPixelSize)
        }

        guard let remoteURL = URL(string: url),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        // 3. Disk cache hit via ImageCacheService
        if let imageCache, let cachedURL = try? imageCache.get(url) {
            if let decoded = Self.downsampleCG(url: cachedURL, maxPixelSize: maxPixelSize) {
                return decoded
            }
        }

        // 4. Network download (with single retry on 429 / 5xx)
        let data = await Self.downloadWithRetry(url: remoteURL, headers: headers, session: session)
        guard let data, !data.isEmpty else { return nil }

        if let imageCache {
            _ = try? imageCache.put(data, key: url, url: url)
        }
        return Self.downsampleCG(data: data, maxPixelSize: maxPixelSize)
    }

    private nonisolated static func downloadWithRetry(
        url: URL,
        headers: [String: String],
        session: URLSession
    ) async -> Data? {
        for attempt in 1...2 {
            if Task.isCancelled { return nil }
            var request = URLRequest(url: url)
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 200 && !data.isEmpty {
                        return data
                    }
                    let retryable = (http.statusCode == 429 || http.statusCode >= 500)
                    if !retryable || attempt == 2 {
                        return nil
                    }
                } else if !data.isEmpty {
                    return data
                }
            } catch {
                if Task.isCancelled || attempt == 2 { return nil }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return nil
    }

    private func cacheKey(url: String, maxPixelSize: CGFloat) -> String {
        "\(Int(maxPixelSize.rounded()))|\(url)"
    }

    /// ImageIO downsampler preventing 4K backdrops/posters from inflating RAM.
    public nonisolated static func downsample(data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard let cg = downsampleCG(data: data, maxPixelSize: maxPixelSize) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// ImageIO file-backed downsampler.
    public nonisolated static func downsample(url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let cg = downsampleCG(url: url, maxPixelSize: maxPixelSize) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    public nonisolated static func downsampleCG(data: Data, maxPixelSize: CGFloat) -> CGImage? {
        let cfData = data as CFData
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(cfData, sourceOptions as CFDictionary) else {
            return nil
        }
        return makeThumbnailCG(source: source, maxPixelSize: maxPixelSize)
    }

    public nonisolated static func downsampleCG(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        return makeThumbnailCG(source: source, maxPixelSize: maxPixelSize)
    }

    private nonisolated static func makeThumbnailCG(source: CGImageSource, maxPixelSize: CGFloat) -> CGImage? {
        let capped = max(64, min(maxPixelSize, 4096))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(capped.rounded()),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func estimatedCost(_ image: NSImage) -> Int {
        let w = Int(image.size.width)
        let h = Int(image.size.height)
        return max(1, w * h * 4)
    }
}

// MARK: - CachedRemoteImage View

public struct CachedRemoteImage: View {
    @Environment(\.lexTheme) private var theme

    public let url: String?
    public let fallbackURL: String?
    public let headers: [String: String]
    public let contentMode: ContentMode
    public let maxPixelSize: CGFloat
    public let showPlaceholder: Bool
    public let imageCache: ImageCacheService?
    public let posterStore: PosterStore?
    public let loader: ImageLoaderCache

    @State private var image: NSImage?
    @State private var failed = false
    @State private var loadedFromMemory: Bool
    @State private var loadedKey: String?

    public init(
        url: String?,
        fallbackURL: String? = nil,
        headers: [String: String] = [:],
        contentMode: ContentMode = .fill,
        maxPixelSize: CGFloat = ImageLoaderCache.defaultMaxPixelSize,
        showPlaceholder: Bool = true,
        imageCache: ImageCacheService? = nil,
        posterStore: PosterStore? = nil,
        loader: ImageLoaderCache = .shared
    ) {
        self.url = url
        self.fallbackURL = fallbackURL
        self.headers = headers
        self.contentMode = contentMode
        self.maxPixelSize = maxPixelSize
        self.showPlaceholder = showPlaceholder
        self.imageCache = imageCache
        self.posterStore = posterStore
        self.loader = loader

        let initialHit: NSImage? = {
            if let primary = url, !primary.isEmpty,
               let hit = loader.peek(url: primary, maxPixelSize: maxPixelSize) {
                return hit
            }
            if let fallback = fallbackURL, !fallback.isEmpty, fallback != url,
               let hit = loader.peek(url: fallback, maxPixelSize: maxPixelSize) {
                return hit
            }
            return nil
        }()
        let key = Self.makeTaskKey(url: url, fallbackURL: fallbackURL, maxPixelSize: maxPixelSize)
        self._image = State(initialValue: initialHit)
        self._loadedFromMemory = State(initialValue: initialHit != nil)
        self._loadedKey = State(initialValue: initialHit != nil ? key : nil)
    }

    private static func makeTaskKey(url: String?, fallbackURL: String?, maxPixelSize: CGFloat) -> String {
        "\(url ?? "")|\(fallbackURL ?? "")|\(Int(maxPixelSize.rounded()))"
    }

    private var taskKey: String {
        Self.makeTaskKey(url: url, fallbackURL: fallbackURL, maxPixelSize: maxPixelSize)
    }

    public var body: some View {
        Group {
            if let image {
                if loadedFromMemory {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .transition(.opacity.animation(.easeOut(duration: 0.16)))
                }
            } else if failed {
                if showPlaceholder {
                    ZStack {
                        theme.palette.card
                        Image(systemName: "film")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(theme.palette.textTertiary)
                    }
                } else {
                    Color.clear
                }
            } else {
                showPlaceholder ? theme.palette.card : Color.clear
            }
        }
        .task(id: taskKey) {
            if loadedFromMemory && loadedKey == taskKey && image != nil {
                return
            }
            await loadImage()
        }
    }

    @MainActor
    private func loadImage() async {
        let key = taskKey
        failed = false
        if let primary = url, !primary.isEmpty,
           let hit = loader.peek(url: primary, maxPixelSize: maxPixelSize) {
            loadedFromMemory = true
            loadedKey = key
            image = hit
            return
        }
        if let fallback = fallbackURL, !fallback.isEmpty, fallback != url,
           let hit = loader.peek(url: fallback, maxPixelSize: maxPixelSize) {
            loadedFromMemory = true
            loadedKey = key
            image = hit
            return
        }

        if let primary = url, !primary.isEmpty {
            if let loaded = await loader.load(
                url: primary,
                headers: headers,
                maxPixelSize: maxPixelSize,
                imageCache: imageCache,
                posterStore: posterStore
            ) {
                guard !Task.isCancelled else { return }
                loadedFromMemory = false
                loadedKey = key
                image = loaded
                return
            }
        }

        if let fallback = fallbackURL, !fallback.isEmpty, fallback != url {
            if let loaded = await loader.load(
                url: fallback,
                headers: headers,
                maxPixelSize: maxPixelSize,
                imageCache: imageCache,
                posterStore: posterStore
            ) {
                guard !Task.isCancelled else { return }
                loadedFromMemory = false
                loadedKey = key
                image = loaded
                return
            }
        }

        guard !Task.isCancelled else { return }
        loadedFromMemory = false
        loadedKey = nil
        image = nil
        failed = true
    }
}
