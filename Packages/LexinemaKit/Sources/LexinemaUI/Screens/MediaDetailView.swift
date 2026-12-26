import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import SwiftUI

/// Media detail page supporting both remote catalog items (`Movie` / `Series` / `Season` / `Episode`)
/// and local SQLite library entries (`localEntryId`).
public struct MediaDetailView: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    public let appState: AppState
    public let sourceId: String?
    public let initialRemoteItem: CatalogItem?
    public let localEntryId: Int?
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    // Remote state
    @State private var item: CatalogItem?
    @State private var detail: CatalogItemDetail?
    @State private var episodes: [CatalogItem] = []
    @State private var remoteEpisodesBySeason: [Int: [CatalogItem]] = [:]
    @State private var sortedRemoteSeasons: [Int] = []
    @State private var allSortedRemoteEpisodes: [CatalogItem] = []
    @State private var similar: [CatalogItem] = []
    @State private var selectedSeason: Int?
    @State private var selectedVersionIndex = 0
    @State private var isLoading = true
    @State private var isToggling = false
    @State private var errorMessage: String?

    // Local SQLite state
    @State private var localEntry: EntryRow?
    @State private var localVersion: VersionRow?
    @State private var localUserData: UserData?
    @State private var localSeasons: [EntryRow] = []
    @State private var localEpisodesBySeason: [Int: [LibraryEntryRow]] = [:]
    @State private var selectedLocalSeasonId: Int?
    @State private var refreshRemoteTask: Task<Void, Never>?

    // Pre-computed technical specs (never formatted or read from cache inside `body`)
    @State private var remoteMovieCachedSpecs: MediaTechSpecs?
    @State private var activeRemoteMovieSpecs: MediaTechSpecs = MediaTechSpecs()
    @State private var remoteEpisodeSpecsById: [String: MediaTechSpecs] = [:]
    @State private var localMovieSpecs: MediaTechSpecs = MediaTechSpecs()
    @State private var localEpisodeSpecsByEntryId: [Int: MediaTechSpecs] = [:]
    @State private var inspectorPayload: MediaTechSpecsInspectorPayload?
    @State private var techSpecsTask: Task<Void, Never>?

    public init(
        appState: AppState,
        sourceId: String,
        item: CatalogItem,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = sourceId
        self.initialRemoteItem = item
        self.localEntryId = nil
        self.onNavigate = onNavigate
        self._item = State(initialValue: item)
        self._activeRemoteMovieSpecs = State(
            initialValue: item.mediaVersions.first?.toTechSpecs() ?? MediaTechSpecs()
        )
    }

    public init(
        appState: AppState,
        localEntryId: Int,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = nil
        self.initialRemoteItem = nil
        self.localEntryId = localEntryId
        self.onNavigate = onNavigate
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var isLocalMode: Bool { localEntryId != nil }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 28) {
                    if isLocalMode {
                        localBody
                    } else {
                        remoteBody
                    }
                }
                .padding(.bottom, LexSpace.xxl)
            }
            .ignoresSafeArea(edges: .top)

            // Floating back button
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.isLight ? theme.palette.textPrimary : .white)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(theme.isLight ? Color.white.opacity(0.82) : Color.black.opacity(0.48))
                            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.75))
                    )
            }
            .buttonStyle(.plain)
            .help(S.back)
            .padding(.leading, 20)
            .padding(.top, 22)
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .task {
            if isLocalMode {
                loadLocal()
            } else {
                await loadRemote()
            }
        }
        .onChange(of: appState.playbackQueue.isActivelyPlaying) { oldValue, newValue in
            guard oldValue == true && newValue == false else { return }
            if isLocalMode {
                loadLocal()
            } else {
                refreshRemoteTask?.cancel()
                refreshRemoteTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    await refreshRemoteSilently()
                }
            }
        }
        .onChange(of: appState.library.librarySnapshotVersion) { _, _ in
            if isLocalMode {
                loadLocal()
            }
        }
        .onChange(of: selectedVersionIndex) { _, _ in
            guard !isLocalMode, let current = item, !current.isFolder else { return }
            updateActiveRemoteMovieSpecs(for: current, cached: remoteMovieCachedSpecs)
            refreshRemoteMovieCachedSpecs(for: current)
        }
        .onDisappear {
            refreshRemoteTask?.cancel()
            refreshRemoteTask = nil
            techSpecsTask?.cancel()
            techSpecsTask = nil
        }
        .sheet(item: $inspectorPayload) { payload in
            MediaTechSpecsInspectorSheet(payload: payload)
        }
    }

    // MARK: - Remote Body

    @ViewBuilder
    private var remoteBody: some View {
        if let item {
            let heroURL = detail?.backdropUrls.first ?? item.backdropUrl ?? item.stillUrl ?? item.posterUrl
            let genres = detail?.genres.isEmpty == false ? detail!.genres : item.genres
            let rating = detail?.communityRating ?? item.communityRating
            let official = detail?.officialRating ?? item.officialRating
            let runtime = ServerItemPlaybackHelper.formatRuntimeTicks(item.runTimeTicks)
            let watchProgress: MediaDetailProgress? = item.isFolder
                ? primaryRemoteEpisode.flatMap { MediaDetailProgress.fromRemoteEpisode($0, isZh: isZh) }
                : MediaDetailProgress.fromRemoteMovie(item, isZh: isZh)

            let heroSpecs: MediaTechSpecs = item.isFolder
                ? (primaryRemoteEpisode.flatMap { remoteEpisodeSpecsById[$0.id] } ?? MediaTechSpecs())
                : activeRemoteMovieSpecs
            let heroSpecsPrefix: String? = item.isFolder
                ? primaryRemoteEpisode.flatMap { formatEpisodeCode(season: $0.seasonNumber, episode: $0.episodeNumber) }
                : nil

            heroSection(
                backdropURL: heroURL,
                posterURL: item.posterUrl,
                headers: item.headers,
                title: item.title,
                year: item.year,
                runtime: runtime,
                rating: rating,
                officialRating: official,
                genres: genres,
                overview: item.overview,
                versions: item.mediaVersions,
                isFavorite: item.favorite,
                isPlayed: item.played,
                hasResume: item.hasResume || (item.isFolder && primaryRemoteEpisode?.hasResume == true),
                watchProgress: watchProgress,
                heroSpecs: heroSpecs,
                heroSpecsPrefix: heroSpecsPrefix,
                localRevealPath: nil,
                onPlayPrimary: { playRemotePrimary(resume: true) },
                onPlayFromStart: { playRemotePrimary(resume: false) },
                onToggleFavorite: { Task { await toggleRemoteFavorite() } },
                onTogglePlayed: { Task { await toggleRemotePlayed() } }
            )

            if !item.isFolder && !activeRemoteMovieSpecs.isEmpty {
                MediaTechSpecsCard(specs: activeRemoteMovieSpecs)
                    .equatable()
                    .padding(.horizontal, LexSpace.gutter)
            }

            if isLoading && episodes.isEmpty && (detail == nil) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(isZh ? "加载详情…" : "Loading details…")
                        .font(LexType.footnote)
                        .foregroundStyle(theme.palette.textSecondary)
                }
                .padding(.horizontal, LexSpace.gutter)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(LexType.footnote)
                    .foregroundStyle(LexTheme.danger)
                    .padding(.horizontal, LexSpace.gutter)
            }

            if item.isFolder && !episodes.isEmpty {
                remoteEpisodesSection
            }

            if let people = detail?.people, !people.isEmpty {
                castShelf(people: people)
            }

            if !similar.isEmpty, let sourceId {
                let hasAnySimilarSubtitle = similar.contains { ($0.year ?? 0) > 0 || ($0.communityRating ?? 0) > 0 }
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeaderRow(title: isZh ? "更多类似" : "More Like This")
                    HorizontalShelfScroll(items: similar, itemWidth: 140) { sim in
                        CatalogCardView(
                            item: sim,
                            style: .poster,
                            imageCache: appState.imageCache,
                            posterStore: appState.library.posterStore,
                            onPlay: {
                                Task {
                                    await ServerItemPlaybackHelper.playCatalogItem(
                                        appState: appState,
                                        sourceId: sourceId,
                                        item: sim
                                    )
                                }
                            },
                            onDetails: {
                                onNavigate?(.mediaDetail(sourceId: sourceId, item: sim))
                            },
                            reserveSubtitleSpace: hasAnySimilarSubtitle
                        )
                    }
                }
            }
        }
    }

    // MARK: - Local Body

    @ViewBuilder
    private var localBody: some View {
        if let entry = localEntry {
            let runtime = entry.runtimeMs.flatMap { $0 > 0 ? ServerItemPlaybackHelper.formatRuntimeTicks($0 * 10_000) : nil }
            let isFav = localUserData?.favorite ?? false
            let isPlayed = localUserData?.played ?? false
            let hasResume = (localUserData?.positionMs ?? 0) > 0 && !isPlayed
            let watchProgress: MediaDetailProgress? = entry.kind == "series"
                ? nil
                : MediaDetailProgress.fromLocal(
                    positionMs: localUserData?.positionMs,
                    runtimeMs: entry.runtimeMs,
                    played: isPlayed,
                    isZh: isZh
                )

            let heroSpecs: MediaTechSpecs = entry.kind == "series"
                ? (primaryLocalEpisode.flatMap { localEpisodeSpecsByEntryId[$0.entryId] } ?? MediaTechSpecs())
                : localMovieSpecs
            let heroSpecsPrefix: String? = entry.kind == "series"
                ? primaryLocalEpisode?.indexNumber.map { String(format: "E%02d", $0) }
                : nil

            heroSection(
                backdropURL: entry.backdropRef ?? entry.posterRef,
                posterURL: entry.posterRef,
                headers: [:],
                title: entry.title,
                year: entry.year,
                runtime: runtime,
                rating: entry.communityRating,
                officialRating: nil,
                genres: [],
                overview: entry.overview,
                versions: [],
                isFavorite: isFav,
                isPlayed: isPlayed,
                hasResume: hasResume,
                watchProgress: watchProgress,
                heroSpecs: heroSpecs,
                heroSpecsPrefix: heroSpecsPrefix,
                localRevealPath: localVersion?.remoteKey,
                onPlayPrimary: {
                    if let id = entry.id {
                        ServerItemPlaybackHelper.playLocalEntry(appState: appState, entryId: id, resume: true)
                    }
                },
                onPlayFromStart: {
                    if let id = entry.id {
                        ServerItemPlaybackHelper.playLocalEntry(appState: appState, entryId: id, resume: false)
                    }
                },
                onToggleFavorite: { toggleLocalFavorite() },
                onTogglePlayed: { toggleLocalPlayed() }
            )

            if entry.kind != "series" && !localMovieSpecs.isEmpty {
                MediaTechSpecsCard(specs: localMovieSpecs)
                    .equatable()
                    .padding(.horizontal, LexSpace.gutter)
            }

            if entry.kind == "series" && !localSeasons.isEmpty {
                localEpisodesSection(seriesTitle: entry.title)
            }
        } else {
            EmptyStateView(
                systemImage: "film",
                title: isZh ? "未找到本地条目" : "Local entry not found"
            )
            .padding(.top, 80)
        }
    }

    // MARK: - Hero Section

    @ViewBuilder
    private func heroSection(
        backdropURL: String?,
        posterURL: String?,
        headers: [String: String],
        title: String,
        year: Int?,
        runtime: String?,
        rating: Double?,
        officialRating: String?,
        genres: [String],
        overview: String?,
        versions: [MediaVersion],
        isFavorite: Bool,
        isPlayed: Bool,
        hasResume: Bool,
        watchProgress: MediaDetailProgress?,
        heroSpecs: MediaTechSpecs,
        heroSpecsPrefix: String?,
        localRevealPath: String?,
        onPlayPrimary: @escaping () -> Void,
        onPlayFromStart: @escaping () -> Void,
        onToggleFavorite: @escaping () -> Void,
        onTogglePlayed: @escaping () -> Void
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Backdrop (no GeometryReader inside ScrollView)
            Color.clear
                .frame(height: 410)
                .overlay {
                    if let backdropURL, !backdropURL.isEmpty {
                        CachedRemoteImage(
                            url: backdropURL,
                            fallbackURL: posterURL,
                            headers: headers,
                            contentMode: .fill,
                            maxPixelSize: 1440,
                            imageCache: appState.imageCache,
                            posterStore: appState.library.posterStore
                        )
                    } else {
                        LinearGradient(
                            colors: [Color(rgb: 0x1F2230), Color(rgb: 0x0E1016)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
                .clipped()

            // Scrim + bottom blend
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.25), location: 0.0),
                    .init(color: theme.palette.background.opacity(0.55), location: 0.55),
                    .init(color: theme.palette.background.opacity(0.92), location: 0.86),
                    .init(color: theme.palette.background, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 410)

            HStack(alignment: .bottom, spacing: 24) {
                // Poster
                CachedRemoteImage(
                    url: posterURL,
                    headers: headers,
                    contentMode: .fill,
                    maxPixelSize: 560,
                    imageCache: appState.imageCache,
                    posterStore: appState.library.posterStore
                )
                .frame(width: 170, height: 255)
                .background(theme.palette.card)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.45), radius: 22, x: 0, y: 10)

                // Metadata + Actions
                VStack(alignment: .leading, spacing: 11) {
                    Text(title)
                        .font(LexType.display)
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(2)

                    HStack(spacing: 10) {
                        if let year, year > 0 {
                            metaBadge("\(year)")
                        }
                        if let runtime {
                            metaBadge(runtime)
                        }
                        if let rating, rating > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(rgb: 0xFFB020))
                                Text(String(format: "%.1f", rating))
                                    .font(LexType.tabularFootnote.weight(.semibold))
                            }
                            .foregroundStyle(theme.palette.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(theme.palette.card.opacity(0.85)))
                        }
                        if let officialRating, !officialRating.isEmpty {
                            metaBadge(officialRating)
                        }
                    }

                    if !genres.isEmpty {
                        Text(genres.prefix(4).joined(separator: " · "))
                            .font(LexType.footnote.weight(.medium))
                            .foregroundStyle(theme.palette.textSecondary)
                    }

                    if !heroSpecs.isEmpty || (heroSpecsPrefix?.isEmpty == false) {
                        MediaTechBadgesRow(specs: heroSpecs, prefixBadge: heroSpecsPrefix)
                            .equatable()
                    }

                    if let overview, !overview.isEmpty {
                        Text(overview)
                            .font(LexType.body)
                            .foregroundStyle(theme.palette.textSecondary)
                            .lineLimit(4)
                            .frame(maxWidth: 640, alignment: .leading)
                    }

                    if versions.count > 1 {
                        HStack(spacing: 8) {
                            Text(isZh ? "版本" : "Version")
                                .font(LexType.caption.weight(.semibold))
                                .foregroundStyle(theme.palette.textSecondary)
                            Picker("", selection: $selectedVersionIndex) {
                                ForEach(Array(versions.enumerated()), id: \.offset) { idx, ver in
                                    Text(ver.displayLabel).tag(idx)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 340)
                        }
                    }

                    if let watchProgress {
                        watchProgressView(watchProgress)
                    }

                    HStack(spacing: 10) {
                        Button(action: onPlayPrimary) {
                            Label(
                                hasResume ? (isZh ? "继续播放" : "Resume") : (isZh ? "立即播放" : "Play"),
                                systemImage: "play.fill"
                            )
                            .font(LexType.body.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(theme.accent))
                        }
                        .buttonStyle(.plain)

                        if hasResume {
                            Button(action: onPlayFromStart) {
                                Label(S.playFromStart, systemImage: "arrow.counterclockwise")
                                    .font(LexType.body.weight(.semibold))
                                    .foregroundStyle(theme.palette.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(
                                        Capsule()
                                            .fill(theme.palette.card.opacity(0.9))
                                            .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.75))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        circleIconButton(
                            systemImage: isFavorite ? "heart.fill" : "heart",
                            active: isFavorite,
                            help: isFavorite ? S.removeFavorite : S.addFavorite,
                            action: onToggleFavorite
                        )

                        circleIconButton(
                            systemImage: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                            active: isPlayed,
                            help: isPlayed ? S.markUnwatched : S.markWatched,
                            action: onTogglePlayed
                        )

                        if let revealPath = localRevealPath, !revealPath.isEmpty {
                            circleIconButton(
                                systemImage: "folder",
                                active: false,
                                help: S.revealInFileManager
                            ) {
                                appState.library.revealInFinder(path: revealPath)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.bottom, 16)
        }
    }

    private func watchProgressView(_ progress: MediaDetailProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text(progress.summaryText(isZh: isZh))
                    .font(LexType.tabularFootnote.weight(.medium))
                    .foregroundStyle(theme.palette.textPrimary.opacity(0.92))
                    .lineLimit(1)
            }

            if let fraction = progress.fraction {
                Capsule(style: .continuous)
                    .fill(theme.isLight ? Color.black.opacity(0.14) : Color.white.opacity(0.22))
                    .overlay {
                        Capsule(style: .continuous)
                            .fill(theme.accent)
                            .scaleEffect(x: max(0.015, min(fraction, 1.0)), y: 1, anchor: .leading)
                    }
                    .clipShape(Capsule(style: .continuous))
                    .frame(maxWidth: 340)
                    .frame(height: 4.5)
            }
        }
        .padding(.top, 2)
    }

    private func metaBadge(_ text: String) -> some View {
        Text(text)
            .font(LexType.tabularCaption.weight(.semibold))
            .foregroundStyle(theme.palette.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(theme.palette.card.opacity(0.85))
                    .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
            )
    }

    private func circleIconButton(
        systemImage: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? theme.accent : theme.palette.textPrimary)
                .frame(width: 36, height: 36)
                .lexinemaCircleButtonSurface(theme: theme, active: active)
        }
        .buttonStyle(.plain)
        .help(help)
        .disabled(isToggling)
    }

    // MARK: - Episodes & Cast

    private var remoteSeasons: [Int] {
        sortedRemoteSeasons
    }

    private var visibleRemoteEpisodes: [CatalogItem] {
        if let selectedSeason, let bucket = remoteEpisodesBySeason[selectedSeason] {
            return bucket
        }
        return allSortedRemoteEpisodes
    }

    private static func groupAndSortEpisodes(_ list: [CatalogItem]) -> (
        seasons: [Int],
        bySeason: [Int: [CatalogItem]],
        allSorted: [CatalogItem]
    ) {
        let sortRule: (CatalogItem, CatalogItem) -> Bool = { a, b in
            let sa = a.seasonNumber ?? Int.max
            let sb = b.seasonNumber ?? Int.max
            if sa != sb { return sa < sb }
            let ea = a.episodeNumber ?? Int.max
            let eb = b.episodeNumber ?? Int.max
            if ea != eb { return ea < eb }
            return a.title < b.title
        }
        var grouped: [Int: [CatalogItem]] = [:]
        for ep in list {
            if let season = ep.seasonNumber {
                grouped[season, default: []].append(ep)
            }
        }
        for key in grouped.keys {
            grouped[key]?.sort(by: sortRule)
        }
        let seasons = grouped.keys.sorted { a, b in
            if a == 0 && b != 0 { return false }
            if b == 0 && a != 0 { return true }
            return a < b
        }
        return (seasons: seasons, bySeason: grouped, allSorted: list.sorted(by: sortRule))
    }

    private var primaryRemoteEpisode: CatalogItem? {
        let eps = visibleRemoteEpisodes
        return eps.first(where: \.hasResume) ?? eps.first(where: { !$0.played }) ?? eps.first
    }

    private var primaryLocalEpisode: LibraryEntryRow? {
        let activeSeasonId = selectedLocalSeasonId ?? localSeasons.first?.id ?? 0
        let rows = localEpisodesBySeason[activeSeasonId] ?? []
        return rows.first(where: { $0.positionMs > 0 && !$0.played })
            ?? rows.first(where: { !$0.played })
            ?? rows.first
    }

    private var remoteEpisodesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(S.episodesLabel)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                if remoteSeasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(remoteSeasons, id: \.self) { season in
                                let selected = (selectedSeason == season)
                                Button {
                                    withAnimation(LexMotion.fast) { selectedSeason = season }
                                } label: {
                                    Text(season == 0 ? (isZh ? "特别篇" : "Specials") : (isZh ? "第 \(season) 季" : "Season \(season)"))
                                        .font(LexType.caption.weight(selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? .white : theme.palette.textSecondary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(selected ? theme.accent : theme.palette.card))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, LexSpace.gutter)

            let eps = visibleRemoteEpisodes
            HorizontalShelfScroll(items: eps, itemWidth: 252) { ep in
                let epTitle = ep.episodeNumber.map { "\(isZh ? "第\($0)集" : "E\($0)") · \(cleanCatalogEpisodeName(ep, isZh: isZh))" } ?? ep.title
                let epCode = formatEpisodeCode(season: ep.seasonNumber, episode: ep.episodeNumber)
                let epSpecs = remoteEpisodeSpecsById[ep.id]
                let epSubtitle = MediaDetailTechSpecsHelper.episodeSubtitle(
                    runtimeText: ServerItemPlaybackHelper.formatRuntimeTicks(ep.runTimeTicks),
                    specs: epSpecs
                )
                CatalogCardView(
                    title: epTitle,
                    subtitle: epSubtitle,
                    imageURL: ep.stillUrl ?? ep.backdropUrl ?? ep.posterUrl,
                    fallbackImageURL: ep.posterUrl,
                    headers: ep.headers,
                    style: .landscape,
                    progress: catalogProgressOf(ep),
                    isPlayed: ep.played,
                    cornerBadge: epCode,
                    imageCache: appState.imageCache,
                    posterStore: appState.library.posterStore,
                    onPlay: {
                        guard let sourceId else { return }
                        Task {
                            await ServerItemPlaybackHelper.playCatalogItem(
                                appState: appState,
                                sourceId: sourceId,
                                item: ep,
                                seasonEpisodes: eps
                            )
                        }
                    },
                    onInfo: {
                        let sheetTitle = [epCode, cleanCatalogEpisodeName(ep, isZh: isZh)]
                            .compactMap { $0?.isEmpty == false ? $0 : nil }
                            .joined(separator: " · ")
                        var perVersion: [String: MediaTechSpecs] = [:]
                        for version in ep.mediaVersions {
                            perVersion[version.id] = version.toTechSpecs().merged(fallback: epSpecs)
                        }
                        inspectorPayload = MediaTechSpecsInspectorPayload(
                            id: ep.id,
                            title: sheetTitle.isEmpty ? epTitle : sheetTitle,
                            versions: ep.mediaVersions,
                            specsByVersionId: perVersion,
                            fallbackSpecs: epSpecs ?? MediaTechSpecs()
                        )
                    },
                    reserveSubtitleSpace: true
                )
            }
        }
    }

    private func localEpisodesSection(seriesTitle: String) -> some View {
        let activeSeasonId = selectedLocalSeasonId ?? localSeasons.first?.id ?? 0
        let rows = localEpisodesBySeason[activeSeasonId] ?? []

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(S.episodesLabel)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(localSeasons, id: \.id) { season in
                            let sid = season.id ?? 0
                            let selected = (sid == activeSeasonId)
                            Button {
                                selectedLocalSeasonId = sid
                            } label: {
                                Text(season.title.isEmpty ? (isZh ? "第 \(season.indexNumber ?? 1) 季" : "Season \(season.indexNumber ?? 1)") : season.title)
                                    .font(LexType.caption.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : theme.palette.textSecondary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(selected ? theme.accent : theme.palette.card))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, LexSpace.gutter)

            let columns = [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 14, alignment: .top)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(rows, id: \.entryId) { row in
                    let epSpecs = localEpisodeSpecsByEntryId[row.entryId]
                    let epSubtitle = MediaDetailTechSpecsHelper.localEpisodeSubtitle(
                        episodeNumber: row.indexNumber,
                        specs: epSpecs,
                        isZh: isZh
                    )
                    CatalogCardView(
                        title: row.title,
                        subtitle: epSubtitle,
                        imageURL: row.posterRef,
                        style: .landscape,
                        progress: MediaDetailProgress.localCardProgress(
                            positionMs: row.positionMs,
                            runtimeMs: row.runtimeMs,
                            played: row.played
                        ),
                        isPlayed: row.played,
                        localPathForReveal: row.remoteKey,
                        imageCache: appState.imageCache,
                        posterStore: appState.library.posterStore,
                        onPlay: {
                            let config = ServerItemPlaybackHelper.sourceConfig(appState: appState, rowId: row.sourceId)
                            let queue = ServerItemPlaybackHelper.buildLocalEpisodeQueue(
                                seriesTitle: seriesTitle,
                                targetEntryId: row.entryId,
                                rows: rows,
                                sourceKind: config?.kind,
                                sourceConfigId: config?.id
                            )
                            appState.playbackQueue.play(items: queue.items, startIndex: queue.startIndex, openWindow: true)
                        },
                        onRevealInFinder: { appState.library.revealInFinder(path: $0) },
                        onInfo: {
                            let epLabel = row.indexNumber.map { String(format: "E%02d", $0) }
                            let sheetTitle = [epLabel, row.title]
                                .compactMap { $0?.isEmpty == false ? $0 : nil }
                                .joined(separator: " · ")
                            inspectorPayload = MediaTechSpecsInspectorPayload(
                                id: "local:\(row.entryId)",
                                title: sheetTitle.isEmpty ? row.title : sheetTitle,
                                fallbackSpecs: epSpecs ?? MediaTechSpecs()
                            )
                        },
                        reserveSubtitleSpace: true
                    )
                }
            }
            .padding(.horizontal, LexSpace.gutter)
        }
    }

    private func castShelf(people: [CatalogPerson]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeaderRow(title: isZh ? "演职人员" : "Cast & Crew")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(people) { person in
                        Button {
                            if let sourceId {
                                onNavigate?(.person(sourceId: sourceId, person: person))
                            }
                        } label: {
                            VStack(spacing: 6) {
                                CachedRemoteImage(
                                    url: person.imageUrl,
                                    contentMode: .fill,
                                    maxPixelSize: 220,
                                    imageCache: appState.imageCache,
                                    posterStore: appState.library.posterStore
                                )
                                .frame(width: 72, height: 72)
                                .background(theme.palette.card)
                                .clipShape(Circle())
                                .overlay(Circle().strokeBorder(theme.palette.divider, lineWidth: 0.75))

                                Text(person.name)
                                    .font(LexType.caption.weight(.semibold))
                                    .foregroundStyle(theme.palette.textPrimary)
                                    .lineLimit(1)
                                Text(person.role ?? person.typeLabel)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(theme.palette.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 84)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, LexSpace.gutter)
            }
        }
    }

    // MARK: - Loaders & Actions

    private func loadRemote() async {
        guard let sourceId, let initial = item else {
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        guard let src = await ServerItemPlaybackHelper.serverSource(appState: appState, sourceId: sourceId) else {
            isLoading = false
            errorMessage = S.serverUnavailable
            return
        }
        let itemId = initial.id
        let isFolder = initial.isFolder
        let isSeries = initial.isSeries

        // Fetch detail, episodes, and similar items concurrently (no PlaybackInfo call).
        async let detailTask = try? src.itemDetail(itemId: itemId)
        async let episodesTask: Result<[CatalogItem], Error>? = isFolder
            ? Self.fetchEpisodesResult(source: src, itemId: itemId, recursive: isSeries)
            : nil
        async let similarTask = try? src.similarItems(itemId: itemId)

        let fetchedDetail = await detailTask
        let fetchedEpisodesResult = await episodesTask
        let fetchedSimilar = await similarTask

        guard !Task.isCancelled else { return }

        if let fetchedDetail {
            detail = fetchedDetail
            item = fetchedDetail.item
            selectedVersionIndex = 0
            if !fetchedDetail.item.isFolder {
                updateActiveRemoteMovieSpecs(for: fetchedDetail.item, cached: remoteMovieCachedSpecs)
                refreshRemoteMovieCachedSpecs(for: fetchedDetail.item)
            }
        }
        if let fetchedEpisodesResult {
            switch fetchedEpisodesResult {
            case .success(let eps):
                episodes = eps
                let grouped = Self.groupAndSortEpisodes(eps)
                sortedRemoteSeasons = grouped.seasons
                remoteEpisodesBySeason = grouped.bySeason
                allSortedRemoteEpisodes = grouped.allSorted
                selectedSeason = grouped.seasons.first
                seedAndEnrichRemoteEpisodeSpecs(eps)
            case .failure:
                errorMessage = S.episodeLoadFailed
            }
        }
        if let fetchedSimilar {
            similar = fetchedSimilar
        }
        isLoading = false
    }

    private func refreshRemoteSilently() async {
        guard let sourceId, let current = item else { return }
        guard let src = await ServerItemPlaybackHelper.serverSource(appState: appState, sourceId: sourceId) else {
            return
        }
        guard !Task.isCancelled else { return }

        let itemId = current.id
        let isFolder = current.isFolder
        let isSeries = current.isSeries

        // Silent refresh after playback ends: fetch detail & episodes only (never PlaybackInfo).
        async let detailTask = try? src.itemDetail(itemId: itemId)
        async let episodesTask: Result<[CatalogItem], Error>? = isFolder
            ? Self.fetchEpisodesResult(source: src, itemId: itemId, recursive: isSeries)
            : nil

        let fetchedDetail = await detailTask
        let fetchedEpisodesResult = await episodesTask

        guard !Task.isCancelled else { return }

        if let fetchedDetail {
            detail = fetchedDetail
            item = fetchedDetail.item
            if selectedVersionIndex >= fetchedDetail.item.mediaVersions.count {
                selectedVersionIndex = 0
            }
            if !fetchedDetail.item.isFolder {
                updateActiveRemoteMovieSpecs(for: fetchedDetail.item, cached: remoteMovieCachedSpecs)
                refreshRemoteMovieCachedSpecs(for: fetchedDetail.item)
            }
        }
        if case .success(let eps) = fetchedEpisodesResult {
            episodes = eps
            let grouped = Self.groupAndSortEpisodes(eps)
            sortedRemoteSeasons = grouped.seasons
            remoteEpisodesBySeason = grouped.bySeason
            allSortedRemoteEpisodes = grouped.allSorted
            if let existing = selectedSeason, grouped.seasons.contains(existing) {
                selectedSeason = existing
            } else {
                selectedSeason = grouped.seasons.first
            }
            seedAndEnrichRemoteEpisodeSpecs(eps)
        }
    }

    private func selectedRemoteVersion(for current: CatalogItem) -> MediaVersion? {
        guard !current.mediaVersions.isEmpty else { return nil }
        let clamped = min(max(selectedVersionIndex, 0), current.mediaVersions.count - 1)
        return current.mediaVersions[clamped]
    }

    private func updateActiveRemoteMovieSpecs(for current: CatalogItem, cached: MediaTechSpecs?) {
        let version = selectedRemoteVersion(for: current)
        activeRemoteMovieSpecs = MediaDetailTechSpecsHelper.resolveVersionSpecs(
            version: version,
            cachedSpecs: cached
        )
    }

    private func refreshRemoteMovieCachedSpecs(for current: CatalogItem) {
        guard let sourceId else { return }
        let version = selectedRemoteVersion(for: current)
        let versionIndexSnapshot = selectedVersionIndex
        let versionId = version?.id
        let itemId = current.id
        techSpecsTask?.cancel()
        techSpecsTask = Task { @MainActor in
            let cached = await MediaTechSpecsCacheKeys.remoteLookup(
                in: MediaTechSpecsCache.shared,
                sourceId: sourceId,
                itemId: itemId,
                versionId: versionId
            )
            guard !Task.isCancelled, item?.id == itemId, selectedVersionIndex == versionIndexSnapshot else { return }
            remoteMovieCachedSpecs = cached
            updateActiveRemoteMovieSpecs(for: item ?? current, cached: cached)
        }
    }

    private func seedAndEnrichRemoteEpisodeSpecs(_ eps: [CatalogItem]) {
        var seeded: [String: MediaTechSpecs] = [:]
        seeded.reserveCapacity(eps.count)
        for ep in eps {
            if let first = ep.mediaVersions.first {
                seeded[ep.id] = first.toTechSpecs()
            }
        }
        remoteEpisodeSpecsById = seeded

        guard let sourceId, !eps.isEmpty else { return }
        let targets = eps.map { (id: $0.id, versionId: $0.mediaVersions.first?.id) }
        techSpecsTask?.cancel()
        techSpecsTask = Task { @MainActor in
            var merged = seeded
            var changed = false
            for target in targets {
                guard !Task.isCancelled else { return }
                if let cached = await MediaTechSpecsCacheKeys.remoteLookup(
                    in: MediaTechSpecsCache.shared,
                    sourceId: sourceId,
                    itemId: target.id,
                    versionId: target.versionId
                ) {
                    let combined = (merged[target.id] ?? MediaTechSpecs()).merged(fallback: cached)
                    if merged[target.id] != combined {
                        merged[target.id] = combined
                        changed = true
                    }
                }
            }
            guard !Task.isCancelled, changed else { return }
            remoteEpisodeSpecsById = merged
        }
    }

    private static func fetchEpisodesResult(
        source: any MediaSource,
        itemId: String,
        recursive: Bool
    ) async -> Result<[CatalogItem], Error> {
        do {
            return .success(try await source.catalogEpisodes(parentId: itemId, recursive: recursive))
        } catch {
            return .failure(error)
        }
    }

    private func loadLocal() {
        guard let entryId = localEntryId else { return }
        let media = appState.library.media
        guard let entry = media.entryById(entryId) else { return }
        localEntry = entry
        localUserData = media.userData(entryId)

        if entry.kind == "series" {
            let seasons = media.seasons(of: entryId)
            localSeasons = seasons
            var bySeason: [Int: [LibraryEntryRow]] = [:]
            let allRows = media.episodePlaybackRowsOf(entryId)
            for season in seasons {
                guard let sid = season.id else { continue }
                bySeason[sid] = allRows.filter { $0.parentEntryId == sid }
            }
            if seasons.isEmpty && !allRows.isEmpty {
                let pseudoSeason = EntryRow(id: entryId, kind: "season", title: isZh ? "全部剧集" : "Episodes", indexNumber: 1)
                localSeasons = [pseudoSeason]
                bySeason[entryId] = allRows
            }
            localEpisodesBySeason = bySeason
            if let existing = selectedLocalSeasonId, localSeasons.contains(where: { $0.id == existing }) {
                selectedLocalSeasonId = existing
            } else {
                selectedLocalSeasonId = localSeasons.first?.id
            }

            let primaryVersions = media.episodePrimaryVersionsOf(entryId)
            let sourceLabel = isZh ? "本地库" : "Local Library"
            var seeded: [Int: MediaTechSpecs] = [:]
            seeded.reserveCapacity(primaryVersions.count)
            for (epId, ver) in primaryVersions {
                seeded[epId] = ver.toTechSpecs(sourceLabel: sourceLabel)
            }
            localEpisodeSpecsByEntryId = seeded

            let serverSourceIdsByRowId: [Int: String] = {
                var map: [Int: String] = [:]
                for cfg in appState.sources.sources where cfg.kind.isServer {
                    if let rid = appState.sources.rowId(for: cfg.id) {
                        map[rid] = cfg.id
                    }
                }
                return map
            }()

            techSpecsTask?.cancel()
            techSpecsTask = Task { @MainActor in
                var merged = seeded
                var changed = false
                for (epId, ver) in primaryVersions {
                    guard !Task.isCancelled else { return }
                    let fallbackRemoteSid = serverSourceIdsByRowId[ver.sourceId]
                    if let cached = await MediaTechSpecsCacheKeys.localLookup(
                        in: MediaTechSpecsCache.shared,
                        version: ver,
                        fallbackRemoteSourceId: fallbackRemoteSid
                    ) {
                        let combined = (merged[epId] ?? MediaTechSpecs()).merged(fallback: cached)
                        if merged[epId] != combined {
                            merged[epId] = combined
                            changed = true
                        }
                    }
                }
                guard !Task.isCancelled, changed else { return }
                localEpisodeSpecsByEntryId = merged
            }
        } else {
            let version = media.versionForEntry(entryId)
            localVersion = version
            let sourceLabel = isZh ? "本地库" : "Local Library"
            let baseSpecs = version?.toTechSpecs(sourceLabel: sourceLabel) ?? MediaTechSpecs()
            localMovieSpecs = baseSpecs

            if let version {
                let fallbackRemoteSid = appState.sources.sources.first(where: {
                    $0.kind.isServer && appState.sources.rowId(for: $0.id) == version.sourceId
                })?.id
                techSpecsTask?.cancel()
                techSpecsTask = Task { @MainActor in
                    let cached = await MediaTechSpecsCacheKeys.localLookup(
                        in: MediaTechSpecsCache.shared,
                        version: version,
                        fallbackRemoteSourceId: fallbackRemoteSid
                    )
                    guard !Task.isCancelled, let cached else { return }
                    localMovieSpecs = baseSpecs.merged(fallback: cached)
                }
            }
        }
        isLoading = false
    }

    private func playRemotePrimary(resume: Bool) {
        guard let sourceId, let item else { return }
        Task {
            if item.isFolder, let ep = primaryRemoteEpisode {
                await ServerItemPlaybackHelper.playCatalogItem(
                    appState: appState,
                    sourceId: sourceId,
                    item: ep,
                    seasonEpisodes: visibleRemoteEpisodes,
                    resume: resume
                )
            } else {
                await ServerItemPlaybackHelper.playCatalogItem(
                    appState: appState,
                    sourceId: sourceId,
                    item: item,
                    versionIndex: selectedVersionIndex,
                    resume: resume
                )
            }
        }
    }

    private func toggleRemoteFavorite() async {
        guard let sourceId, let current = item, !isToggling else { return }
        isToggling = true
        defer { isToggling = false }
        if let updated = await ServerItemPlaybackHelper.toggleFavorite(
            appState: appState,
            sourceId: sourceId,
            item: current
        ) {
            item?.favorite = updated
        }
    }

    private func toggleRemotePlayed() async {
        guard let sourceId, let current = item, !isToggling else { return }
        isToggling = true
        defer { isToggling = false }
        if let updated = await ServerItemPlaybackHelper.togglePlayed(
            appState: appState,
            sourceId: sourceId,
            item: current
        ) {
            item?.played = updated
            if updated {
                item?.positionTicks = 0
            }
        }
    }

    private func toggleLocalFavorite() {
        guard let id = localEntry?.id else { return }
        let next = !(localUserData?.favorite ?? false)
        Task {
            _ = try? await appState.library.toggleFavorite(entryId: id, favorite: next)
            localUserData = appState.library.media.userData(id)
        }
    }

    private func toggleLocalPlayed() {
        guard let id = localEntry?.id else { return }
        let next = !(localUserData?.played ?? false)
        Task {
            _ = try? await appState.library.togglePlayed(entryId: id, played: next)
            localUserData = appState.library.media.userData(id)
        }
    }
}

