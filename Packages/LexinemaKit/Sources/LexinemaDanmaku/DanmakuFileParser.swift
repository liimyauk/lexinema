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

        let delegate = DanmakuXMLDelegate(maxComments: Self.maxComments)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()

        let out = delegate.comments
        guard !out.isEmpty else {
            AppLog.w(Self.subsystem, Self.parseErrorMessage)
            throw DanmakuFileParseError()
        }
        return out.sorted { $0.timeMs < $1.timeMs }
    }
}

private final class DanmakuXMLDelegate: NSObject, XMLParserDelegate {
    private let maxComments: Int
    private var currentP: String?
    private var currentText = ""
    var comments: [DanmakuComment] = []

    init(maxComments: Int) {
        self.maxComments = maxComments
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
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentP != nil {
            currentText += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if currentP != nil, let text = String(data: CDATABlock, encoding: .utf8) {
            currentText += text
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
            currentText = ""
        }
        guard comments.count < maxComments, let p = currentP else { return }
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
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
    }
}
