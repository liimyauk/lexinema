import Foundation

/// One grabbed video frame in packed RGBA8888 format.
public struct ExtractedFrame: Sendable, Equatable {
    public let timestampMs: Int
    public let width: Int
    public let height: Int
    public let rgba: Data

    public init(timestampMs: Int, width: Int, height: Int, rgba: Data) {
        self.timestampMs = timestampMs
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

/// Media metadata exposed after opening a source with the frame grabber.
public struct GrabberMediaInfo: Sendable, Equatable {
    public let durationMs: Int64
    public let videoWidth: Int
    public let videoHeight: Int

    public init(durationMs: Int64, videoWidth: Int, videoHeight: Int) {
        self.durationMs = durationMs
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
    }
}

/// Abstract frame-grabbing preview source (port of `lib/playback/seek_preview_source.dart`).
public protocol SeekPreviewSource: Sendable {
    func grab(timestampMs: Int, targetWidth: Int, timeoutMs: Int) async throws -> ExtractedFrame?
    func dispose()
}

public extension SeekPreviewSource {
    func grab(timestampMs: Int) async throws -> ExtractedFrame? {
        try await grab(timestampMs: timestampMs, targetWidth: 160, timeoutMs: 5000)
    }
}

/// Error codes returned by `CLexinemaFrameGrabber` (`lex_frame_grabber.h`).
public enum FrameGrabberError: Error, Sendable, Equatable, CustomStringConvertible {
    case versionMismatch
    case openFailed
    case noSubtitle
    case notTextSubtitle
    case allocationFailed
    case badFrame
    case busyOrInterrupted
    case badArguments
    case noFrame
    case unknown(Int32)

    public init(code: Int32) {
        switch code {
        case -1: self = .versionMismatch
        case -2: self = .openFailed
        case -3: self = .noSubtitle
        case -4: self = .notTextSubtitle
        case -6: self = .allocationFailed
        case -7: self = .badFrame
        case -8: self = .busyOrInterrupted
        case -9: self = .badArguments
        case -10: self = .noFrame
        default: self = .unknown(code)
        }
    }

    public var code: Int32 {
        switch self {
        case .versionMismatch: return -1
        case .openFailed: return -2
        case .noSubtitle: return -3
        case .notTextSubtitle: return -4
        case .allocationFailed: return -6
        case .badFrame: return -7
        case .busyOrInterrupted: return -8
        case .badArguments: return -9
        case .noFrame: return -10
        case .unknown(let c): return c
        }
    }

    public var description: String {
        switch self {
        case .versionMismatch: return "FFmpeg version mismatch (-1)"
        case .openFailed: return "failed to open media (-2)"
        case .noSubtitle: return "no subtitle track (-3)"
        case .notTextSubtitle: return "subtitle track is not text-based (-4)"
        case .allocationFailed: return "allocation failed (-6)"
        case .badFrame: return "invalid frame (-7)"
        case .busyOrInterrupted: return "busy or interrupted (-8)"
        case .badArguments: return "bad arguments (-9)"
        case .noFrame: return "no decoded frame (-10)"
        case .unknown(let c): return "frame grabber error (\(c))"
        }
    }
}

public struct PreviewOpenError: Error, Sendable, CustomStringConvertible {
    public let underlying: FrameGrabberError
    public init(code: Int32) { self.underlying = FrameGrabberError(code: code) }
    public var description: String {
        "Preview frame grabber failed to open media: error \(underlying.code)"
    }
}

public struct PreviewGrabError: Error, Sendable, CustomStringConvertible {
    public let underlying: FrameGrabberError
    public init(code: Int32) { self.underlying = FrameGrabberError(code: code) }
    public var description: String {
        "Failed to grab preview frame (\(underlying.description))"
    }
}
