import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaPlayback

/// Summary of subtitle track language detection across a Matroska container
/// (port of `lib/learning/subtitle_language.dart`).
public struct DetectedSubtitleLanguages: Sendable, Equatable {
    /// Matroska track number -> normalized BCP-47 language tags.
    public let byTrackNumber: [Int: [String]]
    /// Number of tracks that required active detection in this pass.
    public let detectedCount: Int
    /// Number of tracks that remain without a known language.
    public let remainingCount: Int
    /// Whether any track already had a language from metadata or cache.
    public let hadKnownLanguages: Bool

    public init(
        byTrackNumber: [Int: [String]],
        detectedCount: Int,
        remainingCount: Int,
        hadKnownLanguages: Bool
    ) {
        self.byTrackNumber = byTrackNumber
        self.detectedCount = detectedCount
        self.remainingCount = remainingCount
        self.hadKnownLanguages = hadKnownLanguages
    }
}

/// Cache key for embedded Matroska subtitle tracks inside `subtitle_track_languages`.
public func embeddedTrackKey(_ trackNumber: Int) -> String {
    "embedded:\(trackNumber)"
}

/// Samples unlabeled subtitle tracks, runs `LanguageDetectorService`, and persists results
/// in `SubtitleTrackLanguagesRepository`.
public func detectSubtitleTrackLanguages(
    index: MkvSubtitleIndex,
    detector: LanguageDetectorService = LanguageDetectorService(),
    cache: SubtitleTrackLanguagesRepository,
    sourceId: Int,
    remoteKey: String,
    learningEnabled: Bool = false,
    maxCues: Int = 12,
    maxChars: Int = 1200
) async -> DetectedSubtitleLanguages {
    var result: [Int: [String]] = [:]
    var detectedCount = 0
    var remaining = 0
    var hadKnown = false

    var unlabeledTracks: [IndexedSubtitleTrack] = []
    for track in index.tracks {
        let key = embeddedTrackKey(track.trackNumber)
        let known = knownLanguages(for: track)
        if !known.isEmpty {
            result[track.trackNumber] = known
            hadKnown = true
            continue
        }
        if let cached = cache.languages(sourceId, remoteKey, key), !cached.isEmpty {
            result[track.trackNumber] = cached
            hadKnown = true
            continue
        }
        unlabeledTracks.append(track)
    }

    if !unlabeledTracks.isEmpty {
        let sampledByTrack = await index.sampleCues(
            tracks: unlabeledTracks,
            maxCuesPerTrack: maxCues
        )
        for track in unlabeledTracks {
            let key = embeddedTrackKey(track.trackNumber)
            let sample = formatSampleText(
                cues: sampledByTrack[track.trackNumber] ?? [],
                maxCues: maxCues,
                maxChars: maxChars
            )
            var languages: [String] = []
            if !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let detected = detector.detect(sample), !detected.isEmpty {
                languages = [detected]
            }
            if languages.isEmpty {
                languages = SubtitlePreference.detectLanguages(fromTitle: track.name)
            }
            if languages.isEmpty {
                remaining += 1
                continue
            }

            result[track.trackNumber] = languages
            detectedCount += 1
            cache.save(sourceId, remoteKey, key, languages)
        }
    }

    if detectedCount > 0 {
        AppLog.i(LanguageDetectorService.subsystem, "Detected subtitle languages \(result)")
        if learningEnabled {
            let refined = (hadKnown || remaining > 0)
                ? "Learning plan refined after remaining language detection"
                : "Learning plan refined after language detection"
            AppLog.i(LanguageDetectorService.subsystem, refined)
        }
    }

    return DetectedSubtitleLanguages(
        byTrackNumber: result,
        detectedCount: detectedCount,
        remainingCount: remaining,
        hadKnownLanguages: hadKnown
    )
}

/// Checks whether a normalized language tag represents a learning source language (English).
public func isLearningSourceLanguage(_ tag: String?) -> Bool {
    SubtitlePreference.languageFamily(tag) == "en"
}

private func knownLanguages(for track: IndexedSubtitleTrack) -> [String] {
    for raw in [track.languageIetf, track.language] {
        if let normalized = LanguageDetectorService.normalizeDetectedLanguage(raw) {
            return [normalized]
        }
    }
    return []
}

private func formatSampleText(
    cues: [SubtitleCue],
    maxCues: Int,
    maxChars: Int
) -> String {
    var text = ""
    for cue in cues.prefix(maxCues) {
        if text.count >= maxChars { break }
        text += cue.text
        text += "\n"
    }
    if text.count <= maxChars { return text }
    return String(text.prefix(maxChars))
}
