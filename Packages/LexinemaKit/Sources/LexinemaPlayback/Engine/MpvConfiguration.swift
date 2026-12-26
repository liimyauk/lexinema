import CLibMPV
import Foundation
import LexinemaCore

/// Origin of a contract mpv option (port of `lib/playback/mpv_configuration.dart`).
public enum MpvOptionSource: String, Sendable, Equatable {
    case mediaKit
    case lexinema
    case readOnly
    case runtime
}

/// Confidence level of a contract mpv option's value.
public enum MpvValueConfidence: String, Sendable, Equatable {
    case observed
    case derived
    case placeholder
}

/// Specification for one of the 34 contract mpv options.
public struct MpvOptionSpec: Sendable, Equatable {
    public let name: String
    public let source: MpvOptionSource
    public let confidence: MpvValueConfidence
    public let value: String?
    public let note: String

    public init(
        name: String,
        source: MpvOptionSource,
        confidence: MpvValueConfidence,
        value: String? = nil,
        note: String = ""
    ) {
        self.name = name
        self.source = source
        self.confidence = confidence
        self.value = value
        self.note = note
    }

    public var writableAtRuntime: Bool {
        source != .readOnly && name != "http-header-fields"
    }

    private static let runtimeAppliedNames: Set<String> = [
        "osc",
        "user-agent",
        "cache-dir",
        "cache-secs",
        "demuxer-max-bytes",
        "demuxer-max-back-bytes",
        "volume",
        "speed",
    ]

    public var appliedAtRuntime: Bool {
        Self.runtimeAppliedNames.contains(name)
    }
}

/// Complete mpv playback configuration: 34 contract options + 4 HDR / Dolby Vision properties.
public struct MpvConfiguration: Sendable, Equatable {
    /// `demuxer-max-bytes` / `demuxer-max-back-bytes` default (128 MiB).
    public static let defaultBufferBytes = 128 * 1024 * 1024

    /// Default HTTP user agent when talking to remote media servers.
    public static let defaultUserAgent = "Lexinema/1.0.0"

    public let bufferBytes: Int
    public let cacheDirectory: String?
    public let userAgent: String
    public let volume: Int
    public let speed: Double

    public init(
        bufferBytes: Int = defaultBufferBytes,
        cacheDirectory: String? = nil,
        userAgent: String = defaultUserAgent,
        volume: Int = 100,
        speed: Double = 1.0
    ) {
        self.bufferBytes = bufferBytes
        self.cacheDirectory = cacheDirectory
        self.userAgent = userAgent
        self.volume = volume
        self.speed = speed
    }

    /// Exact 34 contract options in the order of `Fixtures/contract/mpv_options.txt`.
    public static let contractOptions: [String] = [
        "aid",
        "ao",
        "audio-bitrate",
        "audio-channels",
        "audio-device",
        "audio-display",
        "audio-selector",
        "cache-dir",
        "cache-on-disk",
        "cache-secs",
        "demuxer-cache-time",
        "demuxer-lavf-o",
        "demuxer-max-back-bytes",
        "demuxer-max-bytes",
        "http-header-fields",
        "idle",
        "keep-open",
        "loop",
        "network-timeout",
        "osc",
        "osd-level",
        "pause",
        "profile",
        "sid",
        "speed",
        "start",
        "sub-ass",
        "sub-auto",
        "sub-delay",
        "sub-text",
        "sub-visibility",
        "user-agent",
        "vo",
        "volume",
    ]

