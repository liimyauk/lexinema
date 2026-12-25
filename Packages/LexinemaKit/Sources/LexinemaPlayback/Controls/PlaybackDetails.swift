import Foundation
import LexinemaCore

/// One labeled row in the Playback Details inspector panel.
public struct PlaybackDetailRow: Sendable, Equatable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// Snapshot of video/audio/decoder/buffer diagnostics (port of `lib/playback/playback_details.dart`).
public struct PlaybackDetailsSnapshot: Sendable, Equatable {
    public var protocolName: String
    public var fileExtension: String
    public var throughCache: Bool
    public var isRemote: Bool
    public var fileFormat: String
    public var fileSizeBytes: Int?
    public var durationSec: Double
    public var videoFormat: String
    public var videoCodec: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var videoBitrate: Int
    public var audioBitrate: Int
    public var pixelFormat: String
    public var hwPixelFormat: String
    public var hwdecCurrent: String
    public var gamma: String
    public var primaries: String
    public var colormatrix: String
    public var sigPeak: Double
    public var colorLevels: String
    public var audioCodec: String
    public var audioChannels: String
    public var audioChannelCount: Int
    public var audioSampleRate: Int
    public var cacheDurationSec: Double
    public var cacheSpeedBytesPerSec: Double

    public init(
        protocolName: String = "",
        fileExtension: String = "",
        throughCache: Bool = false,
        isRemote: Bool = false,
        fileFormat: String = "",
        fileSizeBytes: Int? = nil,
        durationSec: Double = 0,
        videoFormat: String = "",
        videoCodec: String = "",
        width: Int = 0,
        height: Int = 0,
        fps: Double = 0,
        videoBitrate: Int = 0,
        audioBitrate: Int = 0,
        pixelFormat: String = "",
        hwPixelFormat: String = "",
        hwdecCurrent: String = "",
        gamma: String = "",
        primaries: String = "",
        colormatrix: String = "",
        sigPeak: Double = 0,
        colorLevels: String = "",
        audioCodec: String = "",
        audioChannels: String = "",
        audioChannelCount: Int = 0,
        audioSampleRate: Int = 0,
        cacheDurationSec: Double = 0,
        cacheSpeedBytesPerSec: Double = 0
    ) {
        self.protocolName = protocolName
        self.fileExtension = fileExtension
        self.throughCache = throughCache
        self.isRemote = isRemote
        self.fileFormat = fileFormat
        self.fileSizeBytes = fileSizeBytes
        self.durationSec = durationSec
        self.videoFormat = videoFormat
        self.videoCodec = videoCodec
        self.width = width
        self.height = height
        self.fps = fps
        self.videoBitrate = videoBitrate
        self.audioBitrate = audioBitrate
        self.pixelFormat = pixelFormat
        self.hwPixelFormat = hwPixelFormat
        self.hwdecCurrent = hwdecCurrent
        self.gamma = gamma
        self.primaries = primaries
        self.colormatrix = colormatrix
        self.sigPeak = sigPeak
        self.colorLevels = colorLevels
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
        self.audioChannelCount = audioChannelCount
        self.audioSampleRate = audioSampleRate
        self.cacheDurationSec = cacheDurationSec
        self.cacheSpeedBytesPerSec = cacheSpeedBytesPerSec
    }

    public func buildRows() -> [PlaybackDetailRow] {
        let zh = S.currentLanguage == .simplifiedChinese
        var rows: [PlaybackDetailRow] = [
            PlaybackDetailRow(label: S.playerKernel, value: "mpv"),
            PlaybackDetailRow(label: S.protocol, value: formatProtocol(zh: zh)),
            PlaybackDetailRow(label: S.format, value: formatContainer()),
            PlaybackDetailRow(
                label: S.fileSize,
                value: (fileSizeBytes ?? 0) > 0 ? formatBytes(fileSizeBytes!) : "—"
            ),
            PlaybackDetailRow(label: S.bitrate, value: formatBitrate()),
            PlaybackDetailRow(
                label: S.resolution,
                value: (width > 0 && height > 0) ? "\(width) × \(height)" : "—"
            ),
            PlaybackDetailRow(label: zh ? "帧率" : "Frame rate", value: formatFps()),
            PlaybackDetailRow(label: S.encoding, value: formatVideoCodec()),
            PlaybackDetailRow(label: zh ? "解码" : "Decoder", value: formatDecoder(zh: zh)),
            PlaybackDetailRow(label: S.bitDepth, value: formatBitDepth()),
            PlaybackDetailRow(label: S.videoRange, value: formatVideoRange()),
            PlaybackDetailRow(label: zh ? "音频" : "Audio", value: formatAudio()),
        ]
        if isRemote && (cacheDurationSec > 0 || cacheSpeedBytesPerSec > 0) {
            rows.append(PlaybackDetailRow(label: zh ? "缓冲" : "Buffer", value: formatBuffer()))
        }
        return rows
    }

    public func formatProtocol(zh: Bool = S.currentLanguage == .simplifiedChinese) -> String {
        let base = protocolName.isEmpty ? "—" : protocolName
        guard base != "—", throughCache else { return base }
        return "\(base) · \(zh ? "缓存代理" : "cached")"
    }

