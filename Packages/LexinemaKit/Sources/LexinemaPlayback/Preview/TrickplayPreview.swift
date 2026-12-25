import Foundation
import LexinemaCore

/// Contract warning message when a Trickplay BIF file exists but fails to parse.
public let malformedBifMessage = "Trickplay BIF file is malformed"

/// Trickplay thumbnail discovery beside a media file (port of `lib/playback/trickplay_preview.dart`).
///
/// Checks `<stem>.bif` and `<dir>/Trickplay/index.bif`.
/// Also supports loading a trickplay BIF from a server-provided `Data` buffer or URL.
public struct TrickplayPreview: Sendable, Equatable {
    public static let subsystem = "lexinema.playback.preview"

    public let bif: BifFile
    public let source: String

    public init(bif: BifFile, source: String) {
        self.bif = bif
        self.source = source
    }

    /// Discovers and parses a BIF file beside `mediaPath`.
    public static func find(mediaPath: String, log: AppLog? = nil) -> TrickplayPreview? {
        let stem: String
        if let dot = mediaPath.lastIndex(of: "."), dot > (mediaPath.lastIndex(of: "/") ?? mediaPath.startIndex) {
            stem = String(mediaPath[..<dot])
        } else {
            stem = mediaPath
        }
        let dir = directoryOf(mediaPath)
        let candidates = [
            "\(stem).bif",
            "\(dir)/Trickplay/index.bif",
        ]

        var sawMalformed = false
        let fm = FileManager.default
        for path in candidates {
            guard fm.fileExists(atPath: path) else { continue }
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let bif = try BifFile.parse(data)
                if !bif.entries.isEmpty {
                    return TrickplayPreview(bif: bif, source: path)
                }
                sawMalformed = true
            } catch {
                sawMalformed = true
            }
        }

        if sawMalformed {
            if let log {
                log.warn(subsystem, malformedBifMessage)
            } else {
                AppLog.w(subsystem, malformedBifMessage)
            }
        }
        return nil
    }

    /// Parses a trickplay BIF buffer fetched from a remote media server.
    public static func from(data: Data, source: String, log: AppLog? = nil) -> TrickplayPreview? {
        do {
            let bif = try BifFile.parse(data)
            guard !bif.entries.isEmpty else {
                log?.warn(subsystem, malformedBifMessage)
                return nil
            }
            return TrickplayPreview(bif: bif, source: source)
        } catch {
            if let log {
                log.warn(subsystem, malformedBifMessage)
            } else {
                AppLog.w(subsystem, malformedBifMessage)
            }
            return nil
        }
    }

    private static func directoryOf(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash > path.startIndex else {
            return "."
        }
        return String(path[..<slash])
    }
}
