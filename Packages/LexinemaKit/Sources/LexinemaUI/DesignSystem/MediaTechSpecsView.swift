import AppKit
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import SwiftUI

// MARK: - Shared Cache Keys & Pure Helpers

/// Unified sidecar cache key helpers shared between `PlayerViewModel` (writer)
/// and `MediaDetailView` (reader) to guarantee exact key alignment.
public enum MediaTechSpecsCacheKeys {
    /// Returns write keys for a remote media item: versioned + item-level fallback when `versionId` is present.
    public static func remoteWriteKeys(sourceId: String, itemId: String, versionId: String?) -> [String] {
        let sid = sourceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let iid = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !iid.isEmpty else { return [] }
        let itemKey = MediaTechSpecsCache.remoteKey(sourceId: sid, itemId: iid, versionId: nil)
        if let vid = versionId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            return [MediaTechSpecsCache.remoteKey(sourceId: sid, itemId: iid, versionId: vid), itemKey]
        }
        return [itemKey]
    }

    /// Reads cached specs for a remote item/version, preferring the versioned key and falling back to item-level.
    public static func remoteLookup(
        in cache: MediaTechSpecsCache,
        sourceId: String,
        itemId: String,
        versionId: String?
    ) async -> MediaTechSpecs? {
        let sid = sourceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let iid = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !iid.isEmpty else { return nil }
        if let vid = versionId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
            let versionedKey = MediaTechSpecsCache.remoteKey(sourceId: sid, itemId: iid, versionId: vid)
            if let hit = await cache.specs(forKey: versionedKey) {
                return hit
            }
        }
        let itemKey = MediaTechSpecsCache.remoteKey(sourceId: sid, itemId: iid, versionId: nil)
        return await cache.specs(forKey: itemKey)
    }

    /// Cache key for a local SQLite `VersionRow`.
    public static func localKey(for version: VersionRow) -> String {
        MediaTechSpecsCache.localKey(sourceId: "\(version.sourceId)", remoteKey: version.remoteKey)
    }

    /// Reads cached specs for a local `VersionRow`, optionally falling back to a server item-level key
    /// (for server items stored inside the local SQLite library, e.g. Emby item id `"7584"`).
    public static func localLookup(
        in cache: MediaTechSpecsCache,
        version: VersionRow,
        fallbackRemoteSourceId: String? = nil
    ) async -> MediaTechSpecs? {
        if let hit = await cache.specs(forKey: localKey(for: version)) {
            return hit
        }
        if let remoteSid = fallbackRemoteSourceId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !remoteSid.isEmpty,
           !version.remoteKey.isEmpty {
            return await remoteLookup(in: cache, sourceId: remoteSid, itemId: version.remoteKey, versionId: nil)
        }
        return nil
    }
}

