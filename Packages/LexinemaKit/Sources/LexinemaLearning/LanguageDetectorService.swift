import Foundation
import LexinemaCore
import NaturalLanguage

/// Contract error thrown when language detection cannot determine a language.
public struct LanguageDetectorError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String = LanguageDetectorService.detectionFailed) {
        self.message = message
    }

    public var description: String { message }
}

/// One candidate language hypothesis from `NLLanguageRecognizer`.
public struct LanguageHypothesis: Sendable, Equatable, Hashable {
    public let language: String
    public let confidence: Double

    public init(language: String, confidence: Double) {
        self.language = language
        self.confidence = confidence
    }
}

/// Detailed result of native `NLLanguageRecognizer` detection.
public struct LanguageDetectionResult: Sendable, Equatable {
    public let language: String
    public let confidence: Double
    public let hypotheses: [LanguageHypothesis]

    public init(language: String, confidence: Double, hypotheses: [LanguageHypothesis]) {
        self.language = language
        self.confidence = confidence
        self.hypotheses = hypotheses
    }
}

/// Native language detector backed directly by `NaturalLanguage.NLLanguageRecognizer`
/// (replaces Flutter `lexinema/language_detector` MethodChannel).
public final class LanguageDetectorService: Sendable {
    public static let subsystem = "lexinema.learning"
    public static let detectionFailed = "Language detection failed"

    public init() {}

    /// Runs `NLLanguageRecognizer` and returns the dominant language plus up to 3 hypotheses.
    /// Throws `LanguageDetectorError("Language detection failed")` on empty input or no result.
    public func detectDetailed(_ text: String) throws -> LanguageDetectionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LanguageDetectorError(Self.detectionFailed)
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let dominant = recognizer.dominantLanguage else {
            throw LanguageDetectorError(Self.detectionFailed)
        }
        let rawHypotheses = recognizer.languageHypotheses(withMaximum: 3)
        let sorted = rawHypotheses
            .map { LanguageHypothesis(language: $0.key.rawValue, confidence: $0.value) }
            .sorted { $0.confidence > $1.confidence }
        return LanguageDetectionResult(
            language: dominant.rawValue,
            confidence: rawHypotheses[dominant] ?? 0.0,
            hypotheses: sorted
        )
    }

    /// Detects and normalizes a text's primary language to an app BCP-47 tag
    /// (`zh-CN`, `zh-TW`, `en`, `ja`, `ko`, ...). Falls back to script heuristics
    /// when `NLLanguageRecognizer` returns no result.
    public func detect(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let detailed = try detectDetailed(trimmed)
            if let normalized = Self.normalizeDetectedLanguage(detailed.language) {
                return normalized
            }
            AppLog.w(Self.subsystem, Self.detectionFailed)
            return Self.heuristicLanguage(trimmed)
        } catch {
            AppLog.w(Self.subsystem, "\(Self.detectionFailed): \(error)")
            return Self.heuristicLanguage(trimmed)
        }
    }

    /// Normalizes raw `NLLanguage` / ISO 639-2/B codes into app BCP-47 tags.
    public static func normalizeDetectedLanguage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !value.isEmpty else { return nil }

        let aliases: [String: String] = [
            "eng": "en",
            "chi": "zh-CN",
            "zho": "zh-CN",
            "jpn": "ja",
            "kor": "ko",
            "fra": "fr",
            "fre": "fr",
            "deu": "de",
            "ger": "de",
            "spa": "es",
            "rus": "ru",
            "por": "pt",
            "ita": "it",
            "ara": "ar",
            "heb": "he",
            "tha": "th",
        ]
        if let mapped = aliases[value] { return mapped }
        if value.hasPrefix("zh") {
            let isTrad = value.contains("hant")
                || value == "zh-tw"
                || value == "zh-hk"
                || value == "zh-mo"
                || value.contains("cht")
            return isTrad ? "zh-TW" : "zh-CN"
        }
        if value.hasPrefix("en") { return "en" }
        if value.hasPrefix("ja") { return "ja" }
        if value.hasPrefix("ko") { return "ko" }
        let primary = value.split(separator: "-").first.map(String.init) ?? ""
        return primary.isEmpty ? nil : primary
    }

    /// Script-based heuristic fallback when `NLLanguageRecognizer` cannot decide.
    public static func heuristicLanguage(_ text: String) -> String? {
        var han = 0, hira = 0, kata = 0, hangul = 0
        var cyrillic = 0, arabic = 0, hebrew = 0, thai = 0, latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x4E00 && v <= 0x9FFF {
                han += 1
            } else if v >= 0x3040 && v <= 0x309F {
                hira += 1
            } else if v >= 0x30A0 && v <= 0x30FF {
                kata += 1
            } else if v >= 0xAC00 && v <= 0xD7AF {
                hangul += 1
            } else if v >= 0x0400 && v <= 0x04FF {
                cyrillic += 1
            } else if v >= 0x0600 && v <= 0x06FF {
                arabic += 1
            } else if v >= 0x0590 && v <= 0x05FF {
                hebrew += 1
            } else if v >= 0x0E00 && v <= 0x0E7F {
                thai += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0xC0 {
                latin += 1
            }
        }
        let kana = hira + kata
        if kana > 0 && Double(kana) >= Double(han) * 0.1 { return "ja" }
        if hangul > 0 && Double(hangul) >= Double(han) * 0.5 { return "ko" }
        if han > 0 && han >= kana { return "zh-CN" }
        if cyrillic > latin { return "ru" }
        if arabic > latin { return "ar" }
        if hebrew > latin { return "he" }
        if thai > latin { return "th" }
        if latin > 0 { return "en" }
        if han > 0 { return "zh-CN" }
        return nil
    }
}
