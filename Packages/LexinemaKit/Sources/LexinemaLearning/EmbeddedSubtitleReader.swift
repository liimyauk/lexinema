import CLexinemaFrameGrabber
import Foundation
import LexinemaCore
import LexinemaPlayback

/// Error thrown when reading embedded subtitle cues fails.
public struct EmbeddedSubtitleError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }

    public static func none() -> EmbeddedSubtitleError {
        EmbeddedSubtitleError("no embedded subtitle track")
    }
}

/// Injectable ASS subtitle extraction closure (defaults to `CLexinemaFrameGrabber`).
public typealias NativeSubtitleExtractor = @Sendable (
    _ path: String,
    _ trackOrdinal: Int,
    _ timeoutMs: Int
) throws -> String

/// Two-tier embedded subtitle reader (port of `lib/learning/embedded_subtitle_reader.dart`).
///
/// 1. For Matroska containers (`.mkv`, `.mka`, `.webm`, `.mks`), enumerates text tracks
///    via `MkvSubtitleIndex` and optionally refines languages via `resolveTrackLanguages`.
/// 2. Primary path: runs `CLexinemaFrameGrabber`'s `lex_subtitle_extract` on a detached task
///    and parses the returned ASS document via `IndexedSubtitleCues.fromAss`.
/// 3. Fallback path: samples cues directly from Matroska clusters via `MkvSubtitleIndex.sampleCues`.
public final class EmbeddedSubtitleReader: Sendable {
    public static let subsystem = "lexinema.subtitles"

    private static let syntheticTrack = IndexedSubtitleTrack(
        trackNumber: 0,
        subtitleOrdinal: 0,
        codecId: IndexedSubtitleTrack.utf8Codec
    )

    public let timeoutMs: Int
    private let extractor: NativeSubtitleExtractor

    public init(
        timeoutMs: Int = 10_000,
        extractor: NativeSubtitleExtractor? = nil
    ) {
        self.timeoutMs = timeoutMs
        self.extractor = extractor ?? { path, trackOrdinal, timeout in
            try FrameGrabberBridge.extractSubtitleASS(
                path: path,
                headers: [:],
                trackIndex: trackOrdinal,
                timeoutMs: timeout
            )
        }
    }

    public func read(
        mediaPath: String,
        preferredLanguage: String? = nil,
        resolveTrackLanguages: (@Sendable (MkvSubtitleIndex) async throws -> [Int: [String]])? = nil
    ) async throws -> IndexedSubtitleCues {
        let index = await openIndex(mediaPath: mediaPath)
        if let index, index.tracks.isEmpty {
            throw EmbeddedSubtitleError.none()
        }

        var detected: [Int: [String]]?
        if let index, let resolveTrackLanguages {
            do {
                detected = try await resolveTrackLanguages(index)
            } catch {
                AppLog.w(Self.subsystem, "Failed to detect subtitle track languages: \(error)")
            }
        }

        let track = index.map { pickTrack(tracks: $0.tracks, preferredLanguage: preferredLanguage, detected: detected) }
        AppLog.i(Self.subsystem, "Reading subtitle cues from the subtitle index")

        // 1) Primary native extraction off the caller actor.
        let targetTrack = track ?? Self.syntheticTrack
        let ordinal = track?.subtitleOrdinal ?? 0
        let timeout = self.timeoutMs
        let extractor = self.extractor

        let nativeResult: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try extractor(mediaPath, ordinal, timeout))
            } catch {
                return .failure(error)
            }
        }.value

        switch nativeResult {
        case .success(let assText):
            let cues = IndexedSubtitleCues.fromAss(track: targetTrack, assText: assText)
            if !cues.isEmpty {
                AppLog.i(Self.subsystem, "Loaded subtitle cues count=\(cues.cues.count)")
                return cues
            }
        case .failure(let error):
            AppLog.w(Self.subsystem, "Failed to load subtitle cues (\(error))")
        }

        // 2) Pure-Swift Matroska cluster sampling fallback.
        if let index, let track {
            do {
                let cues = try await index.sampleCues(track: track)
                if !cues.isEmpty {
                    AppLog.i(Self.subsystem, "Loaded subtitle cues count=\(cues.cues.count)")
                    return cues
                }
                AppLog.w(Self.subsystem, "Failed to sample subtitle cues from the index")
            } catch {
                AppLog.w(Self.subsystem, "Failed to sample subtitle cues from the index: \(error)")
            }
        }

        throw EmbeddedSubtitleError("Failed to load subtitle cues")
    }

    private func openIndex(mediaPath: String) async -> MkvSubtitleIndex? {
        let lower = mediaPath.lowercased()
        guard lower.hasSuffix(".mkv")
            || lower.hasSuffix(".mka")
            || lower.hasSuffix(".webm")
            || lower.hasSuffix(".mks") else {
            return nil
        }
        do {
            return try await MkvSubtitleIndex.open(path: mediaPath)
        } catch {
            AppLog.w(Self.subsystem, "Failed to read subtitle track flags: \(error)")
            return nil
        }
    }

    private func pickTrack(
        tracks: [IndexedSubtitleTrack],
        preferredLanguage: String?,
        detected: [Int: [String]]?
    ) -> IndexedSubtitleTrack {
        guard let preferredLanguage, !preferredLanguage.isEmpty,
              let family = SubtitlePreference.languageFamily(preferredLanguage) else {
            return tracks.first { $0.isDefault } ?? tracks[0]
        }
        let script = SubtitlePreference.languageScript(preferredLanguage)

        func tags(of track: IndexedSubtitleTrack) -> [String] {
            var out: [String] = []
            if let ietf = track.languageIetf?.trimmingCharacters(in: .whitespacesAndNewlines), !ietf.isEmpty {
                out.append(ietf)
            }
            if let lang = track.language?.trimmingCharacters(in: .whitespacesAndNewlines), !lang.isEmpty {
                out.append(lang)
            }
            if let extra = detected?[track.trackNumber] {
                out.append(contentsOf: extra)
            }
            return out
        }

        // Exact family + script match.
        if let script {
            for t in tracks {
                if tags(of: t).contains(where: {
                    SubtitlePreference.languageFamily($0) == family
                        && SubtitlePreference.languageScript($0) == script
                }) {
                    return t
                }
            }
        }
        // Family-only match.
        for t in tracks {
            if tags(of: t).contains(where: { SubtitlePreference.languageFamily($0) == family }) {
                return t
            }
        }
        // Default track, then first track.
        return tracks.first { $0.isDefault } ?? tracks[0]
    }
}