// MARK: - Watch Progress Model

internal struct MediaDetailProgress: Equatable, Sendable {
    let fraction: Double?
    let watchedText: String
    let remainingText: String?
    let percentText: String?
    let episodeBadge: String?

    func summaryText(isZh: Bool) -> String {
        var parts: [String] = []
        if let episodeBadge {
            parts.append(isZh ? "正在观看 \(episodeBadge)" : "Watching \(episodeBadge)")
            parts.append(isZh ? "已看 \(watchedText)" : "Watched \(watchedText)")
            if let remainingText {
                parts.append(remainingText)
            }
        } else {
            parts.append(isZh ? "已观看 \(watchedText)" : "Watched \(watchedText)")
            if let remainingText {
                parts.append(remainingText)
            }
            if let percentText {
                parts.append(percentText)
            }
        }
        return parts.joined(separator: " · ")
    }

    static func fromRemoteMovie(_ item: CatalogItem, isZh: Bool) -> MediaDetailProgress? {
        guard let posTicks = item.positionTicks, posTicks > 0 else { return nil }
        let positionSeconds = Double(posTicks) / 10_000_000.0
        let totalSeconds = item.runTimeTicks.flatMap { $0 > 0 ? Double($0) / 10_000_000.0 : nil }
        return make(
            positionSeconds: positionSeconds,
            totalSeconds: totalSeconds,
            episodeBadge: nil,
            isZh: isZh
        )
    }