    /// Per-option specification covering all 34 entries in `contractOptions`.
    public static let specs: [MpvOptionSpec] = [
        MpvOptionSpec(
            name: "aid", source: .mediaKit, confidence: .derived, value: "auto",
            note: "Audio track selection; overridable per item via track_selections"
        ),
        MpvOptionSpec(
            name: "ao", source: .mediaKit, confidence: .derived,
            note: "Audio output; left unset so libmpv probes the system driver (coreaudio on macOS). There is no 'auto' driver name."
        ),
        MpvOptionSpec(
            name: "audio-bitrate", source: .readOnly, confidence: .derived,
            note: "Read-only property observed via mpv_observe_property"
        ),
        MpvOptionSpec(
            name: "audio-channels", source: .mediaKit, confidence: .derived, value: "auto",
            note: "Channel layout negotiated automatically by mpv"
        ),
        MpvOptionSpec(
            name: "audio-device", source: .mediaKit, confidence: .derived, value: "auto",
            note: "Follow system default output device"
        ),
        MpvOptionSpec(
            name: "audio-display", source: .mediaKit, confidence: .derived, value: "no",
            note: "Do not display embedded album art as video"
        ),
        MpvOptionSpec(
            name: "audio-selector", source: .lexinema, confidence: .placeholder,
            note: "Not present in current libmpv; retained for contract record"
        ),
        MpvOptionSpec(
            name: "cache-dir", source: .runtime, confidence: .placeholder,
            note: "Disk cache directory (<support>/playbackCache)"
        ),
        MpvOptionSpec(
            name: "cache-on-disk", source: .mediaKit, confidence: .derived, value: "yes",
            note: "Enable disk-backed demuxer cache"
        ),
        MpvOptionSpec(
            name: "cache-secs", source: .lexinema, confidence: .placeholder,
            note: "Disk cache time window paired with cache-on-disk"
        ),
        MpvOptionSpec(
            name: "demuxer-cache-time", source: .readOnly, confidence: .derived,
            note: "Read-only buffered timestamp observed via mpv_observe_property"
        ),
        MpvOptionSpec(
            name: "demuxer-lavf-o", source: .mediaKit, confidence: .derived,
            note: "Assembled by media_kit from protocol whitelist"
        ),
        MpvOptionSpec(
            name: "demuxer-max-back-bytes", source: .runtime, confidence: .derived,
            note: "Backward seek cache, tracks bufferBytes"
        ),
        MpvOptionSpec(
            name: "demuxer-max-bytes", source: .runtime, confidence: .derived,
            note: "Forward demuxer cache, tracks bufferBytes"
        ),
        MpvOptionSpec(
            name: "http-header-fields", source: .mediaKit, confidence: .derived,
            note: "Per-media HTTP headers injected on open"
        ),
        MpvOptionSpec(
            name: "idle", source: .mediaKit, confidence: .derived, value: "yes",
            note: "Keep mpv core alive between items"
        ),
        MpvOptionSpec(
            name: "keep-open", source: .mediaKit, confidence: .derived, value: "yes",
            note: "Keep last frame open at EOF"
        ),
        MpvOptionSpec(
            name: "loop", source: .lexinema, confidence: .placeholder, value: "no",
            note: "Looping is controlled by application playbackMode"
        ),
        MpvOptionSpec(
            name: "network-timeout", source: .mediaKit, confidence: .derived, value: "5",
            note: "Default network timeout in seconds"
        ),
        MpvOptionSpec(
            name: "osc", source: .lexinema, confidence: .observed, value: "1",
            note: "Observed runtime setProperty(osc, 1) retained for contract parity"
        ),
        MpvOptionSpec(
            name: "osd-level", source: .mediaKit, confidence: .derived, value: "1",
            note: "Default mpv OSD level"
        ),
        MpvOptionSpec(
            name: "pause", source: .mediaKit, confidence: .derived, value: "yes",
            note: "Start paused until first frame"
        ),
        MpvOptionSpec(
            name: "profile", source: .lexinema, confidence: .placeholder,
            note: "mpv profile name; not written unless configured"
        ),
        MpvOptionSpec(
            name: "sid", source: .mediaKit, confidence: .derived, value: "auto",
            note: "Subtitle track controlled by application layer"
        ),
        MpvOptionSpec(
            name: "speed", source: .runtime, confidence: .derived,
            note: "Playback speed from player state"
        ),
        MpvOptionSpec(
            name: "start", source: .mediaKit, confidence: .derived, value: "0",
            note: "Resume offset handled by application seek"
        ),
        MpvOptionSpec(
            name: "sub-ass", source: .mediaKit, confidence: .derived, value: "no",
            note: "Disable libass rendering by default for learning subtitle overlay"
        ),
        MpvOptionSpec(
            name: "sub-auto", source: .lexinema, confidence: .placeholder, value: "fuzzy",
            note: "Automatically load sibling subtitle files"
        ),
        MpvOptionSpec(
            name: "sub-delay", source: .lexinema, confidence: .placeholder, value: "0",
            note: "Subtitle delay in seconds"
        ),
        MpvOptionSpec(
            name: "sub-text", source: .readOnly, confidence: .derived,
            note: "Read-only current subtitle text observed via mpv_observe_property"
        ),
        MpvOptionSpec(
            name: "sub-visibility", source: .mediaKit, confidence: .derived, value: "no",
            note: "Hide mpv-rendered subtitles to avoid doubling with overlay"
        ),
        MpvOptionSpec(
            name: "user-agent", source: .lexinema, confidence: .placeholder,
            note: "HTTP User-Agent for remote streams"
        ),
        MpvOptionSpec(
            name: "vo", source: .mediaKit, confidence: .derived, value: "libmpv",
            note: "Video output delegated to mpv_render_context"
        ),
        MpvOptionSpec(
            name: "volume", source: .runtime, confidence: .observed,
            note: "Persisted base volume (0-100)"
        ),
    ]

