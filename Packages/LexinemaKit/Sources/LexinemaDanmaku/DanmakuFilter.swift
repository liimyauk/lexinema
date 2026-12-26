import Foundation

/// Immutable snapshot of danmaku display and filter settings
/// (port of `DanmakuSettings` in `lib/danmaku/danmaku_filter.dart`).
public struct DanmakuSettings: Sendable, Equatable, Hashable {
    public var enabled: Bool
    public var fontSize: Int
    /// Opacity percentage (`0...100`).
    public var opacity: Int
    /// Display area percentage of viewport height (`25...100`).
    public var area: Int
    /// Speed multiplier (`0.5...2.0`; higher = shorter lifetime).
    public var speed: Double
    public var showScroll: Bool
    public var showTop: Bool
    public var showBottom: Bool
    public var showFixed: Bool
    public var showColored: Bool
    /// Script conversion (`true` = convert to Simplified locally).
    public var conversion: Bool
    /// Block rules (one per line; valid regex case-insensitive, invalid regex falls back to literal).
    public var blockRules: [String]
    /// Time offset in milliseconds (positive = delayed).
    public var offsetMs: Int

    public init(
        enabled: Bool = true,
        fontSize: Int = 25,
        opacity: Int = 100,
        area: Int = 100,
        speed: Double = 1.0,
        showScroll: Bool = true,
        showTop: Bool = true,
        showBottom: Bool = true,
        showFixed: Bool = true,
        showColored: Bool = true,
        conversion: Bool = false,
        blockRules: [String] = [],
        offsetMs: Int = 0
    ) {
        self.enabled = enabled
        self.fontSize = fontSize
        self.opacity = opacity
        self.area = area
        self.speed = speed
        self.showScroll = showScroll
        self.showTop = showTop
        self.showBottom = showBottom
        self.showFixed = showFixed
        self.showColored = showColored
        self.conversion = conversion
        self.blockRules = blockRules
        self.offsetMs = offsetMs
    }
}

/// Multi-dimensional danmaku filter (port of `lib/danmaku/danmaku_filter.dart`).
public final class DanmakuFilter: Sendable {
    /// Characters that make an `NSRegularExpression` treat a rule as a pattern.
    private static let regexMetacharacters: Set<Character> = [
        "\\", ".", "^", "$", "|", "?", "*", "+", "(", ")", "[", "]", "{", "}",
    ]

    public let settings: DanmakuSettings
    /// Rules with no regex metacharacter — matched as plain substrings.
    private let literalRules: [String]
    /// Rules that actually contain regex syntax (plus invalid regexes, escaped to literals).
    private let regexes: [NSRegularExpression]

    public init(settings: DanmakuSettings) {
        self.settings = settings
        var literals: [String] = []
        var compiled: [NSRegularExpression] = []
        for rawLine in settings.blockRules {
            let rule = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rule.isEmpty else { continue }
            if !rule.contains(where: { Self.regexMetacharacters.contains($0) }) {
                // A metacharacter-free rule matches the same substring as an
                // `.caseInsensitive` regex, without the ObjC `NSString` bridge per candidate.
                literals.append(rule)
                continue
            }
            if let regex = try? NSRegularExpression(pattern: rule, options: [.caseInsensitive]) {
                compiled.append(regex)
            } else {
                let escaped = NSRegularExpression.escapedPattern(for: rule)
                if let literal = try? NSRegularExpression(pattern: escaped, options: [.caseInsensitive]) {
                    compiled.append(literal)
                }
            }
        }
        self.literalRules = literals
        self.regexes = compiled
    }

    /// True when at least one block rule can reject a comment.
    var hasBlockRules: Bool { !literalRules.isEmpty || !regexes.isEmpty }

    public func accepts(_ comment: DanmakuComment) -> Bool {
        guard passesVisibility(comment) else { return false }
        return passesBlockRules(comment.text)
    }

    /// Cheap mode / colour toggles; never inspects the comment text.
    func passesVisibility(_ comment: DanmakuComment) -> Bool {
        if comment.isScroll && !settings.showScroll { return false }
        if comment.isTop && !settings.showTop { return false }
        if comment.isBottom && !settings.showBottom { return false }
        if comment.isFixed && !settings.showFixed { return false }
        if comment.isColored && !settings.showColored { return false }
        return true
    }

    /// Applies the block rules to an already script-converted text.
    func passesBlockRules(_ text: String) -> Bool {
        if !literalRules.isEmpty {
            for rule in literalRules where text.range(of: rule, options: .caseInsensitive) != nil {
                return false
            }
        }
        if !regexes.isEmpty {
            let range = NSRange(location: 0, length: (text as NSString).length)
            for regex in regexes where regex.firstMatch(in: text, range: range) != nil {
                return false
            }
        }
        return true
    }

    public func apply(_ comments: [DanmakuComment]) -> [DanmakuComment] {
        if !hasBlockRules {
            return comments.filter { passesVisibility($0) }
        }
        return comments.filter { accepts($0) }
    }
}
