import Foundation
import LexinemaCore

/// Metadata for one embedded text subtitle track inside a Matroska/MKV container.
public struct IndexedSubtitleTrack: Sendable, Equatable, Hashable {
    public static let utf8Codec = "S_TEXT/UTF8"
    public static let assCodec = "S_TEXT/ASS"
    public static let ssaCodec = "S_TEXT/SSA"
    public static let vttCodec = "S_TEXT/WEBVTT"

    public let trackNumber: Int
    public let subtitleOrdinal: Int
    public let codecId: String
    public let language: String?
    public let languageIetf: String?
    public let name: String?
    public let isDefault: Bool
    public let isForced: Bool

    public init(
        trackNumber: Int,
        subtitleOrdinal: Int,
        codecId: String,
        language: String? = nil,
        languageIetf: String? = nil,
        name: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false
    ) {
        self.trackNumber = trackNumber
        self.subtitleOrdinal = subtitleOrdinal
        self.codecId = codecId
        self.language = language
        self.languageIetf = languageIetf
        self.name = name
        self.isDefault = isDefault
        self.isForced = isForced
    }

    public var isTextSubtitleCodec: Bool {
        codecId == Self.utf8Codec
            || codecId == Self.assCodec
            || codecId == Self.ssaCodec
            || codecId == Self.vttCodec
    }

    public var label: String {
        var parts: [String] = []
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let languageIetf, !languageIetf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(languageIetf.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let language, !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(language.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        return S.subtitleTrackN(index: "\(subtitleOrdinal + 1)")
    }
}

/// Sorted cue collection sampled or extracted from an embedded subtitle track.
public struct IndexedSubtitleCues: Sendable, Equatable {
    public let track: IndexedSubtitleTrack
    public let cues: [SubtitleCue]

    public init(track: IndexedSubtitleTrack, cues: [SubtitleCue]) {
        self.track = track
        self.cues = cues.sorted { $0.start < $1.start }
    }

    public static func fromAss(track: IndexedSubtitleTrack, assText: String) -> IndexedSubtitleCues {
        IndexedSubtitleCues(track: track, cues: SubtitleParsers.parseAss(assText))
    }

    public static func sampled(track: IndexedSubtitleTrack, parsed: [SubtitleCue]) -> IndexedSubtitleCues {
        IndexedSubtitleCues(track: track, cues: parsed)
    }

    public var isEmpty: Bool { cues.isEmpty }

    public func cueAt(positionMs: Int) -> SubtitleCue? {
        SubtitleParsers.cueAt(cues, positionMs: positionMs)
    }

    public func cueAt(positionSeconds: TimeInterval) -> SubtitleCue? {
        SubtitleParsers.cueAt(cues, positionSeconds: positionSeconds)
    }
}
