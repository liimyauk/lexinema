import Foundation

// MARK: - Stream Metadata Models

/// Technical metadata describing a media item's primary video stream.
public struct MediaVideoStreamInfo: Sendable, Equatable, Hashable, Codable {
    public var codec: String?
    public var profile: String?
    public var width: Int?
    public var height: Int?
    public var bitDepth: Int?
    public var frameRate: Double?
    public var bitrate: Int64?
    public var videoRange: String?
    public var videoRangeType: String?
    public var colorPrimaries: String?
    public var colorTransfer: String?
    public var colorSpace: String?
    public var displayTitle: String?

    public init(
        codec: String? = nil,
        profile: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitDepth: Int? = nil,
        frameRate: Double? = nil,
        bitrate: Int64? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil,
        colorPrimaries: String? = nil,
        colorTransfer: String? = nil,
        colorSpace: String? = nil,
        displayTitle: String? = nil
    ) {
        self.codec = codec
        self.profile = profile
        self.width = width
        self.height = height
        self.bitDepth = bitDepth
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.videoRange = videoRange
        self.videoRangeType = videoRangeType
        self.colorPrimaries = colorPrimaries
        self.colorTransfer = colorTransfer
        self.colorSpace = colorSpace
        self.displayTitle = displayTitle
    }

    public var isEmpty: Bool {
        MediaTechSpecFormatter.nonEmpty(codec) == nil
            && MediaTechSpecFormatter.nonEmpty(profile) == nil
            && (width ?? 0) <= 0
            && (height ?? 0) <= 0
            && (bitDepth ?? 0) <= 0
            && (frameRate ?? 0) <= 0
            && (bitrate ?? 0) <= 0
            && MediaTechSpecFormatter.nonEmpty(videoRange) == nil
            && MediaTechSpecFormatter.nonEmpty(videoRangeType) == nil
            && MediaTechSpecFormatter.nonEmpty(colorPrimaries) == nil
            && MediaTechSpecFormatter.nonEmpty(colorTransfer) == nil
            && MediaTechSpecFormatter.nonEmpty(colorSpace) == nil
            && MediaTechSpecFormatter.nonEmpty(displayTitle) == nil
    }

    public func merged(fallback: MediaVideoStreamInfo?) -> MediaVideoStreamInfo {
        guard let fallback else { return self }
        return MediaVideoStreamInfo(
            codec: MediaTechSpecFormatter.nonEmpty(codec) ?? fallback.codec,
            profile: MediaTechSpecFormatter.nonEmpty(profile) ?? fallback.profile,
            width: ((width ?? 0) > 0) ? width : fallback.width,
            height: ((height ?? 0) > 0) ? height : fallback.height,
            bitDepth: ((bitDepth ?? 0) > 0) ? bitDepth : fallback.bitDepth,
            frameRate: ((frameRate ?? 0) > 0) ? frameRate : fallback.frameRate,
            bitrate: ((bitrate ?? 0) > 0) ? bitrate : fallback.bitrate,
            videoRange: MediaTechSpecFormatter.nonEmpty(videoRange) ?? fallback.videoRange,
            videoRangeType: MediaTechSpecFormatter.nonEmpty(videoRangeType) ?? fallback.videoRangeType,
            colorPrimaries: MediaTechSpecFormatter.nonEmpty(colorPrimaries) ?? fallback.colorPrimaries,
            colorTransfer: MediaTechSpecFormatter.nonEmpty(colorTransfer) ?? fallback.colorTransfer,
            colorSpace: MediaTechSpecFormatter.nonEmpty(colorSpace) ?? fallback.colorSpace,
            displayTitle: MediaTechSpecFormatter.nonEmpty(displayTitle) ?? fallback.displayTitle
        )
    }
}

/// Technical metadata describing one audio stream.
public struct MediaAudioStreamInfo: Sendable, Equatable, Hashable, Codable {
    public var codec: String?
    public var profile: String?
    public var channels: Int?
    public var channelLayout: String?
    public var language: String?
    public var sampleRate: Int?
    public var bitrate: Int64?
    public var isDefault: Bool
    public var title: String?
    public var displayTitle: String?

