import Foundation

/// One parsed subtitle cue (port of `lib/subtitles/subtitle_parsers.dart`).
public struct SubtitleCue: Sendable, Equatable, Hashable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
    /// Plain text stripped of HTML-style tags and ASS `\N` line breaks.
    ///
    /// Stored (computed once per cue) instead of re-running a regular expression on
    /// every read: overlay rendering and the learning list read this per frame/row.
    public let plainText: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
        self.plainText = Self.makePlainText(text)
    }

    public init(startMs: Int, endMs: Int, text: String) {
        self.start = TimeInterval(startMs) / 1000.0
        self.end = TimeInterval(endMs) / 1000.0
        self.text = text
        self.plainText = Self.makePlainText(text)
    }

    public var startMs: Int { Int((start * 1000).rounded()) }
    public var endMs: Int { Int((end * 1000).rounded()) }

    /// Derived purely from `text`, so `Equatable` / `Hashable` stay consistent with it.
    private static func makePlainText(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        // Fast path: no markup and no ASS escape → only trimming can change anything.
        if !text.contains("<") && !text.contains("\\") {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stripped = stripAngleTags(text)
        var out = String()
        out.reserveCapacity(stripped.utf8.count)
        var i = stripped.startIndex
        while i < stripped.endIndex {
            let ch = stripped[i]
            if ch == "\\" {
                let next = stripped.index(after: i)
                if next < stripped.endIndex {
                    let escaped = stripped[next]
                    if escaped == "N" || escaped == "n" {
                        out.append(" ")
                        i = stripped.index(after: next)
                        continue
                    }
                }
            }
            out.append(ch)
            i = stripped.index(after: i)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes `<...>` spans the same way `"<[^>]+>"` did: at least one inner character
    /// is required, and an unterminated `<` is kept verbatim.
    private static func stripAngleTags(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "<" {
                let innerStart = text.index(after: i)
                var j = innerStart
                var found = false
                while j < text.endIndex {
                    if text[j] == ">" { found = true; break }
                    j = text.index(after: j)
                }
                if found && j > innerStart {
                    i = text.index(after: j)
                    continue
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }
}

/// Subtitle parser namespace covering SRT, WebVTT, and ASS/SSA.
public enum SubtitleParsers {
    private static let srtTimestampRegex = try! NSRegularExpression(
        pattern: #"(?:(\d{1,2}):)?(\d{2}):(\d{2})([,.])(\d{1,3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})([,.])(\d{1,3})"#,
        options: []
    )
    private static let assTimeRegex = try! NSRegularExpression(
        pattern: #"(\d+):(\d+):(\d+)\.(\d+)"#,
        options: []
    )
    private static let digitsOnlyRegex = try! NSRegularExpression(
        pattern: #"^\d+$"#,
        options: []
    )

    /// Parses SRT (or WebVTT with a header) text into sorted subtitle cues.
    public static func parseSrt(_ raw: String) -> [SubtitleCue] {
        var body = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if body.hasPrefix("\u{FEFF}") {
            body.removeFirst()
        }
        if body.hasPrefix("WEBVTT") {
            if let nl = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: nl)...])
            } else {
                return []
            }
        }

        let nsBody = body as NSString
        let matches = srtTimestampRegex.matches(
            in: body,
            options: [],
            range: NSRange(location: 0, length: nsBody.length)
        )
        guard !matches.isEmpty else { return [] }

        var cues: [SubtitleCue] = []
        cues.reserveCapacity(matches.count)

        for i in 0..<matches.count {
            let m = matches[i]
            let start = parseClock(
                nsBody: nsBody,
                hourRange: m.range(at: 1),
                minRange: m.range(at: 2),
                secRange: m.range(at: 3),
                fracRange: m.range(at: 5)
            )
            let end = parseClock(
                nsBody: nsBody,
                hourRange: m.range(at: 6),
                minRange: m.range(at: 7),
                secRange: m.range(at: 8),
                fracRange: m.range(at: 10)
            )

            let textStart = m.range.location + m.range.length
            let textEnd = (i + 1 < matches.count) ? matches[i + 1].range.location : nsBody.length
            guard textEnd >= textStart else { continue }

            let segment = nsBody.substring(with: NSRange(location: textStart, length: textEnd - textStart))
            var lines = segment.components(separatedBy: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }

            if i + 1 < matches.count {
                if let last = lines.last, last.isEmpty {
                    lines.removeLast()
                }
                // Drop numeric SRT cue index immediately before next timestamp when separated by a blank line.
                if lines.count >= 3,
                   lines[lines.count - 2].isEmpty,
                   isDigitsOnly(lines[lines.count - 1]) {
                    lines.removeLast()
                }
            }

            let text = lines.filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty {
                cues.append(SubtitleCue(start: start, end: end, text: text))
            }
        }
        return cues
    }

    /// Parses WebVTT text (strips header and cue settings).
    public static func parseVtt(_ raw: String) -> [SubtitleCue] {
        var cleaned = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if cleaned.hasPrefix("\u{FEFF}") {
            cleaned.removeFirst()
        }
        // Strip NOTE blocks.
        let blocks = cleaned.components(separatedBy: "\n\n").filter { block in
            let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("WEBVTT") || trimmed.hasPrefix("STYLE") || trimmed.hasPrefix("REGION") {
                return false
            }
            if trimmed.hasPrefix("NOTE") && (trimmed.count == 4 || trimmed.dropFirst(4).first?.isWhitespace == true) {
                return false
            }
            return !trimmed.isEmpty
        }
        // Drop trailing WebVTT cue positioning settings on timestamp lines before handing to parseSrt.
        let normalized = blocks.joined(separator: "\n\n").components(separatedBy: "\n").map { line -> String in
            guard line.contains("-->") else { return line }
            let ns = line as NSString
            if let m = srtTimestampRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range)
            }
            return line
        }.joined(separator: "\n")
        return parseSrt(normalized)
    }

    /// Parses ASS / SSA `Dialogue:` lines, stripping `{...}` override tags and normalizing `\N`/`\n`.
    public static func parseAss(_ raw: String) -> [SubtitleCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []

        for line in normalized.components(separatedBy: "\n") {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            guard trimmedLine.hasPrefix("Dialogue:") else { continue }
            let afterPrefix = String(trimmedLine.dropFirst("Dialogue:".count))
            let parts = afterPrefix.components(separatedBy: ",")
            guard parts.count >= 10 else { continue }

            let start = parseAssTime(parts[1])
            let end = parseAssTime(parts[2])
            let rawText = parts.dropFirst(9).joined(separator: ",")
            let final = stripAssDialogueText(rawText)
            if !final.isEmpty {
                cues.append(SubtitleCue(start: start, end: end, text: final))
            }
        }
        return cues
    }

    /// Strips ASS `{...}` override blocks and normalizes `\N`/`\n` -> newline and `\h` -> space
    /// for a single dialogue payload without invoking `NSRegularExpression`.
    public static func stripAssDialogueText(_ rawText: String) -> String {
        guard !rawText.isEmpty else { return rawText }
        if !rawText.contains("{") && !rawText.contains("\\") {
            return rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var out = String()
        out.reserveCapacity(rawText.utf8.count)
        var i = rawText.startIndex
        while i < rawText.endIndex {
            let ch = rawText[i]
            if ch == "{" {
                if let close = rawText[rawText.index(after: i)...].firstIndex(of: "}") {
                    i = rawText.index(after: close)
                    continue
                }
            }
            if ch == "\\" {
                let next = rawText.index(after: i)
                if next < rawText.endIndex {
                    let escaped = rawText[next]
                    if escaped == "N" || escaped == "n" {
                        out.append("\n")
                        i = rawText.index(after: next)
                        continue
                    } else if escaped == "h" {
                        out.append(" ")
                        i = rawText.index(after: next)
                        continue
                    }
                }
            }
            out.append(ch)
            i = rawText.index(after: i)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Dispatches subtitle parsing by file extension or content sniffing.
    public static func parseSubtitle(path: String? = nil, content: String) -> [SubtitleCue] {
        if let path {
            let lower = path.lowercased()
            if lower.hasSuffix(".ass") || lower.hasSuffix(".ssa") {
                return parseAss(content)
            }
            if lower.hasSuffix(".vtt") {
                return parseVtt(content)
            }
            if lower.hasSuffix(".srt") {
                return parseSrt(content)
            }
        }
        let head = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("WEBVTT") { return parseVtt(content) }
        if head.contains("Dialogue:") { return parseAss(content) }
        return parseSrt(content)
    }

    /// Binary search for the active cue containing `positionSeconds`.
    public static func cueAt(_ cues: [SubtitleCue], positionSeconds: TimeInterval) -> SubtitleCue? {
        guard !cues.isEmpty else { return nil }
        var lo = 0
        var hi = cues.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let cue = cues[mid]
            if positionSeconds < cue.start {
                hi = mid - 1
            } else if positionSeconds > cue.end {
                lo = mid + 1
            } else {
                return cue
            }
        }
        return nil
    }

    /// Binary search for the active cue containing `positionMs`.
    public static func cueAt(_ cues: [SubtitleCue], positionMs: Int) -> SubtitleCue? {
        cueAt(cues, positionSeconds: TimeInterval(positionMs) / 1000.0)
    }

    // MARK: - Helpers

    private static func parseClock(
        nsBody: NSString,
        hourRange: NSRange,
        minRange: NSRange,
        secRange: NSRange,
        fracRange: NSRange
    ) -> TimeInterval {
        let h = hourRange.location != NSNotFound ? (Int(nsBody.substring(with: hourRange)) ?? 0) : 0
        let m = Int(nsBody.substring(with: minRange)) ?? 0
        let s = Int(nsBody.substring(with: secRange)) ?? 0
        let rawFrac = nsBody.substring(with: fracRange)
        let paddedFrac = rawFrac.padding(toLength: 3, withPad: "0", startingAt: 0)
        let ms = Int(paddedFrac.prefix(3)) ?? 0
        return TimeInterval(h * 3600 + m * 60 + s) + TimeInterval(ms) / 1000.0
    }

    private static func parseAssTime(_ raw: String) -> TimeInterval {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let ns = trimmed as NSString
        guard let m = assTimeRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else {
            return 0
        }
        let h = Int(ns.substring(with: m.range(at: 1))) ?? 0
        let min = Int(ns.substring(with: m.range(at: 2))) ?? 0
        let sec = Int(ns.substring(with: m.range(at: 3))) ?? 0
        let frac = ns.substring(with: m.range(at: 4))
        let padded = frac.padding(toLength: 3, withPad: "0", startingAt: 0)
        let ms = Int(padded.prefix(3)) ?? 0
        return TimeInterval(h * 3600 + min * 60 + sec) + TimeInterval(ms) / 1000.0
    }

    private static func isDigitsOnly(_ s: String) -> Bool {
        let ns = s as NSString
        return digitsOnlyRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) != nil
    }
}

// Top-level convenience wrappers matching the Dart API names.
public func parseSrt(_ raw: String) -> [SubtitleCue] { SubtitleParsers.parseSrt(raw) }
public func parseAss(_ raw: String) -> [SubtitleCue] { SubtitleParsers.parseAss(raw) }
public func parseVtt(_ raw: String) -> [SubtitleCue] { SubtitleParsers.parseVtt(raw) }
public func parseSubtitle(path: String? = nil, content: String) -> [SubtitleCue] {
    SubtitleParsers.parseSubtitle(path: path, content: content)
}
public func cueAt(_ cues: [SubtitleCue], positionMs: Int) -> SubtitleCue? {
    SubtitleParsers.cueAt(cues, positionMs: positionMs)
}
