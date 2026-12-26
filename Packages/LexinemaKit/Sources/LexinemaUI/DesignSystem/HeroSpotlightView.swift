import LexinemaCore
import LexinemaDatabase
import LexinemaScraper
import SwiftUI

public struct HeroSpotlightSlide: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let overview: String?
    public let imageURL: String?
    public let fallbackImageURL: String?
    public let headers: [String: String]
    public let rating: Double?
    public let year: Int?
    public let genres: [String]
    public let qualityBadge: String?
    public let sourceLabel: String?
    public let progress: Double?
    public let isFavorite: Bool

    public var formattedYear: String? {
        guard let year, year > 0 else { return nil }
        return String(year)
    }

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        overview: String? = nil,
        imageURL: String? = nil,
        fallbackImageURL: String? = nil,
        headers: [String: String] = [:],
        rating: Double? = nil,
        year: Int? = nil,
        genres: [String] = [],
        qualityBadge: String? = nil,
        sourceLabel: String? = nil,
        progress: Double? = nil,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.overview = overview
        self.imageURL = imageURL
        self.fallbackImageURL = fallbackImageURL
        self.headers = headers
        self.rating = rating
        self.year = year
        self.genres = genres
        self.qualityBadge = qualityBadge
        self.sourceLabel = sourceLabel
        self.progress = progress
        self.isFavorite = isFavorite
    }
}

/// Full-bleed Hero spotlight banner with crossfade transitions, bottom background fade,
/// metadata badges, action buttons, prev/next arrows, and pagination indicators.
public struct HeroSpotlightView: View {
    @Environment(\.lexTheme) private var theme

    public let slides: [HeroSpotlightSlide]
    public let height: CGFloat
    public let imageCache: ImageCacheService?
    public let posterStore: PosterStore?
    public let onPlay: (HeroSpotlightSlide) -> Void
    public let onDetails: ((HeroSpotlightSlide) -> Void)?
    public let onToggleFavorite: ((HeroSpotlightSlide) -> Void)?

    @State private var currentIndex = 0

    public init(
        slides: [HeroSpotlightSlide],
        height: CGFloat = 340,
        imageCache: ImageCacheService? = nil,
        posterStore: PosterStore? = nil,
        onPlay: @escaping (HeroSpotlightSlide) -> Void,
        onDetails: ((HeroSpotlightSlide) -> Void)? = nil,
        onToggleFavorite: ((HeroSpotlightSlide) -> Void)? = nil
    ) {
        self.slides = slides
        self.height = height
        self.imageCache = imageCache
        self.posterStore = posterStore
        self.onPlay = onPlay
        self.onDetails = onDetails
        self.onToggleFavorite = onToggleFavorite
    }