    public init(
        codec: String? = nil,
        profile: String? = nil,
        channels: Int? = nil,
        channelLayout: String? = nil,
        language: String? = nil,
        sampleRate: Int? = nil,
        bitrate: Int64? = nil,
        isDefault: Bool = false,
        title: String? = nil,
        displayTitle: String? = nil
    ) {
        self.codec = codec
        self.profile = profile
        self.channels = channels
        self.channelLayout = channelLayout
        self.language = language
        self.sampleRate = sampleRate
        self.bitrate = bitrate
        self.isDefault = isDefault
        self.title = title
        self.displayTitle = displayTitle
    }
}

/// Technical metadata describing one subtitle stream.
public struct MediaSubtitleStreamInfo: Sendable, Equatable, Hashable, Codable {
    public var codec: String?
    public var language: String?
    public var isExternal: Bool
    public var isDefault: Bool
    public var isForced: Bool
    public var title: String?
    public var displayTitle: String?

    public init(
        codec: String? = nil,
        language: String? = nil,
        isExternal: Bool = false,
        isDefault: Bool = false,
        isForced: Bool = false,
        title: String? = nil,
        displayTitle: String? = nil
    ) {
        self.codec = codec
        self.language = language
        self.isExternal = isExternal
        self.isDefault = isDefault
        self.isForced = isForced
        self.title = title
        self.displayTitle = displayTitle
    }
}

/// Aggregated technical specifications for a playable media version.
public struct MediaTechSpecs: Sendable, Equatable, Hashable, Codable {
    public var container: String?
    public var sizeBytes: Int64?
    public var bitrate: Int64?
    public var filePath: String?
    public var video: MediaVideoStreamInfo?
    public var audioStreams: [MediaAudioStreamInfo]
    public var subtitleStreams: [MediaSubtitleStreamInfo]
    public var sourceLabel: String?

    public init(
        container: String? = nil,
        sizeBytes: Int64? = nil,
        bitrate: Int64? = nil,
        filePath: String? = nil,
        video: MediaVideoStreamInfo? = nil,
        audioStreams: [MediaAudioStreamInfo] = [],
        subtitleStreams: [MediaSubtitleStreamInfo] = [],
        sourceLabel: String? = nil
    ) {
        self.container = container
        self.sizeBytes = sizeBytes
        self.bitrate = bitrate
        self.filePath = filePath
        self.video = video
        self.audioStreams = audioStreams
        self.subtitleStreams = subtitleStreams
        self.sourceLabel = sourceLabel
    }

    /// `true` when there are no displayable technical metadata fields.
    public var isEmpty: Bool {
        MediaTechSpecFormatter.nonEmpty(container) == nil
            && (sizeBytes ?? 0) <= 0
            && (bitrate ?? 0) <= 0
            && MediaTechSpecFormatter.nonEmpty(filePath) == nil
            && (video?.isEmpty ?? true)
            && audioStreams.isEmpty
            && subtitleStreams.isEmpty
    }

    /// Default audio stream if marked, otherwise the first audio stream.
    public var primaryAudioStream: MediaAudioStreamInfo? {
        audioStreams.first(where: \.isDefault) ?? audioStreams.first
    }

