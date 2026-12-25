import Foundation

// MARK: - App settings models
//
// Faithful Swift port of `lib/models/app_settings.dart`. Every enum keeps the
// exact `wire` value written to `NSUserDefaults` and the localised `label`
// shown in the settings window; the labels follow `S.currentLanguage` so the
// UI reacts to `S.useLanguage(_:)` without a restart.

/// Interface language (General → Appearance → Language).
public enum AppLanguage: String, Sendable, CaseIterable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-CN"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .system: return S.followSystem
        case .english: return S.languageEnglish
        case .simplifiedChinese: return S.languageChinese
        }
    }

    public static func fromWire(_ value: String?) -> AppLanguage {
        guard let value, let hit = AppLanguage(rawValue: value) else { return .system }
        return hit
    }
}

/// Theme (General → Appearance → Theme).
public enum AppThemeMode: String, Sendable, CaseIterable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .system: return S.followSystem
        case .light: return S.themeLight
        case .dark: return S.themeDark
        }
    }

    public static func fromWire(_ value: String?) -> AppThemeMode {
        guard let value, let hit = AppThemeMode(rawValue: value) else { return .system }
        return hit
    }
}

/// Accent colour (General → Appearance → Accent, six swatches).
public enum AccentColor: String, Sendable, CaseIterable {
    case blue = "blue"
    case purple = "purple"
    case pink = "pink"
    case red = "red"
    case orange = "orange"
    case green = "green"

    public var wire: String { rawValue }

    /// 32-bit ARGB value, identical to the Dart `argb` constants.
    public var argb: UInt32 {
        switch self {
        case .blue: return 0xFF0A84FF
        case .purple: return 0xFFBF5AF2
        case .pink: return 0xFFFF375F
        case .red: return 0xFFFF453A
        case .orange: return 0xFFFF9F0A
        case .green: return 0xFF32D74B
        }
    }

    public var label: String {
        switch self {
        case .blue: return S.accentBlue
        case .purple: return S.accentPurple
        case .pink: return S.accentPink
        case .red: return S.accentRed
        case .orange: return S.accentOrange
        case .green: return S.accentGreen
        }
    }

    public static func fromWire(_ value: String?) -> AccentColor {
        guard let value, let hit = AccentColor(rawValue: value) else { return .blue }
        return hit
    }
}

/// Playback mode (`settings.player.playbackMode`).
///
/// The four wire values are the ones measured on the original 1.1.1 build:
/// `sequential`, `single`, `repeatOne`, `repeatAll`. The early-clone inferred
/// spellings (`singleOnce` / `singleLoop` / `listLoop`) are accepted on read
/// only — writes always use the measured wire values.
public enum PlaybackMode: String, Sendable, CaseIterable {
    case sequential = "sequential"
    case singleOnce = "single"
    case singleLoop = "repeatOne"
    case listLoop = "repeatAll"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .sequential: return S.playbackSequential
        case .listLoop: return S.playbackListLoop
        case .singleLoop: return S.playbackSingleLoop
        case .singleOnce: return S.playbackSingleOnce
        }
    }

    /// Read compatibility for the early-clone inferred values.
    public static func fromWire(_ value: String?) -> PlaybackMode {
        switch value {
        case "singleOnce": return .singleOnce
        case "singleLoop": return .singleLoop
        case "listLoop": return .listLoop
        case let v?:
            if let hit = PlaybackMode(rawValue: v) { return hit }
            return .sequential
        case nil:
            return .sequential
        }
    }
}

/// Player cache mode (`settings.player.cacheMode`).
public enum PlayerCacheMode: String, Sendable, CaseIterable {
    case followLearning = "followLearning"
    case always = "always"
    case off = "off"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .followLearning: return S.cacheFollowLearning
        case .always: return S.cacheAlways
        case .off: return S.cacheOff
        }
    }

    public static func fromWire(_ value: String?) -> PlayerCacheMode {
        guard let value, let hit = PlayerCacheMode(rawValue: value) else { return .followLearning }
        return hit
    }
}

/// Learner subtitle style (`settings.learning.subtitleStyle`, a single JSON
/// string with a fixed key order).
///
/// ```text
/// {"originalColor":4292401368,"originalSize":20,"originalWeight":400,
///  "translationColor":4294967295,"translationSize":23,"translationWeight":500,
///  "backgroundColor":4278190080,"backgroundOpacity":0.55}
/// ```
public struct SubtitleStyle: Sendable, Equatable, Hashable {
    public var originalColor: UInt32
    public var originalSize: Int
    public var originalWeight: Int
    public var translationColor: UInt32
    public var translationSize: Int
    public var translationWeight: Int
    public var backgroundColor: UInt32
    public var backgroundOpacity: Double

    public init(
        originalColor: UInt32,
        originalSize: Int,
        originalWeight: Int,
        translationColor: UInt32,
        translationSize: Int,
        translationWeight: Int,
        backgroundColor: UInt32,
        backgroundOpacity: Double
    ) {
        self.originalColor = originalColor
        self.originalSize = originalSize
        self.originalWeight = originalWeight
        self.translationColor = translationColor
        self.translationSize = translationSize
        self.translationWeight = translationWeight
        self.backgroundColor = backgroundColor
        self.backgroundOpacity = backgroundOpacity
    }