/// Pure, testable derivation helpers for `MediaDetailView` and `PlayerViewModel`.
public enum MediaDetailTechSpecsHelper {
    /// Combines runtime label with compact episode spec line (omitting missing components).
    public static func episodeSubtitle(runtimeText: String?, specs: MediaTechSpecs?) -> String? {
        var parts: [String] = []
        if let rt = runtimeText?.trimmingCharacters(in: .whitespacesAndNewlines), !rt.isEmpty {
            parts.append(rt)
        }
        if let line = specs?.compactEpisodeLine, !line.isEmpty {
            parts.append(line)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Combines localized episode number with compact spec line (omitting missing components).
    public static func localEpisodeSubtitle(episodeNumber: Int?, specs: MediaTechSpecs?, isZh: Bool) -> String? {
        var parts: [String] = []
        if let num = episodeNumber {
            parts.append(isZh ? "第 \(num) 集" : "Episode \(num)")
        }
        if let line = specs?.compactEpisodeLine, !line.isEmpty {
            parts.append(line)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Merges a version's server specs with optional post-playback cached fallback specs.
    public static func resolveVersionSpecs(version: MediaVersion?, cachedSpecs: MediaTechSpecs?) -> MediaTechSpecs {
        if let version {
            return version.toTechSpecs().merged(fallback: cachedSpecs)
        }
        return cachedSpecs ?? MediaTechSpecs()
    }

    /// Returns a sanitized display path, rejecting loopback cache-proxy URLs (`127.0.0.1` / `localhost` / `::1`).
    public static func sanitizedDisplayPath(candidates: [String?]) -> String? {
        for raw in candidates {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                continue
            }
            if isLoopbackProxyURL(trimmed) {
                continue
            }
            if let sanitized = MediaTechSpecFormatter.sanitizeFilePath(trimmed) {
                return sanitized
            }
        }
        return nil
    }

    public static func isLoopbackProxyURL(_ raw: String) -> Bool {
        guard let host = URLComponents(string: raw)?.host?.lowercased() else {
            let lower = raw.lowercased()
            return lower.contains("://127.0.0.1") || lower.contains("://localhost") || lower.contains("://[::1]")
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

// MARK: - Inspector Payload

public struct MediaTechSpecsInspectorPayload: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let versions: [MediaVersion]
    public let specsByVersionId: [String: MediaTechSpecs]
    public let fallbackSpecs: MediaTechSpecs

    public init(
        id: String,
        title: String,
        versions: [MediaVersion] = [],
        specsByVersionId: [String: MediaTechSpecs] = [:],
        fallbackSpecs: MediaTechSpecs = MediaTechSpecs()
    ) {
        self.id = id
        self.title = title
        self.versions = versions
        self.specsByVersionId = specsByVersionId
        self.fallbackSpecs = fallbackSpecs
    }

    public func resolvedSpecs(versionIndex: Int) -> MediaTechSpecs {
        if !versions.isEmpty {
            let clamped = min(max(versionIndex, 0), versions.count - 1)
            let version = versions[clamped]
            if let precomputed = specsByVersionId[version.id] {
                return precomputed
            }
            return version.toTechSpecs().merged(fallback: fallbackSpecs.isEmpty ? nil : fallbackSpecs)
        }
        return fallbackSpecs
    }
}

// MARK: - Hero Micro-Badges Row

public struct MediaTechBadgesRow: View, Equatable {
    public let specs: MediaTechSpecs
    public let prefixBadge: String?

    @Environment(\.lexTheme) private var theme

    public init(specs: MediaTechSpecs, prefixBadge: String? = nil) {
        self.specs = specs
        self.prefixBadge = prefixBadge
    }

    public nonisolated static func == (lhs: MediaTechBadgesRow, rhs: MediaTechBadgesRow) -> Bool {
        lhs.specs == rhs.specs && lhs.prefixBadge == rhs.prefixBadge
    }

    private static let accentedTokens: Set<String> = ["4K", "8K", "DV", "HDR10", "HDR10+", "HLG"]

    public var body: some View {
        let badges = specs.heroBadges
        let trimmedPrefix = prefixBadge?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPrefix = trimmedPrefix?.isEmpty == false

        if hasPrefix || !badges.isEmpty {
            HStack(spacing: 6) {
                if let prefix = trimmedPrefix, !prefix.isEmpty {
                    badgeCapsule(text: prefix, accented: true)
                }
                ForEach(badges, id: \.self) { badge in
                    badgeCapsule(text: badge, accented: Self.accentedTokens.contains(badge))
                }
            }
        } else {
            EmptyView()
        }
    }

    private func badgeCapsule(text: String, accented: Bool) -> some View {
        let fill: Color = accented
            ? theme.accent.opacity(theme.isLight ? 0.14 : 0.22)
            : theme.palette.card.opacity(theme.isClassic ? 1.0 : 0.85)
        let border: Color = accented
            ? theme.accent.opacity(theme.isLight ? 0.35 : 0.45)
            : theme.palette.divider
        let foreground: Color = accented
            ? (theme.isLight ? theme.accent : .white)
            : theme.palette.textPrimary

        return Text(text)
            .font(LexType.tabularCaption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 2.5)
            .background(
                Capsule(style: .continuous)
                    .fill(fill)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(border, lineWidth: theme.isClassic ? 0.75 : 0.5)
                    )
            )
            .lineLimit(1)
    }
}

// MARK: - Collapsible Media Tech Specs Card (Movies)

public struct MediaTechSpecsCard: View, Equatable {
    public let specs: MediaTechSpecs

    @Environment(\.lexTheme) private var theme
    @State private var isExpanded = false

    public init(specs: MediaTechSpecs) {
        self.specs = specs
    }

    public nonisolated static func == (lhs: MediaTechSpecsCard, rhs: MediaTechSpecsCard) -> Bool {
        lhs.specs == rhs.specs
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    public var body: some View {
        if !specs.isEmpty {
            SwiftUIGlassSurface(
                cornerRadius: theme.cardRadius,
                material: .ultraThin,
                showShadow: !theme.isClassic
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(LexMotion.fast) {
                            isExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            HStack(spacing: 7) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                                Text(isZh ? "媒体信息" : "Media Info")
                                    .font(LexType.headline)
                                    .foregroundStyle(theme.palette.textPrimary)
                            }
                            .fixedSize(horizontal: true, vertical: false)

                            if let summary = specs.collapsedSummaryLine, !summary.isEmpty {
                                Text(summary)
                                    .font(LexType.tabularFootnote)
                                    .foregroundStyle(theme.palette.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        Divider()
                            .overlay(theme.palette.divider)
                            .padding(.horizontal, 16)

                        MediaTechSpecsDetailGrid(specs: specs)
                            .equatable()
                            .padding(16)
                    }
                }
            }
        }
    }
}

// MARK: - Detail Grid (Shared by Card & Episode Inspector Sheet)

public struct MediaTechSpecsDetailGrid: View, Equatable {
    public let specs: MediaTechSpecs

    @Environment(\.lexTheme) private var theme
    @State private var copiedPath = false

    public init(specs: MediaTechSpecs) {
        self.specs = specs
    }

    public nonisolated static func == (lhs: MediaTechSpecsDetailGrid, rhs: MediaTechSpecsDetailGrid) -> Bool {
        lhs.specs == rhs.specs
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    public var body: some View {
        let videoRows = buildVideoRows()
        let fileRows = buildFileRows()
        let hasAudio = !specs.audioStreams.isEmpty
        let hasSubs = !specs.subtitleStreams.isEmpty

        VStack(alignment: .leading, spacing: 18) {
            if !videoRows.isEmpty {
                section(title: isZh ? "视频" : "Video", symbol: "film") {
                    keyValueGrid(rows: videoRows, columnCount: 3)
                }
            }

            if hasAudio {
                section(title: isZh ? "音频" : "Audio", symbol: "waveform") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(specs.audioStreams.enumerated()), id: \.offset) { idx, stream in
                            audioRow(index: idx + 1, stream: stream)
                        }
                    }
                }
            }

            if hasSubs {
                section(title: isZh ? "字幕" : "Subtitles", symbol: "captions.bubble") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(specs.subtitleStreams.enumerated()), id: \.offset) { idx, stream in
                            subtitleRow(index: idx + 1, stream: stream)
                        }
                    }
                }
            }

            if !fileRows.isEmpty || (specs.filePath?.isEmpty == false) {
                section(title: isZh ? "文件" : "File", symbol: "doc") {
                    VStack(alignment: .leading, spacing: 10) {
                        if !fileRows.isEmpty {
                            keyValueGrid(rows: fileRows, columnCount: fileRows.count == 4 ? 2 : 3)
                        }
                        if let path = specs.filePath, !path.isEmpty {
                            filePathRow(path)
                        }
                    }
                }
            }
        }
    }