    /// Merges non-empty fields from `self` with missing fields filled from `fallback`.
    public func merged(fallback: MediaTechSpecs?) -> MediaTechSpecs {
        guard let fallback else { return self }
        let mergedVideo: MediaVideoStreamInfo?
        switch (video, fallback.video) {
        case (let primary?, let fb?):
            let combined = primary.merged(fallback: fb)
            mergedVideo = combined.isEmpty ? nil : combined
        case (let primary?, nil):
            mergedVideo = primary.isEmpty ? nil : primary
        case (nil, let fb?):
            mergedVideo = fb.isEmpty ? nil : fb
        case (nil, nil):
            mergedVideo = nil
        }

        return MediaTechSpecs(
            container: MediaTechSpecFormatter.nonEmpty(container) ?? fallback.container,
            sizeBytes: ((sizeBytes ?? 0) > 0) ? sizeBytes : fallback.sizeBytes,
            bitrate: ((bitrate ?? 0) > 0) ? bitrate : fallback.bitrate,
            filePath: MediaTechSpecFormatter.nonEmpty(filePath) ?? fallback.filePath,
            video: mergedVideo,
            audioStreams: audioStreams.isEmpty ? fallback.audioStreams : audioStreams,
            subtitleStreams: subtitleStreams.isEmpty ? fallback.subtitleStreams : subtitleStreams,
            sourceLabel: MediaTechSpecFormatter.nonEmpty(sourceLabel) ?? fallback.sourceLabel
        )
    }

    // MARK: - Pre-derived Display Properties

    /// Up to 6 compact micro-badges in priority order:
    /// resolution → HDR/DV → video codec → primary audio → container → file size.
    public var heroBadges: [String] {
        var badges: [String] = []
        if let res = MediaTechSpecFormatter.formatResolutionBadge(width: video?.width, height: video?.height) {
            badges.append(res)
        }
        if let range = dynamicRangeShortBadge() {
            badges.append(range)
        }
        if let codec = MediaTechSpecFormatter.formatVideoCodecShort(video?.codec) {
            badges.append(codec)
        }
        if let audio = primaryAudioStream.flatMap(MediaTechSpecFormatter.formatAudioShort) {
            badges.append(audio)
        }
        if let containerBadge = normalizedContainerBadge() {
            badges.append(containerBadge)
        }
        if let size = MediaTechSpecFormatter.formatFileSize(sizeBytes) {
            badges.append(size)
        }
        if badges.count > 6 {
            return Array(badges.prefix(6))
        }
        return badges
    }

    /// Compact single-line spec for episode rows, e.g. `"1080p · H.264 · 1.2 GB"`.
    public var compactEpisodeLine: String? {
        var parts: [String] = []
        if let res = MediaTechSpecFormatter.formatResolutionBadge(width: video?.width, height: video?.height) {
            parts.append(res)
        }
        if let codec = MediaTechSpecFormatter.formatVideoCodecShort(video?.codec) {
            parts.append(codec)
        }
        if let size = MediaTechSpecFormatter.formatFileSize(sizeBytes) {
            parts.append(size)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Single-line collapsed summary, e.g. `"1080p · H.264 (AVC) · AAC 2.0 · MKV · 4.2 GB"`.
    public var collapsedSummaryLine: String? {
        var parts: [String] = []
        if let res = MediaTechSpecFormatter.formatResolutionBadge(width: video?.width, height: video?.height) {
            parts.append(res)
        }
        if let range = dynamicRangeShortBadge() {
            parts.append(range)
        }
        let codecText = MediaTechSpecFormatter.formatVideoCodec(video?.codec)
        if codecText != "—" {
            parts.append(codecText)
        }
        if let audio = primaryAudioStream.flatMap(MediaTechSpecFormatter.formatAudioShort) {
            parts.append(audio)
        }
        if let containerBadge = normalizedContainerBadge() {
            parts.append(containerBadge)
        }
        if let size = MediaTechSpecFormatter.formatFileSize(sizeBytes) {
            parts.append(size)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func dynamicRangeShortBadge() -> String? {
        guard let v = video else { return nil }
        guard let short = MediaTechSpecFormatter.formatVideoRangeShort(
            primaries: v.colorPrimaries,
            gamma: v.colorTransfer,
            colormatrix: v.colorSpace,
            videoRange: v.videoRange,
            videoRangeType: v.videoRangeType
        ) else {
            return nil
        }
        return short == "SDR" ? nil : short
    }

    private func normalizedContainerBadge() -> String? {
        guard let raw = MediaTechSpecFormatter.nonEmpty(container) else { return nil }
        let formatted = MediaTechSpecFormatter.formatContainer(fileFormat: raw)
        return formatted == "—" ? nil : formatted.uppercased()
    }
}

// MARK: - Formatter

/// Shared pure string formatting helpers for media technical metadata.
public enum MediaTechSpecFormatter {
    private static let sensitiveQueryKeys: Set<String> = [
        "api_key",
        "apikey",
        "x-emby-token",
        "x-mediabrowser-token",
        "x-plex-token",
        "token",
        "auth",
        "authorization",
        "key",
        "sig",
        "sign",
        "signature",
        "access_token",
        "pickcode",
        "userid",
        "user_id",
        "uid",
        "cookie",
        "pass",
        "password",
        "x-amz-signature",
        "x-amz-credential",
        "x-amz-security-token",
        "expires",
    ]

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: Container

    public static func formatContainer(fileFormat: String?, fileExtension: String? = nil) -> String {
        let ext = (fileExtension ?? "").lowercased()
        let raw = (fileFormat ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return ext.isEmpty ? "—" : ext }
        let tokens = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return ext.isEmpty ? "—" : ext }

        if !ext.isEmpty {
            if tokens.contains(ext) { return ext }
            if ext == "mkv" && tokens.contains("matroska") { return "mkv" }
            if ext == "ts" && tokens.contains("mpegts") { return "ts" }
            if ext == "m3u8" && tokens.contains("hls") { return "hls" }
        }
        if tokens.contains("matroska") { return "mkv" }
        if tokens.contains("mp4") { return "mp4" }
        if tokens.contains("mpegts") { return "ts" }
        if tokens.contains("hls") { return "hls" }
        return tokens[0]
    }

    // MARK: Bitrate

    public static func formatBitrate(bps: Int64?) -> String {
        guard let bps, bps > 0 else { return "—" }
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bps) / 1_000_000.0)
        }
        return "\(Int((Double(bps) / 1_000.0).rounded())) kbps"
    }

