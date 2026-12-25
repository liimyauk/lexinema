import AVFoundation
import CryptoKit
import Foundation
import LexinemaCore
import LexinemaSources

/// Error thrown by `MicrosoftTts` using contract error strings.
public struct TtsError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Incoming or outgoing WebSocket frame supporting both text and binary payloads.
public enum BinaryWebSocketFrame: Sendable, Equatable {
    case text(String)
    case binary(Data)
}

/// WebSocket transport supporting Edge TTS binary audio frames (injectable for offline tests).
public protocol BinaryWebSocketTransport: Sendable {
    var frames: AsyncThrowingStream<BinaryWebSocketFrame, Error> { get }
    func sendText(_ text: String) async throws
    func close(code: Int, reason: String?) async
}

public extension BinaryWebSocketTransport {
    func close() async {
        await close(code: 1000, reason: nil)
    }
}

public typealias BinaryWebSocketFactory = @Sendable (URL) async throws -> any BinaryWebSocketTransport

/// Production `BinaryWebSocketTransport` backed by `URLSessionWebSocketTask`.
public final class URLSessionBinaryWebSocketTransport: BinaryWebSocketTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let ownsSession: Bool
    private let continuation: AsyncThrowingStream<BinaryWebSocketFrame, Error>.Continuation
    public let frames: AsyncThrowingStream<BinaryWebSocketFrame, Error>
    private var receiveTask: Task<Void, Never>?
    private let lock = NSLock()
    private var closed = false

    public init(task: URLSessionWebSocketTask, session: URLSession = .shared, ownsSession: Bool = false) {
        self.task = task
        self.session = session
        self.ownsSession = ownsSession
        var captured: AsyncThrowingStream<BinaryWebSocketFrame, Error>.Continuation!
        self.frames = AsyncThrowingStream<BinaryWebSocketFrame, Error> { continuation in
            captured = continuation
        }
        self.continuation = captured
        self.continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.terminateResources()
        }
        task.resume()
        startReceiving()
    }

    private func terminateResources() {
        let shouldClose: Bool = lock.withLock {
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        receiveTask?.cancel()
        receiveTask = nil
        task.cancel(with: .normalClosure, reason: nil)
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public static func connect(url: URL, headers: [String: String] = [:]) async throws -> any BinaryWebSocketTransport {
        let session = URLSession(configuration: .default)
        var request = URLRequest(url: url)
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let task = session.webSocketTask(with: request)
        return URLSessionBinaryWebSocketTransport(task: task, session: session, ownsSession: true)
    }

    public func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    public func close(code: Int = 1000, reason: String? = nil) async {
        let shouldClose: Bool = lock.withLock {
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        receiveTask?.cancel()
        receiveTask = nil
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason?.data(using: .utf8))
        continuation.finish()
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    private func startReceiving() {
        let task = self.task
        let continuation = self.continuation
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        continuation.yield(.text(text))
                    case .data(let data):
                        continuation.yield(.binary(data))
                    @unknown default:
                        break
                    }
                } catch {
                    let wasClosed = self?.isClosed ?? true
                    if !wasClosed {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                    return
                }
            }
            continuation.finish()
        }
    }

    private var isClosed: Bool {
        lock.withLock { closed }
    }
}

/// Abstraction for playing raw MP3 audio bytes (injectable for offline tests).
public protocol AudioDataPlayer: Sendable {
    func play(data: Data) async throws
    func stop() async
}

/// Native `AVAudioPlayer`-backed player (plays in-memory MP3 bytes without spawning libmpv).
public final class AVAudioDataPlayer: AudioDataPlayer, @unchecked Sendable {
    private let lock = NSLock()
    private var player: AVAudioPlayer?

    public init() {}

    public func play(data: Data) async throws {
        let created = try AVAudioPlayer(data: data)
        lock.withLock {
            player?.stop()
            player = created
        }
        created.prepareToPlay()
        guard created.play() else {
            throw TtsError(MicrosoftTts.failedToPlay)
        }
    }