    /// Dolby Vision & HDR color-management properties applied alongside runtime properties.
    public static let hdrProperties: [(String, String)] = [
        ("tone-mapping", "auto"),
        ("hdr-compute-peak", "auto"),
        ("target-colorspace-hint", "yes"),
        ("gamut-mapping-mode", "perceptual"),
    ]

    /// Dictionary form of `hdrProperties`.
    public static var hdrPropertyDictionary: [String: String] {
        Dictionary(uniqueKeysWithValues: hdrProperties)
    }

    private static let specIndex: [String: MpvOptionSpec] = Dictionary(
        uniqueKeysWithValues: specs.map { ($0.name, $0) }
    )

    public static func specOf(_ name: String) -> MpvOptionSpec? {
        specIndex[name]
    }

    /// Resolved value for a contract option name; nil for read-only or unset placeholders.
    public func valueOf(_ name: String) -> String? {
        switch name {
        case "cache-dir":
            return cacheDirectory
        case "cache-secs":
            return "600"
        case "demuxer-max-bytes", "demuxer-max-back-bytes":
            return String(bufferBytes)
        case "speed":
            return String(speed)
        case "user-agent":
            return userAgent
        case "volume":
            return String(volume)
        default:
            return Self.specOf(name)?.value
        }
    }

    /// All writable global option values (excludes read-only properties and `http-header-fields`).
    public var optionValues: [String: String] {
        var out: [String: String] = [:]
        for spec in Self.specs {
            guard spec.writableAtRuntime, let value = valueOf(spec.name) else { continue }
            out[spec.name] = value
        }
        return out
    }

    /// Ordered runtime properties written via `mpv_set_property_string` before opening media.
    public var runtimeProperties: [(String, String)] {
        let all = optionValues
        var out: [(String, String)] = []
        for name in Self.contractOptions {
            guard let spec = Self.specOf(name), spec.appliedAtRuntime,
                  let value = all[name] else { continue }
            out.append((name, value))
        }
        return out
    }

    /// Dictionary form of `runtimeProperties`.
    public var runtimePropertyDictionary: [String: String] {
        Dictionary(uniqueKeysWithValues: runtimeProperties)
    }

    /// Applies runtime properties and HDR properties to a raw `mpv_handle`.
    /// Failures are ignored per-property (matching the original Dart behavior; libmpv logs them).
    public func apply(to handle: OpaquePointer) {
        for (key, value) in runtimeProperties {
            _ = mpv_set_property_string(handle, key, value)
        }
        for (key, value) in Self.hdrProperties {
            _ = mpv_set_property_string(handle, key, value)
        }
    }

    /// Applies runtime properties and HDR properties through an `MPVPlayerEngine`.
    public func apply(to engine: MPVPlayerEngine) {
        for (key, value) in runtimeProperties {
            _ = engine.setProperty(key, value)
        }
        for (key, value) in Self.hdrProperties {
            _ = engine.setProperty(key, value)
        }
    }
}
