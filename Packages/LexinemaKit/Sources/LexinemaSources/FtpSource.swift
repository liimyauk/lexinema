import Foundation
import Network
import LexinemaCore

/// Errors thrown by `FtpSource` and `FtpClient`.
public struct FtpError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let code: Int?

    public init(_ message: String, code: Int? = nil) {
        self.message = message
        self.code = code
    }

    public var description: String {
        if let code {
            return "FtpError(\(code)): \(message)"
        }
        return "FtpError: \(message)"
    }
}

/// Parsed FTP control reply (single-line or multi-line).
public struct FtpReply: Sendable, Equatable {
    public let code: Int
    public let message: String

    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    public var isPositive: Bool { code >= 100 && code < 400 }
}

/// Injectable FTP control & data transport (for deterministic offline unit tests).
public protocol FtpTransport: Sendable {
    func readReply() async throws -> FtpReply
    func sendCommand(_ command: String) async throws -> FtpReply
    func readDataChannel(host: String, port: Int) async throws -> Data
    func close() async
}

/// Production FTP transport using `Network.framework` (`NWConnection`).
public actor TcpFtpTransport: FtpTransport {
    private let control: NWConnection
    private let queue: DispatchQueue
    private var lineBuffer: String = ""
    private var started = false

    public init(host: String, port: Int = 21) {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? NWEndpoint.Port(rawValue: 21)!
        self.control = NWConnection(host: nwHost, port: nwPort, using: .tcp)
        self.queue = DispatchQueue(label: "lexinema.ftp.control.\(UUID().uuidString)")
    }

    private func ensureConnected() async throws {
        if started { return }
        started = true
        try await Self.waitReady(control, queue: queue)
    }

    public func readReply() async throws -> FtpReply {
        try await ensureConnected()
        var lines: [String] = []
        var expectedCode: Int?

        while true {
            let line = try await readLine()
            lines.append(line)
            if line.count >= 4 {
                let prefix = line.prefix(3)
                if let code = Int(prefix) {
                    let sep = line[line.index(line.startIndex, offsetBy: 3)]
                    if expectedCode == nil {
                        expectedCode = code
                    }
                    if sep == " " && code == expectedCode {
                        return FtpReply(code: code, message: lines.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    public func sendCommand(_ command: String) async throws -> FtpReply {
        try await ensureConnected()
        let payload = Data("\(command)\r\n".utf8)
        try await Self.sendData(control, data: payload)
        return try await readReply()
    }

    public func readDataChannel(host: String, port: Int) async throws -> Data {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? NWEndpoint.Port(rawValue: 1)!
        let dataConn = NWConnection(host: nwHost, port: nwPort, using: .tcp)
        let dataQueue = DispatchQueue(label: "lexinema.ftp.data.\(UUID().uuidString)")
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await Self.waitReady(dataConn, queue: dataQueue)
            defer { dataConn.cancel() }

            var collected = Data()
            while true {
                try Task.checkCancellation()
                let (chunk, isComplete) = try await Self.receiveChunk(dataConn, maxLength: 65_536)
                try Task.checkCancellation()
                if let chunk, !chunk.isEmpty {
                    collected.append(chunk)
                }
                if isComplete { break }
            }
            return collected
        } onCancel: {
            dataConn.cancel()
        }
    }

    public func close() async {
        control.cancel()
    }

    private func readLine() async throws -> String {
        while true {
            if let range = lineBuffer.range(of: "\n") {
                var line = String(lineBuffer[..<range.lowerBound])
                lineBuffer.removeSubrange(..<range.upperBound)
                if line.hasSuffix("\r") { line.removeLast() }
                return line
            }
            let (chunk, isComplete) = try await Self.receiveChunk(control, maxLength: 4096)
            if let chunk, !chunk.isEmpty {
                lineBuffer.append(String(decoding: chunk, as: UTF8.self))
            } else if isComplete {
                if !lineBuffer.isEmpty {
                    let tail = lineBuffer
                    lineBuffer = ""
                    return tail
                }
                throw FtpError("FTP connection closed before reply completed")
            }
        }
    }

    private static func waitReady(_ connection: NWConnection, queue: DispatchQueue) async throws {
        final class StateBox: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            func resumeOnce(_ action: () -> Void) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                action()
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = StateBox()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resumeOnce { cont.resume() }
                case .failed(let error):
                    box.resumeOnce { cont.resume(throwing: error) }
                case .cancelled:
                    box.resumeOnce { cont.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func sendData(_ connection: NWConnection, data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    private static func receiveChunk(_ connection: NWConnection, maxLength: Int) async throws -> (Data?, Bool) {
        if Task.isCancelled {
            throw CancellationError()
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data?, Bool), Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { content, _, isComplete, error in
                if let error {
                    if case NWError.posix(let code) = error, code == .ECANCELED {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(throwing: error)
                    }
                } else if Task.isCancelled && (content == nil || content?.isEmpty == true) {
                    cont.resume(throwing: CancellationError())
                } else {
                    cont.resume(returning: (content, isComplete))
                }
            }
        }
    }
}

/// FTP media source (port of `lib/sources/ftp_source.dart`).
///
/// Uses pure Swift async FTP (`USER`/`PASS`/`OPTS UTF8 ON`/`TYPE I`/`CWD`/`EPSV`/`PASV`/`MLSD`+`LIST`/`QUIT`).
/// `openEntry` produces an `ftp://[user:pass@]host[:port]/encodedPath` URL for libmpv direct playback.
public final class FtpSource: MediaSource, Sendable {
    public let config: SourceConfig
    private let transportFactory: @Sendable (_ host: String, _ port: Int) -> any FtpTransport
    private let log: AppLog?
    private let capabilities = Capabilities()
    public static let subsystem = "lexinema.source.ftp"

    /// Thread-safe cache for per-server FTP capability probes.
    private final class Capabilities: @unchecked Sendable {
        private let lock = NSLock()
        private var _supportsMlsd: Bool?
        private var _supportsEpsv: Bool?
        private var _supportsUtf8: Bool?

        var supportsMlsd: Bool? {
            get { lock.lock(); defer { lock.unlock() }; return _supportsMlsd }
            set { lock.lock(); _supportsMlsd = newValue; lock.unlock() }
        }

        var supportsEpsv: Bool? {
            get { lock.lock(); defer { lock.unlock() }; return _supportsEpsv }
            set { lock.lock(); _supportsEpsv = newValue; lock.unlock() }
        }

        var supportsUtf8: Bool? {
            get { lock.lock(); defer { lock.unlock() }; return _supportsUtf8 }
            set { lock.lock(); _supportsUtf8 = newValue; lock.unlock() }
        }
    }

    public init(
        config: SourceConfig,
        transportFactory: (@Sendable (_ host: String, _ port: Int) -> any FtpTransport)? = nil,
        log: AppLog? = nil
    ) {
        self.config = config
        self.transportFactory = transportFactory ?? { host, port in
            TcpFtpTransport(host: host, port: port)
        }
        self.log = log
    }

    public var host: String { config.address.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var port: Int {
        if let raw = config.extra["port"], let parsed = Int(raw), parsed > 0 {
            return parsed
        }
        return 21
    }

    /// Generates an `ftp://` URL with IPv6 brackets, default port omission, and percent-encoding.
    public func ftpURL(for path: String) -> String {
        let rawHost = host
        let user = config.username
        let pass = config.password
        let auth: String
        if user.isEmpty {
            auth = ""
        } else {
            let encodedUser = Self.encodeComponent(user)
            let encodedPass = Self.encodeComponent(pass)
            auth = "\(encodedUser):\(encodedPass)@"
        }
        let hostPart = (rawHost.contains(":") && !rawHost.hasPrefix("["))
            ? "[\(rawHost)]"
            : rawHost
        let portPart = (port == 21 || port <= 0) ? "" : ":\(port)"
        let encodedPath = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { Self.encodeComponent(String($0)) }
            .joined(separator: "/")
        return "ftp://\(auth)\(hostPart)\(portPart)/\(encodedPath)"
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        let transport = transportFactory(host, port)
        defer {
            Task { await transport.close() }
        }

        let greeting = try await transport.readReply()
        guard greeting.code == 220 else {
            throw FtpError("Unexpected greeting: \(greeting.message)", code: greeting.code)
        }

        let user = config.username.isEmpty ? "anonymous" : config.username
        let userReply = try await transport.sendCommand("USER \(user)")
        if userReply.code == 331 {
            let passReply = try await transport.sendCommand("PASS \(config.password)")
            guard passReply.code == 230 else {
                throw FtpError("FTP login failed: \(passReply.message)", code: passReply.code)
            }
        } else if userReply.code != 230 {
            throw FtpError("FTP USER failed: \(userReply.message)", code: userReply.code)
        }

        // Best-effort UTF-8 & binary mode. Skip OPTS UTF8 ON if server previously rejected it.
        if capabilities.supportsUtf8 != false {
            do {
                let utf8Reply = try await transport.sendCommand("OPTS UTF8 ON")
                if (500...599).contains(utf8Reply.code) {
                    capabilities.supportsUtf8 = false
                } else if (200...299).contains(utf8Reply.code) {
                    capabilities.supportsUtf8 = true
                }
            } catch {
                // Best-effort; ignore transient failures.
            }
        }
        _ = try? await transport.sendCommand("TYPE I")

        if !path.isEmpty {
            let cwdReply = try await transport.sendCommand("CWD \(path)")
            guard cwdReply.isPositive else {
                throw FtpError("CWD \(path) failed: \(cwdReply.message)", code: cwdReply.code)
            }
        }

        let rawListing = try await fetchDirectoryListing(transport)
        _ = try? await transport.sendCommand("QUIT")

        let entries = rawListing.entries.compactMap { item -> RemoteEntry? in
            if item.name.isEmpty || item.name == "." || item.name == ".." { return nil }
            let fullPath: String
            if path.isEmpty || path == "/" {
                fullPath = "/\(item.name)"
            } else {
                let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
                fullPath = "\(trimmed)/\(item.name)"
            }
            return RemoteEntry(
                path: fullPath,
                name: item.name,
                isDir: item.isDir,
                size: item.isDir ? nil : item.size
            )
        }
        return entries.sorted(by: LocalSource.sortEntries)
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        StreamTarget(url: ftpURL(for: entry.path))
    }

    // MARK: - Passive data channel & listing parsers

    private func fetchDirectoryListing(_ transport: any FtpTransport) async throws -> (entries: [ParsedFtpEntry], usedMlsd: Bool) {
        if capabilities.supportsMlsd != false {
            let (dataHost, dataPort) = try await enterPassiveMode(transport)
            let dataTask = Task { try await transport.readDataChannel(host: dataHost, port: dataPort) }

            let mlsdReply = try await transport.sendCommand("MLSD")
            if mlsdReply.code == 150 || mlsdReply.code == 125 {
                capabilities.supportsMlsd = true
                let data = try await dataTask.value
                _ = try? await transport.readReply() // 226 Transfer complete
                let text = String(decoding: data, as: UTF8.self)
                return (Self.parseMlsd(text), true)
            }
            dataTask.cancel()
            if (500...599).contains(mlsdReply.code) {
                capabilities.supportsMlsd = false
            }
        }

        // Fallback to LIST.
        let (listHost, listPort) = try await enterPassiveMode(transport)
        let listTask = Task { try await transport.readDataChannel(host: listHost, port: listPort) }
        let listReply = try await transport.sendCommand("LIST")
        guard listReply.code == 150 || listReply.code == 125 else {
            listTask.cancel()
            throw FtpError("LIST failed: \(listReply.message)", code: listReply.code)
        }
        let data = try await listTask.value
        _ = try? await transport.readReply() // 226 Transfer complete
        let text = String(decoding: data, as: UTF8.self)
        return (Self.parseList(text), false)
    }

    private func enterPassiveMode(_ transport: any FtpTransport) async throws -> (String, Int) {
        if capabilities.supportsEpsv != false {
            let epsvReply = try await transport.sendCommand("EPSV")
            if epsvReply.code == 229, let port = Self.parseEpsvPort(epsvReply.message) {
                capabilities.supportsEpsv = true
                return (host, port)
            }
            if (500...599).contains(epsvReply.code) {
                capabilities.supportsEpsv = false
            }
        }
        let pasvReply = try await transport.sendCommand("PASV")
        guard pasvReply.code == 227, let parsed = Self.parsePasvResponse(pasvReply.message) else {
            throw FtpError("Failed to enter passive mode: \(pasvReply.message)", code: pasvReply.code)
        }
        return parsed
    }

    /// Parses `229 Entering Extended Passive Mode (|||12345|)`.
    public static func parseEpsvPort(_ message: String) -> Int? {
        guard let open = message.firstIndex(of: "("),
              let close = message.lastIndex(of: ")"),
              open < close else { return nil }
        let inner = String(message[message.index(after: open)..<close])
        guard let delimiter = inner.first else { return nil }
        let parts = inner.split(separator: delimiter, omittingEmptySubsequences: false)
        guard parts.count >= 4, let port = Int(parts[3]), port > 0 && port <= 65_535 else {
            return nil
        }
        return port
    }

    /// Parses `227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)`.
    public static func parsePasvResponse(_ message: String) -> (String, Int)? {
        guard let open = message.firstIndex(of: "("),
              let close = message.lastIndex(of: ")"),
              open < close else { return nil }
        let inner = message[message.index(after: open)..<close]
        let nums = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6 else { return nil }
        let host = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let port = nums[4] * 256 + nums[5]
        guard port > 0 && port <= 65_535 else { return nil }
        return (host, port)
    }

    public struct ParsedFtpEntry: Sendable, Equatable {
        public let name: String
        public let isDir: Bool
        public let size: Int?

        public init(name: String, isDir: Bool, size: Int? = nil) {
            self.name = name
            self.isDir = isDir
            self.size = size
        }
    }

    /// Parses RFC 3659 `MLSD` output.
    public static func parseMlsd(_ text: String) -> [ParsedFtpEntry] {
        var result: [ParsedFtpEntry] = []
        for rawLine in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            let line = String(rawLine)
            guard let spaceIdx = line.firstIndex(of: " ") else { continue }
            let factsPart = line[..<spaceIdx]
            let name = String(line[line.index(after: spaceIdx)...])
            if name.isEmpty || name == "." || name == ".." { continue }

            var isDir = false
            var size: Int?
            for fact in factsPart.split(separator: ";") {
                guard let eq = fact.firstIndex(of: "=") else { continue }
                let key = fact[..<eq].lowercased()
                let value = String(fact[fact.index(after: eq)...])
                switch key {
                case "type":
                    let lower = value.lowercased()
                    if lower == "dir" || lower == "cdir" || lower == "pdir" {
                        isDir = true
                    }
                    if lower == "cdir" || lower == "pdir" {
                        isDir = true
                    }
                case "size":
                    size = Int(value)
                default:
                    break
                }
            }
            // Skip cdir/pdir pseudo-entries.
            if factsPart.lowercased().contains("type=cdir") || factsPart.lowercased().contains("type=pdir") {
                continue
            }
            result.append(ParsedFtpEntry(name: name, isDir: isDir, size: isDir ? nil : size))
        }
        return result
    }

    /// Parses Unix (`drwxr-xr-x ...`) and DOS (`12-24-26  10:00AM <DIR> name`) `LIST` output.
    public static func parseList(_ text: String) -> [ParsedFtpEntry] {
        var result: [ParsedFtpEntry] = []
        for rawLine in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.lowercased().hasPrefix("total ") { continue }
            if let entry = parseUnixListLine(line) ?? parseDosListLine(line) {
                if entry.name == "." || entry.name == ".." { continue }
                result.append(entry)
            }
        }
        return result
    }

    private static func parseUnixListLine(_ line: String) -> ParsedFtpEntry? {
        guard let first = line.first,
              ["-", "d", "l", "b", "c", "p", "s"].contains(first),
              line.count >= 10 else {
            return nil
        }
        let isDir = first == "d"
        // Match first 8 whitespace-separated fields and keep the rest verbatim (preserves spaces in filenames).
        var idx = line.startIndex
        var fields: [Substring] = []
        while fields.count < 8 && idx < line.endIndex {
            while idx < line.endIndex && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            let start = idx
            while idx < line.endIndex && !line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            if start < idx {
                fields.append(line[start..<idx])
            }
        }
        guard fields.count == 8 else { return nil }
        while idx < line.endIndex && line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        var name = String(line[idx...])
        if first == "l", let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        guard !name.isEmpty else { return nil }
        let size = isDir ? nil : Int(fields[4])
        return ParsedFtpEntry(name: name, isDir: isDir, size: size)
    }

    private static let dosListRegex = try! NSRegularExpression(
        pattern: #"^\d{2}-\d{2}-\d{2,4}\s+\d{2}:\d{2}(?:AM|PM)?\s+(<DIR>|\d+)\s+(.+)$"#,
        options: [.caseInsensitive]
    )

    private static func parseDosListLine(_ line: String) -> ParsedFtpEntry? {
        guard let match = dosListRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let kindRange = Range(match.range(at: 1), in: line),
              let nameRange = Range(match.range(at: 2), in: line) else {
            return nil
        }
        let kind = String(line[kindRange])
        let name = String(line[nameRange])
        let isDir = kind.uppercased() == "<DIR>"
        let size = isDir ? nil : Int(kind)
        return ParsedFtpEntry(name: name, isDir: isDir, size: size)
    }

    private static let encodeAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func encodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: encodeAllowed) ?? value
    }
}