    private func section<Content: View>(
        title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                Text(title)
                    .font(LexType.caption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
            }
            content()
        }
    }

    private func keyValueGrid(rows: [(label: String, value: String)], columnCount: Int = 3) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 110), spacing: 14, alignment: .topLeading),
            count: max(1, columnCount)
        )
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.label)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.textTertiary)
                    Text(row.value)
                        .font(LexType.tabularFootnote.weight(.medium))
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func audioRow(index: Int, stream: MediaAudioStreamInfo) -> some View {
        var details: [String] = []
        let formatted = MediaTechSpecFormatter.formatAudio(
            codec: stream.codec,
            channels: stream.channelLayout,
            channelCount: stream.channels ?? 0,
            sampleRate: stream.sampleRate ?? 0
        )
        if formatted != "—" {
            details.append(formatted)
        }
        if let profile = stream.profile, !profile.isEmpty, profile.lowercased().contains("atmos") {
            details.append("Atmos")
        }
        if let bps = stream.bitrate, bps > 0 {
            let br = MediaTechSpecFormatter.formatBitrate(bps: bps)
            if br != "—" { details.append(br) }
        }
        let lang = stream.language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = stream.title?.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 8) {
            Text("#\(index)")
                .font(LexType.tabularCaption.weight(.semibold))
                .foregroundStyle(theme.palette.textTertiary)
                .frame(width: 24, alignment: .leading)

            if let lang, !lang.isEmpty {
                tagPill(lang.uppercased())
            }

            Text(details.isEmpty ? (stream.displayTitle ?? (isZh ? "音轨" : "Audio")) : details.joined(separator: " · "))
                .font(LexType.tabularFootnote.weight(.medium))
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)

            if stream.isDefault {
                tagPill(isZh ? "默认" : "Default", accented: true)
            }

            if let title, !title.isEmpty {
                Text(title)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func subtitleRow(index: Int, stream: MediaSubtitleStreamInfo) -> some View {
        let lang = stream.language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let codec = stream.codec?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let title = stream.title?.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 8) {
            Text("#\(index)")
                .font(LexType.tabularCaption.weight(.semibold))
                .foregroundStyle(theme.palette.textTertiary)
                .frame(width: 24, alignment: .leading)

            if let lang, !lang.isEmpty {
                tagPill(lang.uppercased())
            }

            if let codec, !codec.isEmpty {
                Text(codec)
                    .font(LexType.tabularFootnote.weight(.medium))
                    .foregroundStyle(theme.palette.textPrimary)
            }

            tagPill(stream.isExternal ? (isZh ? "外挂" : "External") : (isZh ? "内封" : "Embedded"))

            if stream.isDefault {
                tagPill(isZh ? "默认" : "Default", accented: true)
            }

            if stream.isForced {
                tagPill(isZh ? "强制" : "Forced")
            }

            if let title, !title.isEmpty {
                Text(title)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func filePathRow(_ path: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isZh ? "路径" : "Path")
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.textTertiary)
                Text(path)
                    .font(LexType.tabularCaption)
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
            Spacer(minLength: 8)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
                copiedPath = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedPath = false
                }
            } label: {
                Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(copiedPath ? LexTheme.success : theme.palette.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.palette.card.opacity(0.9))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(theme.palette.divider, lineWidth: 0.5)
                            )
                    )
            }
            .buttonStyle(.plain)
            .help(isZh ? "复制路径" : "Copy path")
        }
    }

    private func tagPill(_ text: String, accented: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(accented ? theme.accent : theme.palette.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                Capsule(style: .continuous)
                    .fill(accented ? theme.accent.opacity(theme.isLight ? 0.14 : 0.22) : theme.palette.card)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(accented ? theme.accent.opacity(0.35) : theme.palette.divider, lineWidth: 0.5)
                    )
            )
            .lineLimit(1)
    }

    private func buildVideoRows() -> [(label: String, value: String)] {
        guard let v = specs.video else { return [] }
        var rows: [(String, String)] = []

        let codecBase = MediaTechSpecFormatter.formatVideoCodec(v.codec)
        if codecBase != "—" {
            if let profile = v.profile?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty {
                rows.append((isZh ? "编码" : "Codec", "\(codecBase) · \(profile)"))
            } else {
                rows.append((isZh ? "编码" : "Codec", codecBase))
            }
        }

        if let dims = MediaTechSpecFormatter.formatResolutionDimensions(width: v.width, height: v.height) {
            if let badge = MediaTechSpecFormatter.formatResolutionBadge(width: v.width, height: v.height) {
                rows.append((isZh ? "分辨率" : "Resolution", "\(dims) (\(badge))"))
            } else {
                rows.append((isZh ? "分辨率" : "Resolution", dims))
            }
        } else if let badge = MediaTechSpecFormatter.formatResolutionBadge(width: v.width, height: v.height) {
            rows.append((isZh ? "分辨率" : "Resolution", badge))
        }

        let fps = MediaTechSpecFormatter.formatFps(v.frameRate)
        if fps != "—" {
            rows.append((isZh ? "帧率" : "Frame Rate", fps))
        }

        let bitDepth = MediaTechSpecFormatter.formatBitDepth(bitDepth: v.bitDepth)
        if bitDepth != "—" {
            rows.append((isZh ? "位深" : "Bit Depth", bitDepth))
        }

        let range = MediaTechSpecFormatter.formatVideoRange(
            primaries: v.colorPrimaries,
            gamma: v.colorTransfer,
            colormatrix: v.colorSpace,
            videoRange: v.videoRange,
            videoRangeType: v.videoRangeType
        )
        if range != "—" {
            rows.append((isZh ? "动态范围" : "Dynamic Range", range))
        }

        let bitrate = MediaTechSpecFormatter.formatBitrate(bps: v.bitrate)
        if bitrate != "—" {
            rows.append((isZh ? "视频码率" : "Video Bitrate", bitrate))
        }

        return rows
    }

    private func buildFileRows() -> [(label: String, value: String)] {
        var rows: [(String, String)] = []

        let container = MediaTechSpecFormatter.formatContainer(fileFormat: specs.container)
        if container != "—" {
            rows.append((isZh ? "容器" : "Container", container.uppercased()))
        }

        if let size = MediaTechSpecFormatter.formatFileSize(specs.sizeBytes) {
            rows.append((isZh ? "文件大小" : "File Size", size))
        }

        let totalBitrate = MediaTechSpecFormatter.formatBitrate(bps: specs.bitrate)
        if totalBitrate != "—" {
            rows.append((isZh ? "总码率" : "Total Bitrate", totalBitrate))
        }

        if let label = specs.sourceLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            rows.append((isZh ? "版本 / 来源" : "Version / Source", label))
        }

        return rows
    }
}

