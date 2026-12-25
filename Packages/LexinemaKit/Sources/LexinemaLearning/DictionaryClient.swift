import Foundation
import LexinemaSources

/// Error thrown by `DictionaryClient`.
public struct DictionaryError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// Bing Dictionary HTTP client (port of `lib/learning/dictionary_client.dart`).
///
/// Queries `https://www.bing.com/dict/search?q=...` and automatically falls back
/// to `https://cn.bing.com/dict/search?q=...` when the international page returns
/// an empty shell.
public final class DictionaryClient: Sendable {
    public static let defaultBase = "https://www.bing.com"
    public static let cnBase = "https://cn.bing.com"
    public static let searchPath = "/dict/search"
    public static let lookupFailed = "Dictionary lookup failed"

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"

    public let transport: any HTTPTransport
    public let base: String
    public let timeout: TimeInterval

    public init(
        transport: (any HTTPTransport)? = nil,
        base: String = DictionaryClient.defaultBase,
        timeout: TimeInterval = 8
    ) {
        self.transport = transport ?? URLSessionHTTPTransport(timeout: timeout)
        self.base = base
        self.timeout = timeout
    }

    public func lookup(_ word: String) async throws -> DictionaryEntry {
        let entry = try await fetch(word: word, on: base, allowFallbackOnEmpty: base != Self.cnBase)
        return entry
    }

    public func lookupOn(_ word: String, base: String) async throws -> DictionaryEntry {
        try await fetch(word: word, on: base, allowFallbackOnEmpty: false)
    }

    private func fetch(word: String, on host: String, allowFallbackOnEmpty: Bool) async throws -> DictionaryEntry {
        guard var components = URLComponents(string: "\(host)\(Self.searchPath)") else {
            throw DictionaryError("\(Self.lookupFailed): invalid URL")
        }
        components.queryItems = [URLQueryItem(name: "q", value: word)]
        guard let url = components.url else {
            throw DictionaryError("\(Self.lookupFailed): invalid URL")
        }

        let response: HTTPResponse
        do {
            response = try await transport.get(
                url,
                headers: [
                    "User-Agent": Self.userAgent,
                    "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
                ],
                timeout: timeout
            )
        } catch let error as DictionaryError {
            throw error
        } catch {
            throw DictionaryError("\(Self.lookupFailed): \(error)")
        }

        guard response.statusCode < 300 else {
            throw DictionaryError("\(Self.lookupFailed): HTTP \(response.statusCode)")
        }

        let html = String(decoding: response.body, as: UTF8.self)
        let entry = parseBingDictionary(word: word, html: html, audioBase: host)
        if !entry.hasContent {
            if allowFallbackOnEmpty {
                return try await fetch(word: word, on: Self.cnBase, allowFallbackOnEmpty: false)
            }
            throw DictionaryError("\(Self.lookupFailed): empty result")
        }
        return entry
    }
}