    public func formatContainer() -> String {
        let ext = fileExtension.lowercased()
        let raw = fileFormat.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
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

    public func formatBitrate() -> String {
        var bps = videoBitrate + max(0, audioBitrate)
        if bps <= 0, let size = fileSizeBytes, size > 0, durationSec > 1 {
            bps = Int(((Double(size) * 8.0) / durationSec).rounded())
        }
        guard bps > 0 else { return "—" }
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", Double(bps) / 1_000_000.0)
        }
        return "\(Int((Double(bps) / 1_000.0).rounded())) kbps"
    }

    public func formatFps() -> String {
        guard fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    public func formatVideoCodec() -> String {
        let key = (videoFormat.isEmpty ? videoCodec : videoFormat)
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
        return videoFormat.isEmpty ? videoCodec : videoFormat.uppercased()
    }

    public func formatDecoder(zh: Bool = S.currentLanguage == .simplifiedChinese) -> String {
        let hw = hwdecCurrent.trimmingCharacters(in: .whitespacesAndNewlines)
        if hw.isEmpty || hw == "no" || hw == "none" {
            return zh ? "软件解码" : "Software"
        }
        let name: String
        switch hw.lowercased() {
        case "videotoolbox", "videotoolbox-copy": name = "VideoToolbox"
        case "d3d11va", "d3d11va-copy": name = "D3D11VA"
        case "dxva2", "dxva2-copy": name = "DXVA2"
        case "vaapi", "vaapi-copy": name = "VA-API"
        case "nvdec", "nvdec-copy": name = "NVDEC"
        case "vulkan", "vulkan-copy": name = "Vulkan"
        default: name = hw
        }
        return zh ? "硬件解码 (\(name))" : "Hardware (\(name))"
    }

    public func formatBitDepth() -> String {
        let hwFmt = hwPixelFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let swFmt = pixelFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let primary = hwFmt.isEmpty ? swFmt : hwFmt
        guard !primary.isEmpty else { return "—" }
        if let bits = Self.parseBitDepth(primary) {
            return "\(bits)-bit"
        }
        if !hwFmt.isEmpty && !swFmt.isEmpty, let fallback = Self.parseBitDepth(swFmt) {
            return "\(fallback)-bit"
        }
        return "—"
    }

    public func formatVideoRange() -> String {
        let cm = colormatrix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let g = gamma.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let p = primaries.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let range: String
        if cm == "dolbyvision" || cm.contains("dolby") {
            range = "Dolby Vision"
        } else if g == "pq" || g == "smpte2084" {
            range = "HDR10"
        } else if g == "hlg" || g == "arib-std-b67" {
            range = "HLG"
        } else if sigPeak > 1.05 {
            range = "HDR"
        } else if !g.isEmpty || !p.isEmpty || !cm.isEmpty || !colorLevels.isEmpty {
            range = "SDR"
        } else {
            return "—"
        }

        let gamut: String
        switch p {
        case "bt.2020": gamut = "BT.2020"
        case "display-p3", "dci-p3": gamut = "P3"
        case "bt.709": gamut = "BT.709"
        default: gamut = ""
        }
        if !gamut.isEmpty && range != "Dolby Vision" {
            return "\(range) · \(gamut)"
        }
        return range
    }

    public func formatAudio() -> String {
        var parts: [String] = []
        let codec = Self.normalizeAudioCodec(audioCodec)
        if !codec.isEmpty { parts.append(codec) }
        let ch = Self.normalizeChannels(audioChannels, count: audioChannelCount)
        if !ch.isEmpty { parts.append(ch) }
        if audioSampleRate > 0 {
            let khz = Double(audioSampleRate) / 1000.0
            let label = abs(khz - khz.rounded()) < 0.05
                ? "\(Int(khz.rounded())) kHz"
                : String(format: "%.1f kHz", khz)
            parts.append(label)
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    public func formatBuffer() -> String {
        var parts: [String] = []
        if cacheDurationSec > 0 {
            parts.append(String(format: "%.1fs", cacheDurationSec))
        }
        if cacheSpeedBytesPerSec > 0 {
            parts.append("\(formatBytes(Int(cacheSpeedBytesPerSec.rounded())))/s")
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    public static func extensionOf(_ target: StreamTarget?) -> String {
        if let local = target?.localPath, !local.isEmpty {
            return extractExtension(from: local)
        }
        if let url = target?.url, !url.isEmpty {
            let path = URL(string: url)?.path ?? url
            return extractExtension(from: path)
        }
        return ""
    }

    public static func localFileSize(_ target: StreamTarget?) -> Int? {
        guard let path = target?.localPath, !path.isEmpty,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.intValue else {
            return nil
        }
        return size
    }

    public static func protocolOf(_ item: QueueItem?) -> String {
        guard let target = item?.target else { return "" }
        if let url = target.url, !url.isEmpty {
            return URL(string: url)?.scheme?.lowercased() ?? ""
        }
        if let local = target.localPath, !local.isEmpty {
            return "file"
        }
        return ""
    }

    private static func extractExtension(from path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex, dot < name.index(before: name.endIndex) else {
            return ""
        }
        return name[name.index(after: dot)...].lowercased()
    }

    private static func parseBitDepth(_ fmt: String) -> Int? {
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

    private static func normalizeAudioCodec(_ raw: String) -> String {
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
        if s.hasPrefix("pcm_") { return "PCM" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private static func normalizeChannels(_ hr: String, count: Int) -> String {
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
}
