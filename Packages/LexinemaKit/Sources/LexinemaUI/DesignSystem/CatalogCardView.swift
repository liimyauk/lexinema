import LexinemaCore
import LexinemaDatabase
import LexinemaScraper
import LexinemaSources
import LexinemaState
import SwiftUI

/// Poster (2:3) or Landscape (16:9) media card with smooth hover elevation,
/// hairline highlight border, unplayed/played/favorite badges, bottom progress bar,
/// source tag, and native SwiftUI `.contextMenu`.
public struct CatalogCardView: View {
    public enum Style: Sendable {
        case poster     // 2:3
        case landscape  // 16:9
    }

    @Environment(\.lexTheme) private var theme

    public let title: String
    public let subtitle: String?
    public let rating: Double?
    public let imageURL: String?
    public let fallbackImageURL: String?
    public let headers: [String: String]
    public let style: Style
    public let progress: Double?
    public let unplayedCount: Int
    public let isFavorite: Bool
    public let isPlayed: Bool
    public let sourceBadge: String?
    public let cornerBadge: String?
    public let localPathForReveal: String?
    public let imageCache: ImageCacheService?
    public let posterStore: PosterStore?

    public let onPlay: () -> Void
    public let onDetails: (() -> Void)?
    public let onToggleFavorite: (() -> Void)?
    public let onTogglePlayed: (() -> Void)?
    public let onRevealInFinder: ((String) -> Void)?
    public let onInfo: (() -> Void)?
    public let infoHelp: String?
    public let reserveSubtitleSpace: Bool

    @State private var isHovered = false
    @State private var hoverTask: Task<Void, Never>?

    public init(
        title: String,
        subtitle: String? = nil,
        rating: Double? = nil,
        imageURL: String? = nil,
        fallbackImageURL: String? = nil,
        headers: [String: String] = [:],
        style: Style = .poster,
        progress: Double? = nil,
        unplayedCount: Int = 0,
        isFavorite: Bool = false,
        isPlayed: Bool = false,
        sourceBadge: String? = nil,
        cornerBadge: String? = nil,
        localPathForReveal: String? = nil,
        imageCache: ImageCacheService? = nil,
        posterStore: PosterStore? = nil,
        onPlay: @escaping () -> Void,
        onDetails: (() -> Void)? = nil,
        onToggleFavorite: (() -> Void)? = nil,
        onTogglePlayed: (() -> Void)? = nil,
        onRevealInFinder: ((String) -> Void)? = nil,
        onInfo: (() -> Void)? = nil,
        infoHelp: String? = nil,
        reserveSubtitleSpace: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.rating = rating
        self.imageURL = imageURL
        self.fallbackImageURL = fallbackImageURL
        self.headers = headers
        self.style = style
        self.progress = progress
        self.unplayedCount = unplayedCount
        self.isFavorite = isFavorite
        self.isPlayed = isPlayed
        self.sourceBadge = sourceBadge
        self.cornerBadge = cornerBadge
        self.localPathForReveal = localPathForReveal
        self.imageCache = imageCache
        self.posterStore = posterStore
        self.onPlay = onPlay
        self.onDetails = onDetails
        self.onToggleFavorite = onToggleFavorite
        self.onTogglePlayed = onTogglePlayed
        self.onRevealInFinder = onRevealInFinder
        self.onInfo = onInfo
        self.infoHelp = infoHelp
        self.reserveSubtitleSpace = reserveSubtitleSpace
    }

