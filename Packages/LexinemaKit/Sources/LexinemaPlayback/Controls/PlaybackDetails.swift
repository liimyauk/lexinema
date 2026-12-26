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
        MediaTechSpecFormatter.formatContainer(fileFormat: fileFormat, fileExtension: fileExtension)
    }

    public func formatBitrate() -> String {
        MediaTechSpecFormatter.formatBitrate(
            videoBitrate: videoBitrate,
            audioBitrate: audioBitrate,
            fileSizeBytes: fileSizeBytes,
            durationSec: durationSec
        )
    }

    public func formatFps() -> String {
        MediaTechSpecFormatter.formatFps(fps)
    }

    public func formatVideoCodec() -> String {
        MediaTechSpecFormatter.formatVideoCodec(videoFormat, fallback: videoCodec)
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
        MediaTechSpecFormatter.formatBitDepth(hwPixelFormat: hwPixelFormat, pixelFormat: pixelFormat)
    }

    public func formatVideoRange() -> String {
        MediaTechSpecFormatter.formatVideoRange(
            primaries: primaries,
            gamma: gamma,
            colormatrix: colormatrix,
            sigPeak: sigPeak,
            colorLevels: colorLevels
        )
    }

    public func formatAudio() -> String {
        MediaTechSpecFormatter.formatAudio(
            codec: audioCodec,
            channels: audioChannels,
            channelCount: audioChannelCount,
            sampleRate: audioSampleRate
        )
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
}