    /// Measured defaults domain values; also the "reset to defaults" target.
    public static let fallback = SubtitleStyle(
        originalColor: 0xFFD8D8D8,
        originalSize: 20,
        originalWeight: 400,
        translationColor: 0xFFFFFFFF,
        translationSize: 23,
        translationWeight: 500,
        backgroundColor: 0xFF000000,
        backgroundOpacity: 0.55
    )

    public static let minFontSize = 10
    public static let maxFontSize = 48
    public static let fontWeightOptions: [Int] = [100, 200, 300, 400, 500, 600, 700, 800, 900]
    public static let colorOptions: [UInt32] = [0xFFFFFFFF, 0xFFD8D8D8, 0xFFFFD60A, 0xFF0A84FF, 0xFF32D74B, 0xFFBF5AF2]
    public static let backgroundOptions: [UInt32] = [0xFF000000, 0xFF1B1B1D, 0xFFFFFFFF, 0xFF0A84FF, 0xFFBF5AF2, 0xFF32D74B]

    /// Fixed key order, identical to the Dart `toJson()` map literal.
    public func toJson() -> [String: Any] {
        [
            "originalColor": Int(originalColor),
            "originalSize": originalSize,
            "originalWeight": originalWeight,
            "translationColor": Int(translationColor),
            "translationSize": translationSize,
            "translationWeight": translationWeight,
            "backgroundColor": Int(backgroundColor),
            "backgroundOpacity": backgroundOpacity,
        ]
    }

    /// Encoded JSON with the fixed key order (hand built so the order is stable
    /// regardless of dictionary hashing).
    public func encode() -> String {
        var out = "{"
        out += "\"originalColor\":\(originalColor),"
        out += "\"originalSize\":\(originalSize),"
        out += "\"originalWeight\":\(originalWeight),"
        out += "\"translationColor\":\(translationColor),"
        out += "\"translationSize\":\(translationSize),"
        out += "\"translationWeight\":\(translationWeight),"
        out += "\"backgroundColor\":\(backgroundColor),"
        out += "\"backgroundOpacity\":\(JSONNumber.string(backgroundOpacity))"
        out += "}"
        return out
    }

    /// Lenient JSON object decode: missing fields / stringified numbers fall
    /// back per field (never throws).
    public static func fromJson(_ json: [String: Any]) -> SubtitleStyle {
        func intOf(_ key: String, _ fallback: UInt32) -> UInt32 {
            guard let value = json[key] else { return fallback }
            if let n = value as? NSNumber, !isCFBoolean(n) { return UInt32(truncatingIfNeeded: n.int64Value) }
            if let s = value as? String, let parsed = UInt32(s) { return parsed }
            return fallback
        }
        func intOfSigned(_ key: String, _ fallback: Int) -> Int {
            guard let value = json[key] else { return fallback }
            if let n = value as? NSNumber, !isCFBoolean(n) { return n.intValue }
            if let s = value as? String, let parsed = Int(s) { return parsed }
            return fallback
        }
        func doubleOf(_ key: String, _ fallback: Double) -> Double {
            guard let value = json[key] else { return fallback }
            if let n = value as? NSNumber, !isCFBoolean(n) { return n.doubleValue }
            if let s = value as? String, let parsed = Double(s) { return parsed }
            return fallback
        }
        return SubtitleStyle(
            originalColor: intOf("originalColor", fallback.originalColor),
            originalSize: intOfSigned("originalSize", fallback.originalSize),
            originalWeight: intOfSigned("originalWeight", fallback.originalWeight),
            translationColor: intOf("translationColor", fallback.translationColor),
            translationSize: intOfSigned("translationSize", fallback.translationSize),
            translationWeight: intOfSigned("translationWeight", fallback.translationWeight),
            backgroundColor: intOf("backgroundColor", fallback.backgroundColor),
            backgroundOpacity: doubleOf("backgroundOpacity", fallback.backgroundOpacity)
        )
    }

    /// Decode the persisted string; empty / corrupt input falls back to
    /// `.fallback` without throwing.
    public static func decode(_ raw: String?) -> SubtitleStyle {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .fallback
        }
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let map = object as? [String: Any] else {
            return .fallback
        }
        return fromJson(map)
    }

    public func copyWith(
        originalColor: UInt32? = nil,
        originalSize: Int? = nil,
        originalWeight: Int? = nil,
        translationColor: UInt32? = nil,
        translationSize: Int? = nil,
        translationWeight: Int? = nil,
        backgroundColor: UInt32? = nil,
        backgroundOpacity: Double? = nil
    ) -> SubtitleStyle {
        SubtitleStyle(
            originalColor: originalColor ?? self.originalColor,
            originalSize: originalSize ?? self.originalSize,
            originalWeight: originalWeight ?? self.originalWeight,
            translationColor: translationColor ?? self.translationColor,
            translationSize: translationSize ?? self.translationSize,
            translationWeight: translationWeight ?? self.translationWeight,
            backgroundColor: backgroundColor ?? self.backgroundColor,
            backgroundOpacity: backgroundOpacity ?? self.backgroundOpacity
        )
    }
}