    static func fromRemoteEpisode(_ episode: CatalogItem, isZh: Bool) -> MediaDetailProgress? {
        guard let posTicks = episode.positionTicks, posTicks > 0 else { return nil }
        let positionSeconds = Double(posTicks) / 10_000_000.0
        let totalSeconds = episode.runTimeTicks.flatMap { $0 > 0 ? Double($0) / 10_000_000.0 : nil }
        let badge = formatEpisodeCode(season: episode.seasonNumber, episode: episode.episodeNumber)
            ?? episode.episodeNumber.map { isZh ? "第\($0)集" : "E\($0)" }
        return make(
            positionSeconds: positionSeconds,
            totalSeconds: totalSeconds,
            episodeBadge: badge,
            isZh: isZh
        )
    }

    static func fromLocal(positionMs: Int?, runtimeMs: Int?, played: Bool, isZh: Bool) -> MediaDetailProgress? {
        guard !played, let pos = positionMs, pos > 0 else { return nil }
        let positionSeconds = Double(pos) / 1000.0
        let totalSeconds = runtimeMs.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
        return make(
            positionSeconds: positionSeconds,
            totalSeconds: totalSeconds,
            episodeBadge: nil,
            isZh: isZh
        )
    }

    static func localCardProgress(positionMs: Int?, runtimeMs: Int?, played: Bool) -> Double? {
        guard !played,
              let pos = positionMs, pos > 0,
              let runtime = runtimeMs, runtime > 0 else {
            return nil
        }
        return min(max(Double(pos) / Double(runtime), 0.0), 1.0)
    }