// MARK: - Episode Inspector Sheet

public struct MediaTechSpecsInspectorSheet: View {
    public let payload: MediaTechSpecsInspectorPayload

    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var selectedVersionIndex = 0

    public init(payload: MediaTechSpecsInspectorPayload) {
        self.payload = payload
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    public var body: some View {
        let activeSpecs = payload.resolvedSpecs(versionIndex: selectedVersionIndex)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(theme.accent)
                Text(payload.title)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(isZh ? "关闭" : "Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            if payload.versions.count > 1 {
                HStack(spacing: 8) {
                    Text(isZh ? "版本" : "Version")
                        .font(LexType.caption.weight(.semibold))
                        .foregroundStyle(theme.palette.textSecondary)
                    Picker("", selection: $selectedVersionIndex) {
                        ForEach(Array(payload.versions.enumerated()), id: \.offset) { idx, ver in
                            Text(ver.displayLabel).tag(idx)
                        }
                    }
                    .labelsHidden()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            Divider().overlay(theme.palette.divider)

            if activeSpecs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "film")
                        .font(.system(size: 28))
                        .foregroundStyle(theme.palette.textTertiary)
                    Text(
                        isZh
                            ? "暂无详细媒体信息，播放一次后将自动记录完整编码与音轨信息"
                            : "No detailed media info yet. Play once to record full specs automatically."
                    )
                    .font(LexType.body)
                    .foregroundStyle(theme.palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        if !activeSpecs.heroBadges.isEmpty {
                            MediaTechBadgesRow(specs: activeSpecs)
                                .equatable()
                        }
                        MediaTechSpecsDetailGrid(specs: activeSpecs)
                            .equatable()
                    }
                    .padding(20)
                }
            }
        }
        .frame(minWidth: 460, idealWidth: 540, minHeight: 280, idealHeight: 400)
        .background(theme.palette.background)
    }
}