/// Subtitle language (`settings.subtitles.preferredLanguage` / `searchLanguage`).
public enum SubtitleLanguage: String, Sendable, CaseIterable {
    case auto = "auto"
    case simplifiedChinese = "zh-CN"
    case traditionalChinese = "zh-TW"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return S.subtitleAuto
        case .simplifiedChinese: return S.subtitleChineseSimplified
        case .traditionalChinese: return S.subtitleChineseTraditional
        case .english: return S.languageEnglish
        case .japanese: return S.subtitleJapanese
        case .korean: return S.subtitleKorean
        }
    }

    public static func fromWire(_ value: String?) -> SubtitleLanguage {
        guard let value, let hit = SubtitleLanguage(rawValue: value) else { return .auto }
        return hit
    }
}

/// App-wide proxy mode (`settings.proxy.mode`).
public enum ProxyMode: String, Sendable, CaseIterable {
    case system = "system"
    case custom = "custom"
    case off = "off"

    public var wire: String { rawValue }

    public var label: String {
        switch self {
        case .system: return S.currentLanguage == .simplifiedChinese ? "系统代理" : "System Proxy"
        case .custom: return S.currentLanguage == .simplifiedChinese ? "自定义代理" : "Custom Proxy"
        case .off: return S.currentLanguage == .simplifiedChinese ? "关闭代理" : "Proxy Off"
        }
    }

    /// `legacyEnabled` carries the 1.2.0 `settings.proxy.enabled` bool for the
    /// upgrade path (no `settings.proxy.mode` key yet).
    public static func fromWire(_ value: String?, legacyEnabled: Bool = false) -> ProxyMode {
        guard let value, !value.isEmpty else { return legacyEnabled ? .custom : .system }
        return ProxyMode(rawValue: value) ?? .system
    }
}

/// Per-source proxy override (Follow app / System / Custom / Off).
public enum SourceProxyMode: String, Sendable, CaseIterable {
    case follow = "follow"
    case system = "system"
    case custom = "custom"
    case off = "off"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .follow: return zh ? "跟随应用设置" : "Follow App"
        case .system: return zh ? "系统代理" : "System Proxy"
        case .custom: return zh ? "自定义代理" : "Custom Proxy"
        case .off: return zh ? "关闭代理" : "Proxy Off"
        }
    }

    public static func fromWire(_ value: String?) -> SourceProxyMode {
        guard let value, let hit = SourceProxyMode(rawValue: value) else { return .follow }
        return hit
    }
}

/// Interface style (`settings.appearance.style`, 1.3.0).
public enum InterfaceStyle: String, Sendable, CaseIterable {
    case liquidGlass = "liquidGlass"
    case frostedGlass = "frostedGlass"
    case classic = "classic"

    public var wire: String { rawValue }

    public var label: String {
        let zh = S.currentLanguage == .simplifiedChinese
        switch self {
        case .liquidGlass: return zh ? "液态玻璃" : "Liquid Glass"
        case .frostedGlass: return zh ? "毛玻璃" : "Frosted Glass"
        case .classic: return zh ? "经典简约" : "Classic"
        }
    }

    public static func fromWire(_ value: String?) -> InterfaceStyle {
        guard let value, let hit = InterfaceStyle(rawValue: value) else { return .liquidGlass }
        return hit
    }
}

/// Bytes → the original "General → Storage" usage text (`22.1 MB` / `10.6 KB`).
/// Base 1024, one decimal place.
public func formatBytes(_ bytes: Int) -> String {
    if bytes >= 1024 * 1024 * 1024 {
        return String(format: "%.1f GB", Double(bytes) / 1024 / 1024 / 1024)
    }
    if bytes >= 1024 * 1024 {
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }
    if bytes >= 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }
    return "\(bytes) B"
}

// MARK: - JSON number formatting

/// JSON scalar formatting shared by the fixed-key-order encoders.
///
/// Dart's `jsonEncode` prints whole doubles as `720.0` and non-whole doubles
/// in their shortest round-trip form; we reproduce that so the persisted
/// strings stay byte-compatible with the Dart app.
public enum JSONNumber {
    /// Whole doubles keep a `.0` suffix (`720.0`), everything else is shortest
    /// round-trip (`0.55`).
    public static func string(_ value: Double) -> String {
        if value.isNaN || value.isInfinite { return "0.0" }
        if value == value.rounded() && abs(value) < 1e15 {
            return String(format: "%.1f", value)
        }
        return shortestString(value)
    }

    /// Shortest round-trip decimal form (used where Dart prints a double as-is).
    static func shortestString(_ value: Double) -> String {
        var text = "\(value)"
        // Swift's `"\(double)"` can leave a trailing `.0` for whole values and
        // may print `1e-05` style exponents; normalise to a plain decimal when
        // the magnitude is ordinary.
        if text.contains("e") || text.contains("E") {
            text = String(format: "%.17g", value)
        }
        return text
    }
}