    private static func make(
        positionSeconds: Double,
        totalSeconds: Double?,
        episodeBadge: String?,
        isZh: Bool
    ) -> MediaDetailProgress {
        let watchedText = formatClock(seconds: Int(positionSeconds))
        guard let totalSeconds, totalSeconds > 0 else {
            return MediaDetailProgress(
                fraction: nil,
                watchedText: watchedText,
                remainingText: nil,
                percentText: nil,
                episodeBadge: episodeBadge
            )
        }
        let clamped = min(max(positionSeconds / totalSeconds, 0.0), 1.0)
        let percentText = "\(Int((clamped * 100.0).rounded()))%"
        let remainingSeconds = totalSeconds - positionSeconds
        let remainingText = formatRemaining(seconds: remainingSeconds, isZh: isZh)
        return MediaDetailProgress(
            fraction: clamped,
            watchedText: watchedText,
            remainingText: remainingText,
            percentText: percentText,
            episodeBadge: episodeBadge
        )
    }

    private static func formatClock(seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    private static func formatRemaining(seconds: Double, isZh: Bool) -> String? {
        guard seconds > 0 else { return nil }
        if seconds < 60 {
            return isZh ? "剩余不足 1 分钟" : "<1m left"
        }
        let totalMinutes = Int(seconds / 60.0)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            if minutes > 0 {
                return isZh ? "剩余 \(hours) 小时 \(minutes) 分钟" : "\(hours)h \(minutes)m left"
            }
            return isZh ? "剩余 \(hours) 小时" : "\(hours)h left"
        }
        return isZh ? "剩余 \(minutes) 分钟" : "\(minutes)m left"
    }
}