    public init(
        item: CatalogItem,
        style: Style = .poster,
        sourceBadge: String? = nil,
        imageCache: ImageCacheService? = nil,
        posterStore: PosterStore? = nil,
        onPlay: @escaping () -> Void,
        onDetails: (() -> Void)? = nil,
        onToggleFavorite: (() -> Void)? = nil,
        onTogglePlayed: (() -> Void)? = nil,
        reserveSubtitleSpace: Bool = false
    ) {
        let subtitle: String? = {
            if let year = item.year, year > 0 { return String(year) }
            return nil
        }()
        self.init(
            title: item.title,
            subtitle: subtitle,
            rating: item.communityRating,
            imageURL: style == .landscape ? (item.stillUrl ?? item.backdropUrl ?? item.posterUrl) : item.posterUrl,
            fallbackImageURL: item.posterUrl,
            headers: item.headers,
            style: style,
            progress: catalogProgressOf(item),
            unplayedCount: item.isSeries ? (item.unplayedItemCount ?? 0) : 0,
            isFavorite: item.favorite,
            isPlayed: item.played,
            sourceBadge: sourceBadge,
            cornerBadge: formatEpisodeCode(season: item.seasonNumber, episode: item.episodeNumber),
            imageCache: imageCache,
            posterStore: posterStore,
            onPlay: onPlay,
            onDetails: onDetails,
            onToggleFavorite: onToggleFavorite,
            onTogglePlayed: onTogglePlayed,
            reserveSubtitleSpace: reserveSubtitleSpace
        )
    }

    private var aspectRatio: CGFloat {
        style == .landscape ? (16.0 / 9.0) : (2.0 / 3.0)
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        let hoverShadow = isHovered ? theme.cardHoverShadows(hovered: true).first : nil

        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .background(theme.palette.card)
                .overlay(alignment: style == .landscape ? .top : .center) {
                    CachedRemoteImage(
                        url: imageURL,
                        fallbackURL: fallbackImageURL,
                        headers: headers,
                        contentMode: .fill,
                        maxPixelSize: style == .landscape ? 560 : 360,
                        imageCache: imageCache,
                        posterStore: posterStore
                    )
                    .scaleEffect(isHovered ? 1.04 : 1.0)
                    .animation(LexMotion.base, value: isHovered)
                }
                .overlay {
                    ZStack {
                        if isHovered {
                            LinearGradient(
                                colors: [.black.opacity(0.18), .black.opacity(0.45)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .transition(.opacity)

                            Circle()
                                .fill(Color.black.opacity(0.48))
                                .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                                .frame(width: 42, height: 42)
                                .overlay {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .offset(x: 1)
                                }
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }

                        // Top-left unplayed or episode badge
                        VStack {
                            HStack(alignment: .top) {
                                if unplayedCount > 0 {
                                    Text(unplayedCount > 99 ? "99+" : "\(unplayedCount)")
                                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(theme.accent))
                                } else if let cornerBadge, !cornerBadge.isEmpty {
                                    Text(cornerBadge)
                                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.65)))
                                }
                                Spacer(minLength: 4)
                                HStack(spacing: 4) {
                                    if isHovered || isFavorite, let onToggleFavorite {
                                        badgeButton(
                                            symbol: isFavorite ? "heart.fill" : "heart",
                                            active: isFavorite,
                                            action: onToggleFavorite
                                        )
                                    }
                                    if isHovered || isPlayed, let onTogglePlayed {
                                        badgeButton(
                                            symbol: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                                            active: isPlayed,
                                            action: onTogglePlayed
                                        )
                                    }
                                }
                            }
                            .padding(6)

                            Spacer(minLength: 0)

                            HStack {
                                if let sourceBadge, !sourceBadge.isEmpty {
                                    Text(sourceBadge)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(.black.opacity(0.62))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
                                                )
                                        )
                                }
                                Spacer()
                                if let onInfo {
                                    Button(action: onInfo) {
                                        Image(systemName: "info.circle")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .frame(width: 24, height: 24)
                                            .background(Circle().fill(.black.opacity(isHovered ? 0.65 : 0.45)))
                                    }
                                    .buttonStyle(.plain)
                                    .opacity(isHovered ? 1.0 : 0.82)
                                    .help(infoHelp ?? (isZh ? "媒体信息" : "Media Info"))
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.bottom, (progress ?? 0) > 0 ? 12 : 6)
                        }