    private var activeSlide: HeroSpotlightSlide? {
        guard !slides.isEmpty else { return nil }
        return slides[currentIndex % slides.count]
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    public nonisolated static func playButtonTitle(isZh: Bool) -> String {
        isZh ? "播放" : "Play"
    }

    public nonisolated static func detailsButtonTitle(isZh: Bool) -> String {
        isZh ? "详情" : "Details"
    }

    public nonisolated static func favoriteHelpTitle(isFavorite: Bool, isZh: Bool) -> String {
        if isZh {
            return isFavorite ? "取消收藏" : "收藏"
        }
        return isFavorite ? "Remove Favorite" : "Favorite"
    }

    public var body: some View {
        if let slide = activeSlide {
            ZStack {
                // Background art crossfade strictly locked to container bounds (no GeometryReader)
                Color.clear
                    .overlay(alignment: .top) {
                        ZStack {
                            if let imageURL = slide.imageURL, !imageURL.isEmpty {
                                CachedRemoteImage(
                                    url: imageURL,
                                    fallbackURL: slide.fallbackImageURL,
                                    headers: slide.headers,
                                    contentMode: .fill,
                                    maxPixelSize: 1440,
                                    imageCache: imageCache,
                                    posterStore: posterStore
                                )
                            } else {
                                LinearGradient(
                                    colors: [Color(rgb: 0x1F2230), Color(rgb: 0x0E1016)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                        }
                        .id(slide.id)
                        .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                    }
                    .clipped()

                // Soft top contrast scrim so floating top bar capsules stay crisp
                LinearGradient(
                    stops: theme.isLight
                        ? [
                            .init(color: theme.palette.background.opacity(0.62), location: 0.0),
                            .init(color: theme.palette.background.opacity(0.24), location: 0.48),
                            .init(color: .clear, location: 1.0),
                        ]
                        : [
                            .init(color: .black.opacity(0.46), location: 0.0),
                            .init(color: .black.opacity(0.18), location: 0.50),
                            .init(color: .clear, location: 1.0),
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 92)
                .frame(maxHeight: .infinity, alignment: .top)

                // Left contrast scrim
                LinearGradient(
                    stops: theme.isLight
                        ? [
                            .init(color: theme.palette.background.opacity(0.88), location: 0.0),
                            .init(color: theme.palette.background.opacity(0.42), location: 0.52),
                            .init(color: .clear, location: 1.0),
                        ]
                        : [
                            .init(color: .black.opacity(0.80), location: 0.0),
                            .init(color: .black.opacity(0.36), location: 0.52),
                            .init(color: .black.opacity(0.08), location: 1.0),
                        ],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                // Bottom fade into window background
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .clear, location: 0.56),
                        .init(color: theme.palette.background.opacity(0.82), location: 0.88),
                        .init(color: theme.palette.background, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Content overlay
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        if let sourceLabel = slide.sourceLabel, !sourceLabel.isEmpty {
                            Text(sourceLabel)
                                .font(LexType.caption.weight(.semibold))
                                .foregroundStyle(primaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(primaryText.opacity(0.14)))
                        }

                        Text(slide.title)
                            .font(LexType.display)
                            .foregroundStyle(primaryText)
                            .lineLimit(2)

                        metadataRow(slide)

                        if let subtitle = slide.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(LexType.body.weight(.medium))
                                .foregroundStyle(secondaryText)
                                .lineLimit(1)
                        }

                        if let overview = slide.overview, !overview.isEmpty {
                            Text(overview)
                                .font(LexType.body)
                                .foregroundStyle(secondaryText)
                                .lineLimit(2)
                                .frame(maxWidth: 500, alignment: .leading)
                        }

                        if let progress = slide.progress, progress > 0 {
                            ZStack(alignment: .leading) {
                                Capsule().fill(primaryText.opacity(0.18))
                                Capsule()
                                    .fill(theme.accent)
                                    .frame(width: 200 * min(max(progress, 0), 1))
                            }
                            .frame(width: 200, height: 4)
                        }

                        actionRow(slide)
                            .padding(.top, 4)
                    }

                    Spacer(minLength: 100)

                    if slides.count > 1 {
                        HStack(spacing: 6) {
                            ForEach(Array(slides.enumerated()), id: \.offset) { idx, _ in
                                Capsule()
                                    .fill(idx == currentIndex ? primaryText : primaryText.opacity(0.38))
                                    .frame(width: idx == currentIndex ? 20 : 7, height: 7)
                                    .onTapGesture {
                                        withAnimation(LexMotion.base) { currentIndex = idx }
                                    }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            Capsule(style: .continuous)
                                .fill(theme.isLight ? Color.white.opacity(0.86) : Color.black.opacity(0.45))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            theme.isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.16),
                                            lineWidth: 0.5
                                        )
                                )
                        }
                        .padding(.bottom, 4)
                    }
                }
                .padding(.horizontal, LexSpace.gutter)
                .padding(.top, 64)
                .padding(.bottom, 22)

                // Isolated hover navigation arrows (only mounted while hovering)
                if slides.count > 1 {
                    HeroHoverArrowsOverlay(
                        onPrevious: { step(by: -1) },
                        onNext: { step(by: 1) }
                    )
                }
            }
            .frame(height: height)
            .clipped()
        }
    }

    private var primaryText: Color {
        theme.isLight ? Color(rgb: 0x1D1D1F) : .white
    }

    private var secondaryText: Color {
        theme.isLight ? Color(rgb: 0x3A3A3C) : .white.opacity(0.75)
    }

    @ViewBuilder
    private func metadataRow(_ slide: HeroSpotlightSlide) -> some View {
        HStack(spacing: 10) {
            if let rating = slide.rating, rating > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(rgb: 0xFF3B30))
                    Text(String(format: "%.1f", rating))
                        .font(LexType.tabularBody.weight(.bold))
                        .foregroundStyle(primaryText)
                }
            }
            if let yearText = slide.formattedYear {
                Text(yearText)
                    .font(LexType.tabularBody.weight(.medium))
                    .foregroundStyle(secondaryText)
            }
            if !slide.genres.isEmpty {
                Text(slide.genres.prefix(3).joined(separator: " · "))
                    .font(LexType.body.weight(.medium))
                    .foregroundStyle(primaryText)
            }
            if let badge = slide.qualityBadge, !badge.isEmpty {
                Text(badge)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(primaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(secondaryText.opacity(0.55), lineWidth: 1)
                    )
            }
        }
    }

    @ViewBuilder
    private func actionRow(_ slide: HeroSpotlightSlide) -> some View {
        HStack(spacing: 10) {
            Button {
                onPlay(slide)
            } label: {
                Label(Self.playButtonTitle(isZh: isZh), systemImage: "play.fill")
                    .font(LexType.body.weight(.bold))
                    .foregroundStyle(Color(rgb: 0x111114))
                    .padding(.horizontal, 26)
                    .padding(.vertical, 10)
                    .background(
                        Capsule()
                            .fill(.white)
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        theme.isLight ? Color.black.opacity(0.08) : .clear,
                                        lineWidth: 0.5
                                    )
                            )
                            .shadow(
                                color: .black.opacity(theme.isLight ? 0.08 : 0.18),
                                radius: 6,
                                x: 0,
                                y: 2
                            )
                    )
            }
            .buttonStyle(.plain)

            if let onDetails {
                Button {
                    onDetails(slide)
                } label: {
                    SwiftUIGlassSurface(
                        cornerRadius: theme.pillRadius,
                        material: .ultraThin,
                        padding: EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16),
                        showShadow: theme.isLight
                    ) {
                        Label(Self.detailsButtonTitle(isZh: isZh), systemImage: "info.circle")
                            .font(LexType.body.weight(.semibold))
                            .foregroundStyle(primaryText)
                    }
                }
                .buttonStyle(.plain)
            }

            if let onToggleFavorite {
                Button {
                    onToggleFavorite(slide)
                } label: {
                    SwiftUIGlassSurface(
                        cornerRadius: 20,
                        material: .ultraThin,
                        padding: EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10),
                        showShadow: theme.isLight
                    ) {
                        Image(systemName: slide.isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(slide.isFavorite ? theme.accent : primaryText)
                    }
                }
                .buttonStyle(.plain)
                .help(Self.favoriteHelpTitle(isFavorite: slide.isFavorite, isZh: isZh))
            }
        }
    }

    private func step(by delta: Int) {
        guard !slides.isEmpty else { return }
        withAnimation(LexMotion.base) {
            currentIndex = (currentIndex + delta + slides.count) % slides.count
        }
    }
}

private struct HeroHoverArrowsOverlay: View {
    let onPrevious: () -> Void
    let onNext: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack {
            if isHovered {
                arrowButton(systemName: "chevron.left", action: onPrevious)
            }
            Spacer()
            if isHovered {
                arrowButton(systemName: "chevron.right", action: onNext)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PassiveHoverTracker { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        })
        .animation(LexMotion.fast, value: isHovered)
    }

    private func arrowButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.50))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(.white.opacity(0.20), lineWidth: 0.5)
                        )
                )
        }
        .buttonStyle(.plain)
        .transition(.opacity)
    }
}
