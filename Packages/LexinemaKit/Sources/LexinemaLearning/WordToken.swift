import Foundation

/// A half-open character range `[start, end)` inside the original sentence.
public struct WordOccurrence: Sendable, Equatable, Hashable {
    public let start: Int
    public let end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// Slices the corresponding substring out of `sentence` using character offsets.
    public func substring(in sentence: String) -> String {
        guard start >= 0, end >= start else { return "" }
        let startIdx = sentence.index(sentence.startIndex, offsetBy: start, limitedBy: sentence.endIndex) ?? sentence.endIndex
        let endIdx = sentence.index(sentence.startIndex, offsetBy: end, limitedBy: sentence.endIndex) ?? sentence.endIndex
        return String(sentence[startIdx..<endIdx])
    }

    /// Converts character offsets to a `Range<String.Index>` inside `sentence`.
    public func range(in sentence: String) -> Range<String.Index>? {
        guard start >= 0, end >= start,
              let startIdx = sentence.index(sentence.startIndex, offsetBy: start, limitedBy: sentence.endIndex),
              let endIdx = sentence.index(sentence.startIndex, offsetBy: end, limitedBy: sentence.endIndex) else {
            return nil
        }
        return startIdx..<endIdx
    }
}

/// Subtitle word-token normalization and whole-word occurrence matching
/// (port of `lib/learning/word_token.dart`).
public enum WordToken {
    /// Common apostrophe variants (curly quotes, modifier letter apostrophe, fullwidth apostrophe).
    private static let apostropheScalars: Set<Unicode.Scalar> = [
        "\u{2018}", // ‘
        "\u{2019}", // ’
        "\u{02BC}", // ʼ
        "\u{FF07}", // ＇
    ]

    /// Normalizes a raw token into a lookup-/bookmark-/highlight-safe word.
    public static func normalize(_ raw: String) -> String {
        var filtered = ""
        filtered.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let normalized: Unicode.Scalar = apostropheScalars.contains(scalar) ? "'" : scalar
            if isAsciiLetter(normalized) || normalized == "'" || normalized == "-" {
                filtered.unicodeScalars.append(normalized)
            }
        }
        var start = filtered.startIndex
        var end = filtered.endIndex
        while start < end, filtered[start] == "'" || filtered[start] == "-" {
            start = filtered.index(after: start)
        }
        while end > start {
            let prev = filtered.index(before: end)
            if filtered[prev] == "'" || filtered[prev] == "-" {
                end = prev
            } else {
                break
            }
        }
        return String(filtered[start..<end])
    }

    /// Finds all whole-word occurrences of `word` inside `sentence` (case-insensitive).
    ///
    /// Curly apostrophes are normalized 1:1 to ASCII `'` before matching, so the returned
    /// character indices slice directly into the original `sentence`.
    public static func findOccurrences(in sentence: String, word: String) -> [WordOccurrence] {
        guard !sentence.isEmpty else { return [] }
        let need = normalize(word).lowercased()
        let needChars = Array(need)
        guard !needChars.isEmpty else { return [] }

        // Single-character replacement keeps character indices aligned 1:1 with `sentence`.
        let hayChars: [Character] = sentence.map { ch in
            if ch.unicodeScalars.count == 1,
               let scalar = ch.unicodeScalars.first,
               apostropheScalars.contains(scalar) {
                return "'"
            }
            return ch
        }
        guard needChars.count <= hayChars.count else { return [] }

        var occurrences: [WordOccurrence] = []
        var i = 0
        let limit = hayChars.count - needChars.count
        while i <= limit {
            if blocksLeft(hayChars, at: i) {
                i += 1
                continue
            }
            let end = i + needChars.count
            if blocksRight(hayChars, at: end) {
                i += 1
                continue
            }
            var matched = true
            for j in 0..<needChars.count {
                if asciiLowercased(hayChars[i + j]) != needChars[j] {
                    matched = false
                    break
                }
            }
            if matched {
                occurrences.append(WordOccurrence(start: i, end: end))
                i = end
            } else {
                i += 1
            }
        }
        return occurrences
    }

    private static func isAsciiLetter(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    private static func isAsciiLetter(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else { return false }
        return isAsciiLetter(s)
    }

    private static func isWordChar(_ ch: Character) -> Bool {
        isAsciiLetter(ch) || ch == "-"
    }

    private static func blocksLeft(_ chars: [Character], at index: Int) -> Bool {
        guard index > 0 else { return false }
        let prev = chars[index - 1]
        if isWordChar(prev) { return true }
        // Internal apostrophe (e.g. `O'Brien`): apostrophe preceded by a letter stays inside the word.
        if prev == "'", index >= 2, isAsciiLetter(chars[index - 2]) {
            return true
        }
        return false
    }

    private static func blocksRight(_ chars: [Character], at end: Int) -> Bool {
        guard end < chars.count else { return false }
        let next = chars[end]
        if isWordChar(next) { return true }
        // Internal apostrophe (e.g. `don't`, `O'Brien's`): apostrophe followed by a letter stays inside the word.
        if next == "'", end + 1 < chars.count, isAsciiLetter(chars[end + 1]) {
            return true
        }
        return false
    }

    private static func asciiLowercased(_ ch: Character) -> Character {
        guard let ascii = ch.asciiValue, ascii >= 0x41, ascii <= 0x5A else { return ch }
        return Character(UnicodeScalar(ascii + 32))
    }
}

/// Top-level convenience wrapper matching `normalizeWordToken` in Dart.
public func normalizeWordToken(_ raw: String) -> String {
    WordToken.normalize(raw)
}

/// Top-level convenience wrapper matching `findWordOccurrences` in Dart.
public func findWordOccurrences(in sentence: String, word: String) -> [WordOccurrence] {
    WordToken.findOccurrences(in: sentence, word: word)
}
