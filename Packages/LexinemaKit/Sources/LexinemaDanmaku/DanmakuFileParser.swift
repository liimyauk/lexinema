import Foundation
import LexinemaCore

/// Error thrown when an imported XML danmaku file yields no valid entries.
public struct DanmakuFileParseError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String = DanmakuFileParser.parseErrorMessage) {
        self.message = message
    }

    public var description: String { message }
}

/// Parses local Bilibili / dandanplay XML danmaku files using Swift `XMLParser`
/// (port of `lib/danmaku/danmaku_file_parser.dart`).
///
/// Format: `<d p="time,mode,size,color,...">text</d>` (`p` fields: 0=seconds, 1=mode, 3=decimal colour).
/// Invalid entries are skipped; if zero valid entries are parsed, logs a contract warning and throws.
public final class DanmakuFileParser: Sendable {
    public static let subsystem = "lexinema.danmaku"
    public static let parseErrorMessage = "Could not parse this danmaku file"
    public static let maxComments = 131_072 // 2^17

    public init() {}

    public func parse(_ source: String) throws -> [DanmakuComment] {
        guard let data = source.data(using: .utf8), !data.isEmpty else {
            AppLog.w(Self.subsystem, Self.parseErrorMessage)
            throw DanmakuFileParseError()
        }
        return try Self.parseThrowing(data: data)
    }

    /// Parses UTF-8 XML danmaku bytes straight into `XMLParser(data:)`, skipping the
    /// `Data -> String -> Data` round trip that doubled peak memory on 30 MB exports.
    ///
    /// Invalid or comment-less input logs the contract warning and returns `[]`;
    /// use `parseThrowing(data:)` when the caller needs to distinguish failure.
    public static func parse(data: Data) -> [DanmakuComment] {
        (try? parseThrowing(data: data)) ?? []
    }

    /// Throwing variant of `parse(data:)`, identical to `parse(_:)` in error behaviour.
    public static func parseThrowing(data: Data) throws -> [DanmakuComment] {
        guard !data.isEmpty else {
            AppLog.w(subsystem, parseErrorMessage)
            throw DanmakuFileParseError()
        }

        let delegate = DanmakuXMLDelegate(maxComments: maxComments)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()

        let out = delegate.comments
        guard !out.isEmpty else {
            AppLog.w(subsystem, parseErrorMessage)
            throw DanmakuFileParseError()
        }
        // Ordered files (the common case) keep the delegate's output order untouched.
        return out.isSortedByTimeMs ? out : out.sorted { $0.timeMs < $1.timeMs }
    }
}

private final class DanmakuXMLDelegate: NSObject, XMLParserDelegate {
    private let maxComments: Int
    private var currentP: String?
    private var currentTextParts: [String] = []
    var comments: [DanmakuComment] = []

    init(maxComments: Int) {
        self.maxComments = maxComments
        self.comments.reserveCapacity(min(maxComments, 4096))
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "d" || qName == "d" {
            currentP = attributeDict["p"]
            currentTextParts.removeAll(keepingCapacity: true)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentP != nil {
            currentTextParts.append(string)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if currentP != nil, let text = String(data: CDATABlock, encoding: .utf8) {
            currentTextParts.append(text)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard elementName == "d" || qName == "d" else { return }
        defer {
            currentP = nil
            currentTextParts.removeAll(keepingCapacity: true)
        }
        guard comments.count < maxComments, let p = currentP else { return }
        let rawText = currentTextParts.count == 1 ? currentTextParts[0] : currentTextParts.joined()
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let parts = p.split(separator: ",", omittingEmptySubsequences: false)
        guard let first = parts.first, let seconds = Double(first), seconds.isFinite else {
            return
        }
        let mode = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
        let color = parts.count > 3 ? (Int(parts[3]) ?? 0) : 0
        comments.append(DanmakuComment(
            timeMs: Int((seconds * 1000.0).rounded()),
            mode: mode,
            color: color,
            text: text
        ))
        // A full dump can hold hundreds of thousands of entries; stop scanning the rest
        // of the file instead of walking the remaining megabytes of XML.
        if comments.count >= maxComments {
            parser.abortParsing()
        }
    }
}
