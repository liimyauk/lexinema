import CLibMPV
import Foundation

/// One chapter entry from mpv's `chapter-list` property (port of `lib/playback/mpv_chapters.dart`).
public struct MpvChapter: Sendable, Equatable, Hashable {
    /// Start offset in seconds.
    public let start: TimeInterval
    /// Chapter title; empty when omitted by the container.
    public let title: String

    public init(start: TimeInterval, title: String = "") {
        self.start = start
        self.title = title
    }

    public var startMilliseconds: Int {
        Int((start * 1000).rounded())
    }
}

/// Parses mpv `chapter-list` node directly when available.
public func parseMpvChapters(node: mpv_node) -> [MpvChapter] {
    guard node.format == MPV_FORMAT_NODE_ARRAY, let listPtr = node.u.list else {
        return []
    }
    let list = listPtr.pointee
    let count = Int(list.num)
    guard count > 0, let values = list.values else { return [] }

    var chapters: [MpvChapter] = []
    chapters.reserveCapacity(count)

    for i in 0..<count {
        let entry = values[i]
        guard entry.format == MPV_FORMAT_NODE_MAP, let mapPtr = entry.u.list else { continue }
        let map = mapPtr.pointee
        let mCount = Int(map.num)
        guard mCount > 0, let keys = map.keys, let mValues = map.values else { continue }

        var title = ""
        var time: Double?
        for j in 0..<mCount {
            guard let keyC = keys[j] else { continue }
            let key = String(cString: keyC).lowercased()
            let val = mValues[j]
            if key == "title", val.format == MPV_FORMAT_STRING, let str = val.u.string {
                title = String(cString: str).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if key == "time" {
                switch val.format {
                case MPV_FORMAT_DOUBLE:
                    time = val.u.double_
                case MPV_FORMAT_INT64:
                    time = Double(val.u.int64)
                case MPV_FORMAT_STRING:
                    if let str = val.u.string {
                        time = Double(String(cString: str))
                    }
                default:
                    break
                }
            }
        }
        if let time, time.isFinite {
            chapters.append(MpvChapter(start: (time * 1000).rounded() / 1000, title: title))
        }
    }

    chapters.sort { $0.start < $1.start }
    return chapters
}

/// Parses mpv's string-serialized `chapter-list` property.
///
/// Tolerates both `=` and `:` separators, quoted/unquoted values, escaped quotes,
/// arbitrary key ordering, and out-of-order entries (always returns sorted by `start`).
public func parseMpvChapters(_ raw: String?) -> [MpvChapter] {
    guard let raw else { return [] }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text != "[]" else { return [] }

    var chapters: [MpvChapter] = []
    for body in extractMapBodies(from: text) {
        let fields = parseFields(in: body)
        guard let rawTime = fields["time"],
              let seconds = parseDouble(rawTime),
              seconds.isFinite else {
            continue
        }
        let title = fields["title"].map { unquote($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        chapters.append(MpvChapter(start: (seconds * 1000).rounded() / 1000, title: title))
    }
    chapters.sort { $0.start < $1.start }
    return chapters
}

private func extractMapBodies(from text: String) -> [String] {
    var result: [String] = []
    var depth = 0
    var startIndex: String.Index?
    var quote: Character?
    var i = text.startIndex

    while i < text.endIndex {
        let ch = text[i]
        if let q = quote {
            if ch == "\\" {
                let next = text.index(after: i)
                if next < text.endIndex {
                    i = text.index(after: next)
                    continue
                }
            } else if ch == q {
                quote = nil
            }
            i = text.index(after: i)
            continue
        }
        if ch == "\"" || ch == "'" {
            quote = ch
        } else if ch == "{" {
            if depth == 0 {
                startIndex = text.index(after: i)
            }
            depth += 1
        } else if ch == "}" {
            depth -= 1
            if depth == 0, let s = startIndex {
                result.append(String(text[s..<i]))
                startIndex = nil
            }
            if depth < 0 { depth = 0 }
        }
        i = text.index(after: i)
    }
    return result
}

private func parseFields(in body: String) -> [String: String] {
    var parts: [String] = []
    var current = ""
    var depth = 0
    var quote: Character?
    var i = body.startIndex

    while i < body.endIndex {
        let ch = body[i]
        if let q = quote {
            current.append(ch)
            if ch == "\\" {
                let next = body.index(after: i)
                if next < body.endIndex {
                    current.append(body[next])
                    i = body.index(after: next)
                    continue
                }
            } else if ch == q {
                quote = nil
            }
            i = body.index(after: i)
            continue
        }
        if ch == "\"" || ch == "'" {
            quote = ch
            current.append(ch)
        } else if ch == "{" || ch == "[" {
            depth += 1
            current.append(ch)
        } else if ch == "}" || ch == "]" {
            depth -= 1
            current.append(ch)
        } else if ch == "," && depth == 0 {
            parts.append(current)
            current = ""
        } else {
            current.append(ch)
        }
        i = body.index(after: i)
    }
    if !current.isEmpty {
        parts.append(current)
    }

    var fields: [String: String] = [:]
    for part in parts {
        guard let sepIdx = findSeparator(in: part), sepIdx > part.startIndex else { continue }
        let key = unquote(String(part[..<sepIdx]).trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        let val = String(part[part.index(after: sepIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            fields[key] = val
        }
    }
    return fields
}

private func findSeparator(in part: String) -> String.Index? {
    func scan(for target: Character) -> String.Index? {
        var quote: Character?
        var i = part.startIndex
        while i < part.endIndex {
            let ch = part[i]
            if let q = quote {
                if ch == "\\" {
                    let next = part.index(after: i)
                    if next < part.endIndex {
                        i = part.index(after: next)
                        continue
                    }
                } else if ch == q {
                    quote = nil
                }
                i = part.index(after: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == target {
                return i
            }
            i = part.index(after: i)
        }
        return nil
    }
    return scan(for: "=") ?? scan(for: ":")
}

private func parseDouble(_ raw: String) -> Double? {
    let text = unquote(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    return Double(text)
}

private func unquote(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.count >= 2 {
        let first = text.first!
        let last = text.last!
        if (first == "\"" && last == "\"") || (first == "'" && last == "'") {
            text.removeFirst()
            text.removeLast()
        }
    }
    return text
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\'", with: "'")
        .replacingOccurrences(of: "\\\\", with: "\\")
}
