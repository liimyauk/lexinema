import Foundation
import LexinemaCore

/// Result of automatic subtitle track selection.
public struct SubtitleChoice: Sendable, Equatable {
    public let track: MPVTrack
    public let ordinal: Int

    public init(track: MPVTrack, ordinal: Int) {
        self.track = track
        self.ordinal = ordinal
    }
}

/// Language-preference-based track selection helpers
/// (port of `lib/playback/subtitle_preference.dart`).
public enum SubtitlePreference {
    /// Filters out pseudo tracks (`auto` / `no`) and returns real audio tracks.
    public static func realAudioTracks(from tracks: [MPVTrack]) -> [MPVTrack] {
        tracks.filter { $0.kind == .audio && $0.id > 0 }
    }

    /// Filters out pseudo tracks (`auto` / `no`) and returns real subtitle tracks.
    public static func realSubtitleTracks(from tracks: [MPVTrack]) -> [MPVTrack] {
        tracks.filter { $0.kind == .subtitle && $0.id > 0 }
    }

    /// Picks a subtitle track matching `preferred` language.
    ///
    /// Pass 1 requires exact language family AND Chinese script/region (`zh-CN` ↔ `zh-Hans`).
    /// Pass 2 falls back to matching language family alone.
    public static func pickSubtitleTrack(
        tracks: [MPVTrack],
        preferred: SubtitleLanguage,
        cachedLanguages: ((MPVTrack) -> [String])? = nil
    ) -> SubtitleChoice? {
        guard preferred != .auto, !tracks.isEmpty else { return nil }

        let preferredCode = preferred.wire
        let family = languageFamily(preferredCode)
        let script = languageScript(preferredCode)

        // Pass 1: exact family + script match (when script applies).
        if let script {
            for (index, track) in tracks.enumerated() {
                for tag in tags(for: track, cachedLanguages: cachedLanguages) {
                    if languageFamily(tag) == family && languageScript(tag) == script {
                        return SubtitleChoice(track: track, ordinal: index)
                    }
                }
            }
        }

        // Pass 2: language family match.
        for (index, track) in tracks.enumerated() {
            for tag in tags(for: track, cachedLanguages: cachedLanguages) {
                if languageFamily(tag) == family {
                    return SubtitleChoice(track: track, ordinal: index)
                }
            }
        }
        return nil
    }

    /// Extracts canonical language family (`zh-Hans-CN`/`chi` -> `zh`, `eng`/`en-US` -> `en`).
    public static func languageFamily(_ tag: String?) -> String? {
        guard let tag else { return nil }
        let normalized = normalize(tag)
        guard !normalized.isEmpty else { return nil }
        let primary = normalized.split(separator: "-").first.map(String.init) ?? ""
        switch primary {
        case "zh", "chi", "zho": return "zh"
        case "en", "eng": return "en"
        case "ja", "jp", "jpn": return "ja"
        case "ko", "kr", "kor": return "ko"
        default: return primary.isEmpty ? nil : primary
        }
    }

    /// Extracts Chinese script marker (`hans` or `hant`); nil for non-Chinese tags.
    public static func languageScript(_ tag: String?) -> String? {
        guard let tag, languageFamily(tag) == "zh" else { return nil }
        let parts = normalize(tag).split(separator: "-").dropFirst()
        for part in parts {
            switch part {
            case "hans", "cn", "sg", "chs": return "hans"
            case "hant", "tw", "hk", "mo", "cht": return "hant"
            default: continue
            }
        }
        return nil
    }

    /// Infers unambiguous language tags from a track title when language metadata is absent.
    public static func detectLanguages(fromTitle title: String?) -> [String] {
        guard let title, !title.isEmpty else { return [] }
        let lower = title.lowercased()
        let rules: [(String, [String])] = [
            ("zh-CN", ["简体", "简中", "chs", "chi", "zh-cn", "zh-hans"]),
            ("zh-TW", ["繁體", "繁体", "繁中", "cht", "zh-tw", "zh-hant"]),
            ("en", ["english", "eng", "英文", "英语", "en-us", "en-gb"]),
            ("ja", ["日本語", "日语", "jpn", "japanese", "ja-jp"]),
            ("ko", ["한국어", "韩语", "韓語", "kor", "korean", "ko-kr"]),
        ]
        var hits: [String] = []
        for (wire, keywords) in rules {
            if keywords.contains(where: { lower.contains($0) }) {
                hits.append(wire)
            }
        }
        return hits
    }

    private static func tags(
        for track: MPVTrack,
        cachedLanguages: ((MPVTrack) -> [String])?
    ) -> [String] {
        var result: [String] = []
        if let lang = track.lang?.trimmingCharacters(in: .whitespacesAndNewlines), !lang.isEmpty {
            result.append(lang)
        }
        if let cached = cachedLanguages?(track) {
            result.append(contentsOf: cached)
        }
        if result.isEmpty {
            result.append(contentsOf: detectLanguages(fromTitle: track.title))
        }
        return result
    }

    private static func normalize(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "")
    }
}