                        // Bottom progress bar (GPU-friendly Capsule scaleEffect)
                        if let progress, progress > 0 {
                            CatalogCardProgressBar(
                                progress: progress,
                                accent: theme.accent
                            )
                        }
                    }
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(theme.cardBorderColor(hovered: isHovered), lineWidth: theme.cardBorderWidth))
                .background {
                    if let hoverShadow {
                        shape
                            .fill(theme.palette.card)
                            .shadow(
                                color: hoverShadow.color,
                                radius: hoverShadow.radius,
                                x: hoverShadow.x,
                                y: hoverShadow.y
                            )
                    }
                }
                .contentShape(shape)
                .onTapGesture(perform: onDetails ?? onPlay)
                .onHover { hovering in
                    hoverTask?.cancel()
                    if hovering {
                        hoverTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 45_000_000)
                            guard !Task.isCancelled else { return }
                            withAnimation(LexMotion.fast) {
                                isHovered = true
                            }
                        }
                    } else {
                        hoverTask = nil
                        withAnimation(LexMotion.fast) {
                            isHovered = false
                        }
                    }
                }
                .onDisappear {
                    hoverTask?.cancel()
                    hoverTask = nil
                }
                .contextMenu {
                    Button(isZh ? "播放" : "Play", action: onPlay)
                    if let onDetails {
                        Button(isZh ? "详情" : "Details", action: onDetails)
                    }
                    if let onInfo {
                        Button(isZh ? "媒体信息" : "Media Info", action: onInfo)
                    }
                    if let onToggleFavorite {
                        Button(
                            isFavorite
                                ? (isZh ? "取消收藏" : "Remove from Favorites")
                                : (isZh ? "收藏" : "Add to Favorites"),
                            action: onToggleFavorite
                        )
                    }
                    if let onTogglePlayed {
                        Button(
                            isPlayed
                                ? (isZh ? "标记为未看" : "Mark Unwatched")
                                : (isZh ? "标记为已看" : "Mark Watched"),
                            action: onTogglePlayed
                        )
                    }
                    if let path = localPathForReveal, let onRevealInFinder {
                        Divider()
                        Button(isZh ? "在访达中显示" : "Reveal in Finder") { onRevealInFinder(path) }
                    }
                }

            CatalogCardMetadataView(
                title: title,
                subtitle: subtitle,
                rating: rating,
                reserveSubtitleSpace: reserveSubtitleSpace,
                primaryColor: theme.palette.textPrimary,
                secondaryColor: theme.palette.textSecondary
            )
            .equatable()
        }
    }

    private func badgeButton(symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? theme.accent : .white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
    }
}

private struct CatalogCardProgressBar: View, Equatable {
    let progress: Double
    let accent: Color

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        VStack {
            Spacer()
            Capsule(style: .continuous)
                .fill(.white.opacity(0.24))
                .overlay {
                    Capsule(style: .continuous)
                        .fill(accent)
                        .scaleEffect(x: clamped, y: 1, anchor: .leading)
                }
                .clipShape(Capsule(style: .continuous))
                .frame(height: 3)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
        }
    }
}

private struct CatalogCardMetadataView: View, Equatable {
    let title: String
    let subtitle: String?
    let rating: Double?
    let reserveSubtitleSpace: Bool
    let primaryColor: Color
    let secondaryColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(primaryColor)
                .lineLimit(1)

            if (subtitle?.isEmpty == false) || ((rating ?? 0) > 0) {
                HStack(spacing: 4) {
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(LexType.tabularFootnote)
                            .foregroundStyle(secondaryColor)
                            .lineLimit(1)
                    }
                    if (subtitle?.isEmpty == false) && ((rating ?? 0) > 0) {
                        Text("·")
                            .font(LexType.footnote)
                            .foregroundStyle(secondaryColor)
                    }
                    if let rating, rating > 0 {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(rgb: 0xFFB020))
                        Text(String(format: "%.1f", rating))
                            .font(LexType.tabularFootnote.weight(.semibold))
                            .foregroundStyle(secondaryColor)
                    }
                }
            } else if reserveSubtitleSpace {
                HStack(spacing: 4) {
                    Text(" ")
                        .font(LexType.tabularFootnote)
                        .lineLimit(1)
                }
                .hidden()
            }
        }
    }
}
