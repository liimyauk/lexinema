import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import SwiftUI

/// Local scraped media library screen with filter segments, search, scan/scrape actions,
/// real-time scrape status badge, and poster grid with context menus.
public struct VideosView: View {
    public enum FilterTab: Int, CaseIterable, Sendable {
        case all
        case movies
        case series
        case unwatched

        func label(isZh: Bool) -> String {
            switch self {
            case .all: return S.tabAll
            case .movies: return S.tabMovies
            case .series: return S.tabShows
            case .unwatched: return isZh ? "未看" : "Unwatched"
            }
        }
    }

    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let collapsed: Bool
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var activeTab: FilterTab = .all
    @State private var searchText = ""
    @State private var scanMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        collapsed: Bool = false,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.collapsed = collapsed
        self.onNavigate = onNavigate
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    private var filteredEntries: [(entry: EntryRow, userData: UserData, version: VersionRow?)] {
        let media = appState.library.media
        let allEntries = appState.library.localMovies + appState.library.localSeries
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let rowsByEntry: [Int: LibraryEntryRow] = Dictionary(
            uniqueKeysWithValues: media.libraryRows(topLevelOnly: true, limit: 1000).map { ($0.entryId, $0) }
        )

        var out: [(entry: EntryRow, userData: UserData, version: VersionRow?)] = []
        for entry in allEntries {
            guard let id = entry.id else { continue }
            let ud = media.userData(id)
            switch activeTab {
            case .all: break
            case .movies: if entry.kind != "movie" { continue }
            case .series: if entry.kind != "series" { continue }
            case .unwatched: if ud.played { continue }
            }
            if !query.isEmpty && !entry.title.lowercased().contains(query) {
                continue
            }
            let version = rowsByEntry[id]?.versionId.flatMap { media.versionById($0) }
            out.append((entry, ud, version))
        }
        return out
    }

    public var body: some View {
        let items = filteredEntries

        VStack(spacing: 0) {
            header(count: items.count)
            searchAndStatusBar

            if items.isEmpty {
                EmptyStateView(
                    systemImage: "film.stack",
                    title: S.emptyVideos,
                    message: isZh ? "点击右上角「扫描并刮削」以索引本地视频文件。" : "Click Scan & Scrape to index your local video folders.",
                    actionTitle: isZh ? "扫描并刮削" : "Scan & Scrape"
                ) {
                    Task { await runScanAndScrape() }
                }
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(items, id: \.entry.id) { item in
                            let entryId = item.entry.id ?? 0
                            CatalogCardView(
                                title: item.entry.title,
                                subtitle: item.entry.year.map(String.init),
                                rating: item.entry.communityRating,
                                imageURL: item.entry.posterRef,
                                style: .poster,
                                progress: progressFraction(entry: item.entry, userData: item.userData),
                                isFavorite: item.userData.favorite,
                                isPlayed: item.userData.played,
                                localPathForReveal: item.version?.remoteKey,
                                imageCache: appState.imageCache,
                                posterStore: appState.library.posterStore,
                                onPlay: {
                                    ServerItemPlaybackHelper.playLocalEntry(appState: appState, entryId: entryId)
                                },
                                onDetails: {
                                    onNavigate?(.localMediaDetail(entryId: entryId))
                                },
                                onToggleFavorite: {
                                    Task {
                                        _ = try? await appState.library.toggleFavorite(
                                            entryId: entryId,
                                            favorite: !item.userData.favorite
                                        )
                                    }
                                },
                                onTogglePlayed: {
                                    Task {
                                        _ = try? await appState.library.togglePlayed(
                                            entryId: entryId,
                                            played: !item.userData.played
                                        )
                                    }
                                },
                                onRevealInFinder: { path in
                                    appState.library.revealInFinder(path: path)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, LexSpace.gutter)
                    .padding(.top, LexSpace.sm)
                    .padding(.bottom, LexSpace.xxl)
                }
            }
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 12) {
            if collapsed {
                Text(S.videos)
                    .font(LexType.title)
                    .foregroundStyle(theme.palette.textPrimary)
            }

            Spacer(minLength: 8)

            // Filter segmented control
            GlassSurface(
                role: .panel,
                cornerRadius: theme.pillRadius,
                padding: EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4),
                showShadow: false
            ) {
                HStack(spacing: 2) {
                    ForEach(FilterTab.allCases, id: \.self) { tab in
                        let selected = (activeTab == tab)
                        Button {
                            withAnimation(LexMotion.fast) { activeTab = tab }
                        } label: {
                            Text(tab.label(isZh: isZh))
                                .font(LexType.footnote.weight(selected ? .semibold : .medium))
                                .foregroundStyle(selected ? theme.palette.textPrimary : theme.palette.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(theme.isClassic ? theme.palette.tabSelected : Color.primary.opacity(0.14))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            if count > 0 {
                Text("\(count)")
                    .font(LexType.tabularCaption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(theme.palette.card)
                            .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                    )
            }

            Button {
                Task { await runScanAndScrape() }
            } label: {
                HStack(spacing: 6) {
                    if appState.library.isScraping {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(isZh ? "扫描并刮削" : "Scan & Scrape")
                        .font(LexType.footnote.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(theme.accent))
            }
            .buttonStyle(.plain)
            .disabled(appState.library.isScraping)
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var searchAndStatusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.palette.textTertiary)
                TextField(isZh ? "过滤本地影片…" : "Filter local library…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(LexType.body)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    .fill(theme.isClassic ? theme.palette.card : theme.styledSettingsCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                            .strokeBorder(theme.glassBorder, lineWidth: 0.75)
                    )
            )
            .frame(maxWidth: 320)

            if appState.library.isScraping || appState.library.scrapePendingCount > 0 {
                HStack(spacing: 6) {
                    if appState.library.isScraping {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle()
                            .fill(LexTheme.warning)
                            .frame(width: 6, height: 6)
                    }
                    Text(
                        appState.library.isScraping
                            ? (isZh ? "正在刮削…" : "Scraping…")
                            : (isZh ? "待刮削 \(appState.library.scrapePendingCount)" : "\(appState.library.scrapePendingCount) pending")
                    )
                    .font(LexType.tabularCaption.weight(.medium))
                    .foregroundStyle(theme.palette.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(theme.palette.card)
                        .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                )
            }

            if let scanMessage {
                Text(scanMessage)
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                appState.library.refreshLocalLibrary()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                    .frame(width: 30, height: 30)
                    .lexinemaCircleButtonSurface(theme: theme)
            }
            .buttonStyle(.plain)
            .help(S.refresh)
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.bottom, 8)
    }

    private func progressFraction(entry: EntryRow, userData: UserData) -> Double? {
        guard let runtime = entry.runtimeMs, runtime > 0, userData.positionMs > 0 else {
            return nil
        }
        return min(max(Double(userData.positionMs) / Double(runtime), 0), 1)
    }

    private func runScanAndScrape() async {
        let localSources = appState.sources.fileSources.filter { $0.kind == .local }
        var totalEnqueued = 0
        for src in localSources {
            totalEnqueued += await appState.library.enqueueLocalScan(source: src)
        }
        let summary = await appState.library.runScrapeOnce(limit: 40)
        let backfilled = await appState.library.runVideoSizeBackfill(limit: 20)
        scanMessage = isZh
            ? "新增 \(totalEnqueued) 项，刮削成功 \(summary.matched) 项，补全尺寸 \(backfilled) 项"
            : "Queued \(totalEnqueued), scraped \(summary.matched), sized \(backfilled)"
    }
}
