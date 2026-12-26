import AppKit
import CoreGraphics
import Foundation
import ImageIO
import LexinemaDatabase
import LexinemaScraper
import SwiftUI

// MARK: - Concurrency Primitives

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

private actor DecodeLimiter {
    let maxConcurrent: Int
    private var running = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if running < maxConcurrent {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled {
                    cont.resume(returning: false)
                    return
                }
                waiters.append((id: id, continuation: cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        running = max(0, running - 1)
    }
}

// MARK: - ImageLoaderCache

/// Shared memory cache, disk cache bridge (`ImageCacheService` + `PosterStore`),
/// split download/decode deduplicator with waiter-counted cancellation,
/// bounded concurrent ImageIO decoding, and async disk write-back.
@MainActor
public final class ImageLoaderCache {
    public static let shared = ImageLoaderCache()

    public static let defaultCountLimit = 500
    public static let defaultTotalCostLimit = 220 * 1024 * 1024
    public static let defaultMaxPixelSize: CGFloat = 1200

    private static let maxConcurrentDecodes = min(
        4,
        max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    )

    private struct InFlightEntry<Value: Sendable> {
        let id: UUID
        let task: Task<Value, Never>
        var waiters: Int
    }

    private let memoryCache = NSCache<NSString, NSImage>()
    private var inFlightDownloads: [String: InFlightEntry<Data?>] = [:]
    private var inFlightDecodes: [String: InFlightEntry<CGImage?>] = [:]
    private let decodeLimiter = DecodeLimiter(maxConcurrent: ImageLoaderCache.maxConcurrentDecodes)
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

        let limiter = self.decodeLimiter
        let cgResult = await awaitSharedDecode(key: key) { [weak self] in
            Task<CGImage?, Never> { [weak self] in
                guard let self else { return nil }
                let cg = await self.resolveAndDecodeCG(
                    url: trimmed,
                    headers: headers,
                    maxPixelSize: maxPixelSize,
                    imageCache: imageCache,
                    posterStore: posterStore,
                    limiter: limiter
                )
                guard !Task.isCancelled, let cg else { return nil }
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self.memoryCache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(cg))
                return cg
            }
        }

        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }
        guard let cgResult else { return nil }
        return NSImage(cgImage: cgResult, size: NSSize(width: cgResult.width, height: cgResult.height))
    }

    private func awaitSharedDecode(
        key: String,
        start: () -> Task<CGImage?, Never>
    ) async -> CGImage? {
        let entryId: UUID
        let entryTask: Task<CGImage?, Never>
        if var existing = inFlightDecodes[key] {
            existing.waiters += 1
            inFlightDecodes[key] = existing
            entryId = existing.id
            entryTask = existing.task
        } else {
            let id = UUID()
            let created = start()
            inFlightDecodes[key] = InFlightEntry(id: id, task: created, waiters: 1)
            entryId = id
            entryTask = created
        }

        let released = OnceFlag()
        let releaseWaiter: @MainActor (Bool) -> Void = { [weak self] cancelled in
            guard released.claim(), let self else { return }
            guard var entry = self.inFlightDecodes[key], entry.id == entryId else { return }
            entry.waiters -= 1
            if entry.waiters <= 0 {
                self.inFlightDecodes.removeValue(forKey: key)
                if cancelled {
                    entry.task.cancel()
                }
            } else {
                self.inFlightDecodes[key] = entry
            }
        }

        return await withTaskCancellationHandler {
            let value = await entryTask.value
            releaseWaiter(Task.isCancelled)
            return value
        } onCancel: {
            Task { @MainActor in
                releaseWaiter(true)
            }
        }
    }

    private func awaitSharedDownload(
        urlString: String,
        remoteURL: URL,
        headers: [String: String]
    ) async -> Data? {
        let entryId: UUID
        let entryTask: Task<Data?, Never>
        if var existing = inFlightDownloads[urlString] {
            existing.waiters += 1
            inFlightDownloads[urlString] = existing
            entryId = existing.id
            entryTask = existing.task
        } else {
            let id = UUID()
            let session = self.session
            let created = Task.detached(priority: .userInitiated) {
                await Self.downloadWithRetry(url: remoteURL, headers: headers, session: session)
            }
            inFlightDownloads[urlString] = InFlightEntry(id: id, task: created, waiters: 1)
            entryId = id
            entryTask = created
        }

        let released = OnceFlag()
        let releaseWaiter: @MainActor (Bool) -> Void = { [weak self] cancelled in
            guard released.claim(), let self else { return }
            guard var entry = self.inFlightDownloads[urlString], entry.id == entryId else { return }
            entry.waiters -= 1
            if entry.waiters <= 0 {
                self.inFlightDownloads.removeValue(forKey: urlString)
                if cancelled {
                    entry.task.cancel()
                }
            } else {
                self.inFlightDownloads[urlString] = entry
            }
        }

        return await withTaskCancellationHandler {
            let value = await entryTask.value
            releaseWaiter(Task.isCancelled)
            return value
        } onCancel: {
            Task { @MainActor in
                releaseWaiter(true)
            }
        }
    }

    private func resolveAndDecodeCG(
        url: String,
        headers: [String: String],
        maxPixelSize: CGFloat,
        imageCache: ImageCacheService?,
        posterStore: PosterStore?,
        limiter: DecodeLimiter
    ) async -> CGImage? {
        if Task.isCancelled { return nil }

        // 1. Local file path or file:// URL
        if url.hasPrefix("file://"), let fileURL = URL(string: url) {
            return await Self.decodeURL(fileURL, maxPixelSize: maxPixelSize, limiter: limiter)
        }
        if url.hasPrefix("/") {
            return await Task.detached(priority: .userInitiated) {
                let fileURL = URL(fileURLWithPath: url)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
                return await Self.decodeURL(fileURL, maxPixelSize: maxPixelSize, limiter: limiter)
            }.value
        }

        // 2. Relative PosterStore reference
        if !url.hasPrefix("http://"), !url.hasPrefix("https://") {
            guard let posterStore else { return nil }
            return await Task.detached(priority: .userInitiated) {
                guard let resolved = posterStore.resolve(url) else { return nil }
                return await Self.decodeURL(resolved, maxPixelSize: maxPixelSize, limiter: limiter)
            }.value
        }

        guard let remoteURL = URL(string: url),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        // 3. Disk cache hit via ImageCacheService
        if let imageCache {
            let cachedDecoded = await Task.detached(priority: .userInitiated) {
                guard let cachedURL = try? imageCache.get(url) else { return Optional<CGImage>.none }
                return await Self.decodeURL(cachedURL, maxPixelSize: maxPixelSize, limiter: limiter)
            }.value
            if let cachedDecoded {
                return cachedDecoded
            }
        }

        if Task.isCancelled { return nil }

        // 4. Deduplicated network download (shared across all maxPixelSize variants)
        let data = await awaitSharedDownload(urlString: url, remoteURL: remoteURL, headers: headers)
        guard !Task.isCancelled, let data, !data.isEmpty else { return nil }

        // 5. Decode first for immediate rendering, then persist to disk asynchronously.
        let decoded = await Self.decodeData(data, maxPixelSize: maxPixelSize, limiter: limiter)
        if let imageCache {
            Task.detached(priority: .utility) {
                _ = try? imageCache.put(data, key: url, url: url)
            }
        }
        return decoded
    }

    private nonisolated static func decodeURL(
        _ fileURL: URL,
        maxPixelSize: CGFloat,
        limiter: DecodeLimiter
    ) async -> CGImage? {
        guard await limiter.acquire() else { return nil }
        let cg = Task.isCancelled ? nil : await Task.detached(priority: .userInitiated) {
            Self.downsampleCG(url: fileURL, maxPixelSize: maxPixelSize)
        }.value
        await limiter.release()
        return cg
    }

    private nonisolated static func decodeData(
        _ data: Data,
        maxPixelSize: CGFloat,
        limiter: DecodeLimiter
    ) async -> CGImage? {
        guard await limiter.acquire() else { return nil }
        let cg = Task.isCancelled ? nil : await Task.detached(priority: .userInitiated) {
            Self.downsampleCG(data: data, maxPixelSize: maxPixelSize)
        }.value
        await limiter.release()
        return cg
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

    private static func estimatedCost(_ cg: CGImage) -> Int {
        max(1, cg.bytesPerRow * cg.height)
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

        var initialHit: NSImage?
        if let primary = url, !primary.isEmpty {
            initialHit = loader.peek(url: primary, maxPixelSize: maxPixelSize)
        }
        if initialHit == nil, let fallback = fallbackURL, !fallback.isEmpty, fallback != url {
            initialHit = loader.peek(url: fallback, maxPixelSize: maxPixelSize)
        }
        self._image = State(initialValue: initialHit)
        self._loadedFromMemory = State(initialValue: initialHit != nil)
        self._loadedKey = State(
            initialValue: initialHit != nil
                ? Self.makeTaskKey(url: url, fallbackURL: fallbackURL, maxPixelSize: maxPixelSize)
                : nil
        )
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