/// Parses Bing Dictionary HTML covering both modern and legacy markup.
public func parseBingDictionary(
    word: String,
    html: String,
    audioBase: String = DictionaryClient.defaultBase
) -> DictionaryEntry {
    var phonetics: [DictionaryPhonetic] = []

    // Match hd_prUK / hd_prUS first so bare `hd_pr` does not duplicate US entries.
    let ukUsMatches = BingRegex.hdPrUkUs.matches(in: html, range: BingRegex.fullRange(of: html))
    for match in ukUsMatches {
        let region = BingRegex.group(match, 1, in: html)
        let raw = BingRegex.group(match, 2, in: html)
        let value = cleanPhonetic(raw)
        if !value.isEmpty {
            phonetics.append(DictionaryPhonetic(label: region == "UK" ? "英" : "美", value: value))
        }
    }
    let bareMatches = BingRegex.hdPrBare.matches(in: html, range: BingRegex.fullRange(of: html))
    for match in bareMatches {
        let raw = BingRegex.group(match, 1, in: html)
        let value = cleanPhonetic(raw)
        if !value.isEmpty && !phonetics.contains(where: { $0.label == "英" }) {
            phonetics.append(DictionaryPhonetic(label: "英", value: value))
        }
    }
    if phonetics.isEmpty {
        for match in BingRegex.bPron.matches(in: html, range: BingRegex.fullRange(of: html)) {
            let value = cleanPhonetic(BingRegex.group(match, 1, in: html))
            if !value.isEmpty {
                phonetics.append(DictionaryPhonetic(label: "", value: value))
            }
        }
    }

    var definitions: [DictionaryDefinition] = []
    // Modern `qdef`: <li><span class="pos">...</span><span class="def">...</span></li>
    for match in BingRegex.qdefItem.matches(in: html, range: BingRegex.fullRange(of: html)) {
        let pos = stripTags(BingRegex.group(match, 1, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDef = stripTags(BingRegex.group(match, 2, in: html))
        let meanings = rawDef
            .components(separatedBy: CharacterSet(charactersIn: "；;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !meanings.isEmpty {
            appendDefinition(&definitions, pos: pos, meanings: meanings)
        }
    }
    // Legacy fallback: paired pos + def spans.
    if definitions.isEmpty {
        for match in BingRegex.legacyDefPair.matches(in: html, range: BingRegex.fullRange(of: html)) {
            let pos = stripTags(BingRegex.group(match, 1, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
            let def = stripTags(BingRegex.group(match, 2, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !def.isEmpty {
                appendDefinition(&definitions, pos: pos, meanings: [def])
            }
        }
    }
    // Simple fallback: bare `<span class="def">`.
    if definitions.isEmpty {
        var simple: [String] = []
        for match in BingRegex.bareDef.matches(in: html, range: BingRegex.fullRange(of: html)) {
            let def = stripTags(BingRegex.group(match, 1, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !def.isEmpty {
                simple.append(def)
            }
        }
        if !simple.isEmpty {
            definitions.append(DictionaryDefinition(pos: "", meanings: simple))
        }
    }

    var examples: [DictionaryExample] = []
    // Modern examples: sen_en + sen_cn
    for match in BingRegex.modernExample.matches(in: html, range: BingRegex.fullRange(of: html)) {
        let text = stripTags(BingRegex.group(match, 1, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = stripTags(BingRegex.group(match, 2, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        examples.append(DictionaryExample(text: text, translation: translation.isEmpty ? nil : translation))
        if examples.count >= 5 { break }
    }
    // Legacy examples: sen_eg + sen_ch
    if examples.isEmpty {
        for match in BingRegex.legacyExample.matches(in: html, range: BingRegex.fullRange(of: html)) {
            let text = stripTags(BingRegex.group(match, 1, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = stripTags(BingRegex.group(match, 2, in: html)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            examples.append(DictionaryExample(text: text, translation: translation.isEmpty ? nil : translation))
            if examples.count >= 5 { break }
        }
    }

    var pronunciation: String?
    if let m = BingRegex.hdTfLh.firstMatch(in: html, range: BingRegex.fullRange(of: html))
        ?? BingRegex.bPrCN.firstMatch(in: html, range: BingRegex.fullRange(of: html)) {
        let value = cleanPhonetic(BingRegex.group(m, 1, in: html))
        if !value.isEmpty { pronunciation = value }
    }
    if pronunciation == nil, let first = phonetics.first {
        pronunciation = first.value
    }

    let usAudio = extractAudioLink(html: html, anchorId: "bigaud_us", base: audioBase)
    let ukAudio = extractAudioLink(html: html, anchorId: "bigaud_uk", base: audioBase)

    return DictionaryEntry(
        word: word,
        pronunciation: pronunciation,
        phonetics: phonetics,
        definitions: definitions,
        examples: examples,
        usAudioUrl: usAudio,
        ukAudioUrl: ukAudio
    )
}

// MARK: - Helpers

private enum BingRegex {
    static let hdPrUkUs = try! NSRegularExpression(pattern: #"class="hd_pr(UK|US)[^"]*"[^>]*>([^<]*)<"#)
    static let hdPrBare = try! NSRegularExpression(pattern: #"class="hd_pr(?: [^"]*)?"[^>]*>([^<]*)<"#)
    static let bPron = try! NSRegularExpression(pattern: #"class="b_pron"[^>]*>([^<]*)<"#)
    static let qdefItem = try! NSRegularExpression(
        pattern: #"<li[^>]*>\s*<span class="pos[^"]*"[^>]*>([^<]*)</span>\s*<span class="def[^"]*"[^>]*>(.*?)</span>\s*</li>"#,
        options: [.dotMatchesLineSeparators]
    )
    static let legacyDefPair = try! NSRegularExpression(
        pattern: #"class="pos"[^>]*>([^<]*)</span>\s*(?:<span[^>]*>)?\s*<span class="def"[^>]*>(.*?)</span>"#,
        options: [.dotMatchesLineSeparators]
    )
    static let bareDef = try! NSRegularExpression(
        pattern: #"class="def"[^>]*>(.*?)</span>"#,
        options: [.dotMatchesLineSeparators]
    )
    static let modernExample = try! NSRegularExpression(
        pattern: #"class="sen_en[^"]*"[^>]*>(.*?)</div>\s*<div class="sen_cn[^"]*"[^>]*>(.*?)</div>"#,
        options: [.dotMatchesLineSeparators]
    )
    static let legacyExample = try! NSRegularExpression(
        pattern: #"class="sen_eg"[^>]*>(.*?)</b>.*?class="sen_ch"[^>]*>(.*?)</b>"#,
        options: [.dotMatchesLineSeparators]
    )
    static let hdTfLh = try! NSRegularExpression(pattern: #"class="hd_tf_lh"[^>]*>([^<]*)<"#)
    static let bPrCN = try! NSRegularExpression(pattern: #"class="b_prCN"[^>]*>([^<]*)<"#)
    static let htmlTag = try! NSRegularExpression(pattern: #"<[^>]*>"#)
    static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)
    static let phoneticJunk = try! NSRegularExpression(pattern: #"[/\[\]]"#)
    static let phoneticPrefix = try! NSRegularExpression(
        pattern: #"^\s*(美国英语|美国|英国|英式|美|英|American|British|US|UK)\s*"#
    )
    static let decimalEntity = try! NSRegularExpression(pattern: #"&#(\d+);"#)
    static let hexEntity = try! NSRegularExpression(pattern: #"&#[xX]([0-9a-fA-F]+);"#)

    static func fullRange(of string: String) -> NSRange {
        NSRange(location: 0, length: (string as NSString).length)
    }

    static func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> String {
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return "" }
        return (string as NSString).substring(with: range)
    }

    static func replace(_ regex: NSRegularExpression, in string: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: string, range: fullRange(of: string), withTemplate: template)
    }
}

private func appendDefinition(_ definitions: inout [DictionaryDefinition], pos: String, meanings: [String]) {
    if let last = definitions.last, last.pos == pos {
        definitions[definitions.count - 1] = DictionaryDefinition(pos: pos, meanings: last.meanings + meanings)
    } else {
        definitions.append(DictionaryDefinition(pos: pos, meanings: meanings))
    }
}

private func extractAudioLink(html: String, anchorId: String, base: String) -> String? {
    let escaped = NSRegularExpression.escapedPattern(for: anchorId)
    let patterns = [
        #"id="\#(escaped)"[^>]*data-mp3link="([^"]*)""#,
        #"data-mp3link="([^"]*)"[^>]*id="\#(escaped)""#,
    ]
    for pattern in patterns {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: BingRegex.fullRange(of: html)) else {
            continue
        }
        let raw = decodeHTMLEntities(BingRegex.group(match, 1, in: html))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { continue }
        return raw.hasPrefix("http") ? raw : "\(base)\(raw)"
    }
    return nil
}

func decodeHTMLEntities(_ raw: String) -> String {
    var result = raw
    // Decimal entities
    let decMatches = BingRegex.decimalEntity.matches(in: result, range: BingRegex.fullRange(of: result)).reversed()
    for m in decMatches {
        let ns = result as NSString
        let digits = ns.substring(with: m.range(at: 1))
        if let cp = UInt32(digits), let scalar = Unicode.Scalar(cp) {
            result = ns.replacingCharacters(in: m.range, with: String(scalar))
        }
    }
    // Hex entities
    let hexMatches = BingRegex.hexEntity.matches(in: result, range: BingRegex.fullRange(of: result)).reversed()
    for m in hexMatches {
        let ns = result as NSString
        let digits = ns.substring(with: m.range(at: 1))
        if let cp = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(cp) {
            result = ns.replacingCharacters(in: m.range, with: String(scalar))
        }
    }
    return result
        .replacingOccurrences(of: "&nbsp;", with: " ")
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&apos;", with: "'")
}

private func cleanPhonetic(_ raw: String) -> String {
    let decoded = decodeHTMLEntities(raw)
    let noBrackets = BingRegex.replace(BingRegex.phoneticJunk, in: decoded, with: "")
    let noPrefix = BingRegex.replace(BingRegex.phoneticPrefix, in: noBrackets, with: "")
    return BingRegex.replace(BingRegex.whitespace, in: noPrefix, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func stripTags(_ html: String) -> String {
    let noTags = BingRegex.replace(BingRegex.htmlTag, in: html, with: " ")
    let decoded = decodeHTMLEntities(noTags)
    return BingRegex.replace(BingRegex.whitespace, in: decoded, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