    public func stop() async {
        let current: AVAudioPlayer? = lock.withLock {
            let p = player
            player = nil
            return p
        }
        current?.stop()
    }
}

/// Microsoft Edge TTS client using native `URLSessionWebSocketTask` and `AVAudioPlayer`
/// (port of `lib/learning/microsoft_tts.dart`).
public actor MicrosoftTts {
    public static let subsystem = "lexinema.learning"

    public static let failedToSynthesize = "Failed to synthesize speech"
    public static let failedToPlay = "Failed to play speech"
    public static let failedToClearCache = "Failed to clear speech cache"

    public static let endpoint =
        "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1"
    public static let trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    public static let clientVersion = "143.0.3650.75"
    public static let ssmlNamespace = "http://www.w3.org/2001/10/synthesis"

    public static let speechConfigJson =
        "{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":"
        + "{\"sentenceBoundaryEnabled\":\"false\",\"wordBoundaryEnabled\":\"false\"},"
        + "\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}"

    public static let defaultEnglishVoice = "en-US-AriaNeural"
    public static let defaultChineseVoice = "zh-CN-XiaoxiaoNeural"
    public static let prosodyRate = "-10%"
    public static let defaultCacheMaxBytes = 4 * 1024 * 1024

    private static let audioMarker = Data("\r\nPath:audio\r\n\r\n".utf8)
    private static let windowsEpochOffsetMs: Int64 = 11_644_473_600_000
    private static let gecRoundingIntervalTicks: Int64 = 3_000_000_000

    public let cacheMaxBytes: Int
    public let timeout: TimeInterval
    private let log: AppLog?
    private let wsFactory: BinaryWebSocketFactory
    private let player: any AudioDataPlayer
    private let httpTransport: any HTTPTransport
    private let clock: @Sendable () -> Date

    private var cache: [String: Data] = [:]
    private var cacheOrder: [String] = [] // oldest first, newest last (LRU)
    private var _cacheBytes: Int = 0

    public init(
        log: AppLog? = nil,
        cacheMaxBytes: Int = MicrosoftTts.defaultCacheMaxBytes,
        timeout: TimeInterval = 20,
        wsFactory: BinaryWebSocketFactory? = nil,
        player: (any AudioDataPlayer)? = nil,
        httpTransport: (any HTTPTransport)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.log = log
        self.cacheMaxBytes = cacheMaxBytes
        self.timeout = timeout
        self.wsFactory = wsFactory ?? { url in
            try await URLSessionBinaryWebSocketTransport.connect(url: url)
        }
        self.player = player ?? AVAudioDataPlayer()
        self.httpTransport = httpTransport ?? URLSessionHTTPTransport(timeout: 15)
        self.clock = clock
    }

    public var cacheBytes: Int { _cacheBytes }
    public var cacheCount: Int { cache.count }

    /// Builds the full Edge TTS WebSocket URL including `Sec-MS-GEC` DRM parameters.
    public static func endpointURL(now: Date = Date()) -> URL {
        let gec = secMsGec(now: now)
        let raw = "\(endpoint)?TrustedClientToken=\(trustedClientToken)"
            + "&Sec-MS-GEC=\(gec)"
            + "&Sec-MS-GEC-Version=1-\(clientVersion)"
        return URL(string: raw)!
    }

    /// Computes `Sec-MS-GEC`: uppercase SHA-256 hex of `TrustedClientToken` + 5-minute-aligned
    /// Windows FILETIME ticks (100ns units since 1601-01-01 UTC).
    public static func secMsGec(now: Date = Date()) -> String {
        let unixMs = Int64(floor(now.timeIntervalSince1970 * 1000.0))
        let filetimeMs = unixMs &+ windowsEpochOffsetMs
        var ticks = filetimeMs &* 10_000
        ticks -= ticks % gecRoundingIntervalTicks
        let material = "\(trustedClientToken)\(ticks)"
        let digest = SHA256.hash(data: Data(material.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// Builds the initial `speech.config` text message.
    public static func buildSpeechConfigMessage(timestamp: String) -> String {
        "X-Timestamp:\(timestamp)"
            + "\r\nContent-Type:application/json; charset=utf-8"
            + "\r\nPath:speech.config\r\n\r\n\(speechConfigJson)"
    }

    /// Builds the SSML synthesis request text message with XML entity escaping.
    public static func buildSsmlMessage(
        text: String,
        voice: String,
        lang: String,
        requestId: String,
        timestamp: String
    ) -> String {
        "X-RequestId:\(requestId)"
            + "\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(timestamp)"
            + "\r\nPath:ssml\r\n\r\n"
            + "<speak version='1.0' xmlns='\(ssmlNamespace)' xml:lang='\(lang)'>"
            + "<voice name='\(voice)'>"
            + "<prosody rate='\(prosodyRate)'>"
            + escapeXML(text)
            + "</prosody></voice></speak>"
    }

    /// Extracts the MP3 payload from an Edge TTS binary frame.
    ///
    /// Supports both standard 2-byte big-endian header-length framing (`[len:u16be][header][audio]`)
    /// and fallback `\r\nPath:audio\r\n\r\n` delimiter framing.
    public static func extractAudioPayload(from frame: Data) -> Data? {
        guard !frame.isEmpty else { return nil }
        if frame.count >= 2 {
            let start = frame.startIndex
            let headerLen = (Int(frame[start]) << 8) | Int(frame[frame.index(after: start)])
            let headerStart = start + 2
            let bodyStart = headerStart + headerLen
            if headerLen > 0, bodyStart <= frame.endIndex {
                let headerSlice = frame[headerStart..<bodyStart]
                if let headerText = String(data: headerSlice, encoding: .utf8),
                   headerText.contains("Path:audio") {
                    return Data(frame[bodyStart...])
                }
            }
        }
        if let range = frame.range(of: audioMarker) {
            return Data(frame[range.upperBound...])
        }
        return nil
    }

    public func synthesize(_ text: String, chinese: Bool = false, voice: String? = nil) async throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Data() }

        let resolvedVoice = voice ?? (chinese ? Self.defaultChineseVoice : Self.defaultEnglishVoice)
        let key = "\(resolvedVoice)::\(trimmed)"
        if let cached = cache[key] {
            touchLRU(key)
            return cached
        }

        do {
            let audio = try await synthesizeOverWebSocket(
                text: trimmed,
                voice: resolvedVoice,
                lang: chinese ? "zh-CN" : "en-US"
            )
            putCache(key: key, data: audio)
            return audio
        } catch let error as TtsError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log?.warn(Self.subsystem, "\(Self.failedToSynthesize): \(error)")
            throw TtsError(Self.failedToSynthesize)
        }
    }

    public func speak(_ text: String, chinese: Bool = false, voice: String? = nil) async throws {
        let audio = try await synthesize(text, chinese: chinese, voice: voice)
        guard !audio.isEmpty else { return }
        do {
            await player.stop()
            try await player.play(data: audio)
        } catch {
            log?.warn(Self.subsystem, "\(Self.failedToPlay): \(error)")
            throw TtsError(Self.failedToPlay)
        }
    }

    /// Downloads dictionary pronunciation audio via `HTTPTransport` and plays it via `AudioDataPlayer`.
    public func playURL(_ url: URL) async throws {
        do {
            let response = try await httpTransport.get(url)
            guard response.statusCode < 300, !response.body.isEmpty else {
                throw TtsError(Self.failedToPlay)
            }
            await player.stop()
            try await player.play(data: response.body)
        } catch {
            log?.warn(Self.subsystem, "\(Self.failedToPlay): \(error)")
            throw TtsError(Self.failedToPlay)
        }
    }

    public func stop() async {
        await player.stop()
    }

    public func clearCache() throws {
        cache.removeAll()
        cacheOrder.removeAll()
        _cacheBytes = 0
    }

    // MARK: - WebSocket Synthesis

    private func synthesizeOverWebSocket(text: String, voice: String, lang: String) async throws -> Data {
        let socket: any BinaryWebSocketTransport
        do {
            socket = try await wsFactory(Self.endpointURL(now: clock()))
        } catch {
            log?.warn(Self.subsystem, "\(Self.failedToSynthesize): connect: \(error)")
            throw TtsError(Self.failedToSynthesize)
        }

        let requestId = Self.generateRequestId()
        let timestamp = Self.formatTimestamp(clock())
        var audio = Data()
        let flagLock = NSLock()
        let didTimeout = TimeoutFlag(lock: flagLock)
        let timeoutNs = UInt64(max(0, timeout) * 1_000_000_000)

        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: timeoutNs)
            } catch {
                return
            }
            didTimeout.mark()
            await socket.close()
        }

        defer {
            timeoutTask.cancel()
            Task { await socket.close() }
        }

        do {
            try await withTaskCancellationHandler {
                try await socket.sendText(Self.buildSpeechConfigMessage(timestamp: timestamp))
                try await socket.sendText(Self.buildSsmlMessage(
                    text: text,
                    voice: voice,
                    lang: lang,
                    requestId: requestId,
                    timestamp: timestamp
                ))

                for try await frame in socket.frames {
                    switch frame {
                    case .binary(let data):
                        if let payload = Self.extractAudioPayload(from: data) {
                            audio.append(payload)
                        }
                    case .text(let message):
                        if message.contains("Path:turn.end") {
                            await socket.close()
                            if audio.isEmpty {
                                log?.warn(Self.subsystem, "\(Self.failedToSynthesize): no audio returned")
                                throw TtsError(Self.failedToSynthesize)
                            }
                            return
                        }
                    }
                }
            } onCancel: {
                Task { await socket.close() }
            }
        } catch let error as TtsError {
            throw error
        } catch {
            if didTimeout.value {
                log?.warn(Self.subsystem, "\(Self.failedToSynthesize): timeout")
            } else {
                log?.warn(Self.subsystem, "\(Self.failedToSynthesize): \(error)")
            }
            throw TtsError(Self.failedToSynthesize)
        }

        if didTimeout.value {
            log?.warn(Self.subsystem, "\(Self.failedToSynthesize): timeout")
            throw TtsError(Self.failedToSynthesize)
        }

        if Task.isCancelled {
            throw CancellationError()
        }

        await socket.close()
        guard !audio.isEmpty else {
            log?.warn(Self.subsystem, "\(Self.failedToSynthesize): no audio returned")
            throw TtsError(Self.failedToSynthesize)
        }
        return audio
    }

    // MARK: - LRU Cache

    private func touchLRU(_ key: String) {
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
            cacheOrder.append(key)
        }
    }

    private func putCache(key: String, data: Data) {
        if let existing = cache[key] {
            _cacheBytes -= existing.count
        }
        cache[key] = data
        _cacheBytes += data.count
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(key)

        while _cacheBytes > cacheMaxBytes && cacheOrder.count > 1 {
            let oldest = cacheOrder.removeFirst()
            if oldest == key {
                cacheOrder.append(oldest)
                break
            }
            if let removed = cache.removeValue(forKey: oldest) {
                _cacheBytes -= removed.count
            }
        }
    }

    // MARK: - Formatting

    public static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func generateRequestId() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").uppercased()
    }

    static func formatTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT+0000 (Coordinated Universal Time)Z'"
        return formatter.string(from: date)
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock: NSLock
    private var flag = false

    init(lock: NSLock) {
        self.lock = lock
    }

    var value: Bool {
        lock.withLock { flag }
    }

    func mark() {
        lock.withLock { flag = true }
    }
}
