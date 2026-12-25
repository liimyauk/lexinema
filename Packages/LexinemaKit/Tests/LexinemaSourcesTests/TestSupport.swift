import Foundation
import LexinemaCore
@testable import LexinemaSources

// MARK: - Hex helpers

func hexString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func hexString(_ data: Data) -> String {
    hexString(Array(data))
}

func unhex(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(hex.count / 2)
    var idx = hex.startIndex
    while idx < hex.endIndex {
        let next = hex.index(idx, offsetBy: 2)
        out.append(UInt8(hex[idx..<next], radix: 16)!)
        idx = next
    }
    return out
}

func utf16LEBytes(_ s: String) -> [UInt8] {
    NtlmAuth.utf16LE(s)
}

// MARK: - Mock HTTP Transport

actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    private let handler: Handler
    private(set) var recordedRequests: [HTTPRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        recordedRequests.append(request)
        return try await handler(request)
    }

    func requestCount() -> Int { recordedRequests.count }
    func lastRequest() -> HTTPRequest? { recordedRequests.last }
}

func jsonResponse(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> HTTPResponse {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    var merged = headers
    merged["Content-Type"] = merged["Content-Type"] ?? "application/json"
    return HTTPResponse(statusCode: status, headers: merged, body: data)
}

// MARK: - Mock FTP Transport

actor MockFtpTransport: FtpTransport {
    private let greeting: FtpReply
    private let commandHandler: @Sendable (String) async throws -> FtpReply
    private let extraReplies: [FtpReply]
    private var extraIndex = 0
    private let dataPayload: Data
    private(set) var sentCommands: [String] = []
    private(set) var closed = false
    private var greeted = false

    init(
        greeting: FtpReply = FtpReply(code: 220, message: "220 Ready"),
        extraReplies: [FtpReply] = [FtpReply(code: 226, message: "226 Transfer complete")],
        dataPayload: Data = Data(),
        commandHandler: @escaping @Sendable (String) async throws -> FtpReply
    ) {
        self.greeting = greeting
        self.extraReplies = extraReplies
        self.dataPayload = dataPayload
        self.commandHandler = commandHandler
    }

    func readReply() async throws -> FtpReply {
        if !greeted {
            greeted = true
            return greeting
        }
        guard extraIndex < extraReplies.count else {
            return FtpReply(code: 226, message: "226 Done")
        }
        let reply = extraReplies[extraIndex]
        extraIndex += 1
        return reply
    }

    func sendCommand(_ command: String) async throws -> FtpReply {
        sentCommands.append(command)
        return try await commandHandler(command)
    }

    func readDataChannel(host: String, port: Int) async throws -> Data {
        dataPayload
    }

    func close() async {
        closed = true
    }
}

// MARK: - Mock WebSocket Transport

final class MockWebSocketTransport: WebSocketTransport, @unchecked Sendable {
    let messages: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let lock = NSLock()
    private(set) var sentMessages: [String] = []
    private(set) var closed = false
    private(set) var closeCode: Int?

    init() {
        var captured: AsyncThrowingStream<String, Error>.Continuation!
        self.messages = AsyncThrowingStream<String, Error> { cont in
            captured = cont
        }
        self.continuation = captured
    }

    func send(_ text: String) async throws {
        lock.withLock { sentMessages.append(text) }
    }

    func close(code: Int = 1000, reason: String? = nil) async {
        let shouldFinish = lock.withLock {
            if closed { return false }
            closed = true
            closeCode = code
            return true
        }
        if shouldFinish {
            continuation.finish()
        }
    }

    func emit(_ text: String) {
        continuation.yield(text)
    }

    func emitError(_ error: Error) {
        continuation.finish(throwing: error)
    }

    func finishStream() {
        continuation.finish()
    }
}

// MARK: - Temp log helper

func makeTempLog() throws -> (log: AppLog, dir: URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lexinema_src_log_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let sink = LogFileSink(directory: dir)
    let log = AppLog(sink: sink)
    return (log, dir)
}

func readAllLogText(in dir: URL) -> String {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    return files
        .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        .joined(separator: "\n")
}
