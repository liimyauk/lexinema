import LexinemaCore
import LexinemaSources
import LexinemaState
import SwiftUI

/// Cast / crew filmography page with blurred avatar Hero header.
public struct PersonDetailView: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    public let appState: AppState
    public let sourceId: String
    public let person: CatalogPerson
    public let onNavigate: ((MainNavigationDestination) -> Void)?

    @State private var items: [CatalogItem]?
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 14, alignment: .top),
    ]

    public init(
        appState: AppState,
        sourceId: String,
        person: CatalogPerson,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = sourceId
        self.person = person
        self.onNavigate = onNavigate
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if let errorMessage {
                EmptyStateView(
                    systemImage: "exclamationmark.triangle",
                    title: errorMessage,
                    actionTitle: S.retry
                ) {
                    Task { await load() }
                }
            } else if let items {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 20) {
                        heroHeader(count: items.count)
                        if items.isEmpty {
                            EmptyStateView(
                                systemImage: "film",
                                title: S.noPersonItems
                            )
                            .frame(height: 280)
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                                ForEach(items) { item in
                                    CatalogCardView(
                                        item: item,
                                        style: .poster,
                                        imageCache: appState.imageCache,
                                        posterStore: appState.library.posterStore,
                                        onPlay: {
                                            Task {
                                                await ServerItemPlaybackHelper.playCatalogItem(
                                                    appState: appState,
                                                    sourceId: sourceId,
                                                    item: item
                                                )
                                            }
                                        },
                                        onDetails: {
                                            onNavigate?(.mediaDetail(sourceId: sourceId, item: item))
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, LexSpace.gutter)
                            .padding(.bottom, LexSpace.xxl)
                        }
                    }
                }
                .ignoresSafeArea(edges: .top)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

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
            await load()
        }
    }

    private func heroHeader(count: Int) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let imageUrl = person.imageUrl, !imageUrl.isEmpty {
                Color.clear
                    .frame(height: 220)
                    .overlay {
                        CachedRemoteImage(
                            url: imageUrl,
                            contentMode: .fill,
                            maxPixelSize: 320,
                            imageCache: appState.imageCache,
                            posterStore: appState.library.posterStore
                        )
                        .opacity(0.28)
                    }
                    .clipped()
            }

            LinearGradient(
                stops: [
                    .init(color: theme.palette.background.opacity(0.32), location: 0.0),
                    .init(color: theme.palette.background.opacity(0.78), location: 0.58),
                    .init(color: theme.palette.background, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 220)

            HStack(spacing: 20) {
                CachedRemoteImage(
                    url: person.imageUrl,
                    contentMode: .fill,
                    maxPixelSize: 320,
                    imageCache: appState.imageCache,
                    posterStore: appState.library.posterStore
                )
                .frame(width: 96, height: 96)
                .background(theme.palette.card)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text(person.name)
                        .font(LexType.display)
                        .foregroundStyle(theme.palette.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(person.role ?? person.typeLabel)
                            .font(LexType.footnote.weight(.medium))
                            .foregroundStyle(theme.palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(theme.palette.card.opacity(0.88))
                                    .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                            )
                        if count > 0 {
                            Text("\(count)")
                                .font(LexType.tabularFootnote.weight(.semibold))
                                .foregroundStyle(theme.palette.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(theme.palette.card.opacity(0.88))
                                        .overlay(Capsule().strokeBorder(theme.palette.divider, lineWidth: 0.5))
                                )
                        }
                    }
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.bottom, 14)
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            guard let src = await ServerItemPlaybackHelper.serverSource(appState: appState, sourceId: sourceId) else {
                errorMessage = S.serverUnavailable
                return
            }
            items = try await src.personItems(personId: person.id)
        } catch {
            errorMessage = S.detailLoadFailed
        }
    }
}