    public static func formatBitrate(
        videoBitrate: Int,
        audioBitrate: Int,
        fileSizeBytes: Int? = nil,
        durationSec: Double = 0
    ) -> String {
        var bps = Int64(videoBitrate) + Int64(max(0, audioBitrate))
        if bps <= 0, let size = fileSizeBytes, size > 0, durationSec > 1 {
            bps = Int64(((Double(size) * 8.0) / durationSec).rounded())
        }
        return formatBitrate(bps: bps)
    }

    // MARK: Frame rate

    public static func formatFps(_ fps: Double?) -> String {
        guard let fps, fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    // MARK: Video codec

    public static func formatVideoCodec(_ raw: String?, fallback: String? = nil) -> String {
        let primary = raw ?? ""
        let secondary = fallback ?? ""
        let key = (primary.isEmpty ? secondary : primary)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !key.isEmpty else { return "—" }
        if key.contains("hevc") || key.contains("h265") || key.contains("h.265") { return "HEVC (H.265)" }
        if key.contains("h264") || key.contains("h.264") || key.contains("avc") { return "H.264 (AVC)" }
        if key.contains("av1") { return "AV1" }
        if key.contains("vp9") { return "VP9" }
        if key.contains("vp8") { return "VP8" }
        if key.contains("mpeg4") || key.contains("mpeg-4") { return "MPEG-4" }
        if key.contains("mpeg2video") || key.contains("mpeg-2") { return "MPEG-2" }
        if key.contains("vc1") || key.contains("vc-1") { return "VC-1" }
        if key.contains("prores") { return "ProRes" }
        return primary.isEmpty ? secondary : primary.uppercased()
    }

    public static func formatVideoCodecShort(_ raw: String?) -> String? {
        guard let cleaned = nonEmpty(raw) else { return nil }
        let key = cleaned.lowercased()
        if key.contains("hevc") || key.contains("h265") || key.contains("h.265") { return "HEVC" }
        if key.contains("h264") || key.contains("h.264") || key.contains("avc") { return "H.264" }
        if key.contains("av1") { return "AV1" }
        if key.contains("vp9") { return "VP9" }
        if key.contains("vp8") { return "VP8" }
        if key.contains("mpeg4") || key.contains("mpeg-4") { return "MPEG-4" }
        if key.contains("mpeg2video") || key.contains("mpeg-2") { return "MPEG-2" }
        if key.contains("vc1") || key.contains("vc-1") { return "VC-1" }
        if key.contains("prores") { return "ProRes" }
        return cleaned.uppercased()
    }

    // MARK: Bit depth

    public static func formatBitDepth(
        hwPixelFormat: String? = nil,
        pixelFormat: String? = nil,
        bitDepth: Int? = nil
    ) -> String {
        if let bitDepth, bitDepth > 0 {
            return "\(bitDepth)-bit"
        }
        let hwFmt = (hwPixelFormat ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let swFmt = (pixelFormat ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let primary = hwFmt.isEmpty ? swFmt : hwFmt
        guard !primary.isEmpty else { return "—" }
        if let bits = parseBitDepth(primary) {
            return "\(bits)-bit"
        }
        if !hwFmt.isEmpty && !swFmt.isEmpty, let fallback = parseBitDepth(swFmt) {
            return "\(fallback)-bit"
        }
        return "—"
    }

    public static func parseBitDepth(_ fmt: String) -> Int? {
        if fmt.isEmpty || fmt == "videotoolbox" || fmt == "d3d11" || fmt == "vaapi" {
            return nil
        }
        if let range = fmt.range(of: #"^p[024](10|12|16)"#, options: .regularExpression) {
            let matched = String(fmt[range])
            return Int(matched.suffix(2))
        }
        if fmt.contains("10bit") || fmt.contains("rgb10") || fmt.contains("bgr10") { return 10 }
        if fmt.contains("12bit") { return 12 }
        if fmt.contains("16bit") || fmt.contains("ayuv64") || fmt.contains("rgba64") { return 16 }
        if let range = fmt.range(of: #"(?:p|gray)(10|12|14|16)(?:le|be)?$"#, options: .regularExpression) {
            let digits = String(fmt[range]).filter(\.isNumber)
            if let value = Int(digits) { return value }
        }
        if fmt == "nv12" || fmt == "nv21" || fmt == "bgra" || fmt == "rgba"
            || fmt == "uyvy422" || fmt == "yuyv422"
            || fmt.hasPrefix("yuv420p") || fmt.hasPrefix("yuvj420p")
            || fmt.hasPrefix("yuv422p") || fmt.hasPrefix("yuv444p") {
            return 8
        }
        return nil
    }

    // MARK: Video dynamic range

    public static func formatVideoRange(
        primaries: String? = nil,
        gamma: String? = nil,
        colormatrix: String? = nil,
        sigPeak: Double = 0,
        colorLevels: String? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil
    ) -> String {
        let cm = (colormatrix ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let g = (gamma ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let p = (primaries ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cl = (colorLevels ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let range: String
        if let detected = detectRangeLabel(
            colormatrix: cm,
            gamma: g,
            sigPeak: sigPeak,
            videoRange: videoRange,
            videoRangeType: videoRangeType
        ) {
            range = detected
        } else if !g.isEmpty || !p.isEmpty || !cm.isEmpty || !cl.isEmpty {
            range = "SDR"
        } else {
            return "—"
        }

        let gamut: String
        switch p {
        case "bt.2020", "bt2020": gamut = "BT.2020"
        case "display-p3", "dci-p3", "smpte432": gamut = "P3"
        case "bt.709", "bt709": gamut = "BT.709"
        default: gamut = ""
        }
        if !gamut.isEmpty && range != "Dolby Vision" {
            return "\(range) · \(gamut)"
        }
        return range
    }

    public static func formatVideoRangeShort(
        primaries: String? = nil,
        gamma: String? = nil,
        colormatrix: String? = nil,
        sigPeak: Double = 0,
        colorLevels: String? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil
    ) -> String? {
        let cm = (colormatrix ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let g = (gamma ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let p = (primaries ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cl = (colorLevels ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let detected = detectRangeLabel(
            colormatrix: cm,
            gamma: g,
            sigPeak: sigPeak,
            videoRange: videoRange,
            videoRangeType: videoRangeType
        ) {
            if detected == "Dolby Vision" { return "DV" }
            return detected
        }
        if !g.isEmpty || !p.isEmpty || !cm.isEmpty || !cl.isEmpty {
            return "SDR"
        }
        return nil
    }

    private static func detectRangeLabel(
        colormatrix: String,
        gamma: String,
        sigPeak: Double,
        videoRange: String?,
        videoRangeType: String?
    ) -> String? {
        let vrt = (videoRangeType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let vr = (videoRange ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if colormatrix == "dolbyvision" || colormatrix.contains("dolby")
            || vrt.contains("dovi") || vrt.contains("dolby")
            || vr.contains("dovi") || vr.contains("dolby") {
            return "Dolby Vision"
        }
        if vrt.contains("hdr10plus") || vrt.contains("hdr10+") || vr.contains("hdr10+") {
            return "HDR10+"
        }
        if gamma == "pq" || gamma == "smpte2084" || vrt.contains("hdr10") || vr == "hdr10" {
            return "HDR10"
        }
        if gamma == "hlg" || gamma == "arib-std-b67" || vrt.contains("hlg") || vr == "hlg" {
            return "HLG"
        }
        if sigPeak > 1.05 || vrt.contains("hdr") || vr == "hdr" {
            return "HDR"
        }
        if vrt == "sdr" || vr == "sdr" {
            return "SDR"
        }
        return nil
    }

    // MARK: Audio

    public static func formatAudio(
        codec: String?,
        channels: String? = nil,
        channelCount: Int = 0,
        sampleRate: Int = 0
    ) -> String {
        var parts: [String] = []
        let normalizedCodec = normalizeAudioCodec(codec ?? "")
        if !normalizedCodec.isEmpty { parts.append(normalizedCodec) }
        let ch = normalizeChannels(channels ?? "", count: channelCount)
        if !ch.isEmpty { parts.append(ch) }
        if sampleRate > 0 {
            let khz = Double(sampleRate) / 1000.0
            let label = abs(khz - khz.rounded()) < 0.05
                ? "\(Int(khz.rounded())) kHz"
                : String(format: "%.1f kHz", khz)
            parts.append(label)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    public static func formatAudioShort(_ stream: MediaAudioStreamInfo) -> String? {
        formatAudioShort(
            codec: stream.codec,
            profile: stream.profile,
            channelLayout: stream.channelLayout,
            channels: stream.channels,
            displayTitle: stream.displayTitle
        )
    }

    public static func formatAudioShort(
        codec: String?,
        profile: String? = nil,
        channelLayout: String? = nil,
        channels: Int? = nil,
        displayTitle: String? = nil
    ) -> String? {
        let profileLower = (profile ?? "").lowercased()
        let titleLower = (displayTitle ?? "").lowercased()
        if profileLower.contains("atmos") || titleLower.contains("atmos") {
            return "Atmos"
        }
        let normalizedCodec = normalizeAudioCodec(codec ?? "")
        let ch = normalizeChannels(channelLayout ?? "", count: channels ?? 0)
        var parts: [String] = []
        if !normalizedCodec.isEmpty { parts.append(normalizedCodec) }
        if !ch.isEmpty { parts.append(ch) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    public static func normalizeAudioCodec(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return "" }
        if s == "eac3" || s.contains("e-ac-3") { return "EAC3" }
        if s == "ac3" || s.contains("ac-3") { return "AC3" }
        if s.contains("aac") { return "AAC" }
        if s.contains("truehd") { return "TrueHD" }
        if s.contains("dts") { return "DTS" }
        if s.contains("flac") { return "FLAC" }
        if s.contains("opus") { return "Opus" }
        if s.contains("mp3") { return "MP3" }
        if s == "alac" { return "ALAC" }
        if s.hasPrefix("pcm_") || s == "pcm" { return "PCM" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    public static func normalizeChannels(_ hr: String, count: Int) -> String {
        let clean = hr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean == "stereo" { return "2.0" }
        if clean == "mono" { return "1.0" }
        if clean.range(of: #"^\d+\.\d+$"#, options: .regularExpression) != nil { return clean }
        if clean.contains("5.1") { return "5.1" }
        if clean.contains("7.1") { return "7.1" }
        if clean.contains("2.1") { return "2.1" }
        guard count > 0 else { return "" }
        switch count {
        case 1: return "1.0"
        case 2: return "2.0"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(count)ch"
        }
    }

    // MARK: Resolution & size

    public static func formatResolutionBadge(width: Int?, height: Int?) -> String? {
        let w = max(0, width ?? 0)
        let h = max(0, height ?? 0)
        guard w > 0 || h > 0 else { return nil }
        if w >= 7000 || h >= 4000 { return "8K" }
        if w >= 3500 || h >= 2000 { return "4K" }
        if w >= 2400 || h >= 1350 { return "1440p" }
        if w >= 1700 || h >= 950 { return "1080p" }
        if w >= 1150 || h >= 650 { return "720p" }
        if w >= 700 || h >= 450 { return "480p" }
        return h > 0 ? "\(h)p" : nil
    }

    public static func formatResolutionDimensions(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width) × \(height)"
    }

    public static func formatFileSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        if let intValue = Int(exactly: bytes) {
            return formatBytes(intValue)
        }
        return String(format: "%.1f GB", Double(bytes) / 1024 / 1024 / 1024)
    }

    // MARK: Path / URL sanitization

    /// Strips credentials (`user:pass@`) and sensitive query parameters from URLs.
    /// Non-URL local file paths are returned unchanged.
    public static func sanitizeFilePath(_ raw: String?) -> String? {
        guard let trimmed = nonEmpty(raw) else { return nil }
        guard trimmed.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*://"#, options: .regularExpression) != nil else {
            return trimmed
        }
        if var components = URLComponents(string: trimmed) {
            components.user = nil
            components.password = nil
            if let items = components.queryItems, !items.isEmpty {
                let filtered = items.filter { !sensitiveQueryKeys.contains($0.name.lowercased()) }
                components.queryItems = filtered.isEmpty ? nil : filtered
            }
            if let sanitized = components.string {
                return sanitized
            }
        }
        return fallbackSanitizeURL(trimmed)
    }

    private static func fallbackSanitizeURL(_ url: String) -> String {
        var result = url
        // Remove userinfo before the authority host (scheme://user:pass@host -> scheme://host).
        if let schemeRange = result.range(of: "://") {
            let afterScheme = schemeRange.upperBound
            let rest = result[afterScheme...]
            let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
            let authority = rest[..<authorityEnd]
            if let atIndex = authority.lastIndex(of: "@") {
                result.removeSubrange(afterScheme...atIndex)
            }
        }
        // Strip sensitive query parameters while preserving fragment if present.
        let fragmentSplit = result.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let baseAndQuery = String(fragmentSplit[0])
        let fragment = fragmentSplit.count > 1 ? "#\(fragmentSplit[1])" : ""
        guard let qIndex = baseAndQuery.firstIndex(of: "?") else {
            return result
        }
        let base = String(baseAndQuery[..<qIndex])
        let queryString = String(baseAndQuery[baseAndQuery.index(after: qIndex)...])
        let kept = queryString
            .split(separator: "&", omittingEmptySubsequences: true)
            .filter { pair in
                let name = pair.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
                let decodedName = name.removingPercentEncoding ?? name
                return !sensitiveQueryKeys.contains(decodedName.lowercased())
            }
        if kept.isEmpty {
            return base + fragment
        }
        return "\(base)?\(kept.joined(separator: "&"))\(fragment)"
    }
}
