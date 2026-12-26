import LexinemaCore
import LexinemaPlayback
import SwiftUI

/// Right-hand drawer showing the full learning subtitle transcript with search,
/// automatic scroll tracking (paused while user hovers), click-to-seek, single-line
/// repeat, translation blind-listening toggle, and one-click translation for visible lines.
public struct LearningSubtitleListDrawerView: View {
    @Bindable public var viewModel: PlayerViewModel
    @State private var query: String = ""
    @State private var debouncedQuery: String = ""
    @State private var cachedFilteredIndices: [Int] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var isHoveringList: Bool = false

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let isEmptyQuery = debouncedQuery.isEmpty
        let resultCount = isEmptyQuery ? viewModel.cues.count : cachedFilteredIndices.count

        GlassSurface(
            role: .sidebar,
            cornerRadius: 16,
            padding: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
            darkOverlay: true
        ) {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 8) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Text(S.subtitleList)
                        .font(LexType.headline)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()

                    Button {
                        viewModel.appState.settings.showSubtitleTranslation.toggle()
                    } label: {
                        Image(systemName: viewModel.appState.settings.showSubtitleTranslation ? "eye.fill" : "eye.slash.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(
                                viewModel.appState.settings.showSubtitleTranslation
                                    ? LexTheme.overlayAccent
                                    : LexTheme.overlayTextSecondary
                            )
                    }
                    .buttonStyle(.plain)
                    .help(S.currentLanguage == .simplifiedChinese ? "显示/隐藏译文" : "Toggle translation")

                    Button {
                        viewModel.translateVisibleCues(around: max(0, viewModel.currentCueIndex))
                    } label: {
                        Image(systemName: "character.book.closed")
                            .font(.system(size: 12))
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(S.currentLanguage == .simplifiedChinese ? "翻译当前可见句" : "Translate visible lines")

                    Button {
                        viewModel.activeDrawer = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)

                // Search bar
                if !viewModel.cues.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                        TextField(S.searchSubtitle, text: $query)
                            .textFieldStyle(.plain)
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }

                Rectangle().fill(LexTheme.overlayDivider).frame(height: 0.5)

                if viewModel.cues.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 28))
                            .foregroundStyle(LexTheme.overlayTextSecondary.opacity(0.6))
                        Text(S.noSubtitles)
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                        Button {
                            viewModel.importExternalSubtitleWithPanel()
                        } label: {
                            Text(S.currentLanguage == .simplifiedChinese ? "导入本地字幕" : "Import Subtitle")
                                .font(LexType.caption)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(LexTheme.overlayChip))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                } else if resultCount == 0 {
                    Spacer()
                    Text(S.currentLanguage == .simplifiedChinese ? "没有匹配的台词" : "No matching lines")
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ZStack(alignment: .bottom) {
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    if isEmptyQuery {
                                        ForEach(0..<viewModel.cues.count, id: \.self) { index in
                                            SubtitleCueRowView(
                                                index: index,
                                                cue: viewModel.cues[index],
                                                isActive: index == viewModel.currentCueIndex,
                                                isLooping: viewModel.loopingCueIndex == index,
                                                translation: viewModel.translations[index] ?? "",
                                                showTranslation: viewModel.appState.settings.showSubtitleTranslation,
                                                onSeek: { viewModel.seek(to: viewModel.cues[index].start, exact: true) },
                                                onToggleLoop: { viewModel.toggleLoopCue(at: index) }
                                            )
                                            .id(index)
                                        }
                                    } else {
                                        ForEach(cachedFilteredIndices, id: \.self) { index in
                                            if viewModel.cues.indices.contains(index) {
                                                SubtitleCueRowView(
                                                    index: index,
                                                    cue: viewModel.cues[index],
                                                    isActive: index == viewModel.currentCueIndex,
                                                    isLooping: viewModel.loopingCueIndex == index,
                                                    translation: viewModel.translations[index] ?? "",
                                                    showTranslation: viewModel.appState.settings.showSubtitleTranslation,
                                                    onSeek: { viewModel.seek(to: viewModel.cues[index].start, exact: true) },
                                                    onToggleLoop: { viewModel.toggleLoopCue(at: index) }
                                                )
                                                .id(index)
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 6)
                            }
                            .onHover { isHoveringList = $0 }
                            .onChange(of: viewModel.currentCueIndex) { _, newIdx in
                                guard isEmptyQuery, !isHoveringList, newIdx >= 0 else { return }
                                withAnimation(.easeOut(duration: 0.22)) {
                                    proxy.scrollTo(newIdx, anchor: .center)
                                }
                            }

                            if isHoveringList && isEmptyQuery && viewModel.currentCueIndex >= 0 {
                                Button {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo(viewModel.currentCueIndex, anchor: .center)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "arrow.down.to.line")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(S.currentLanguage == .simplifiedChinese ? "回到当前句" : "Current line")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(Color.black.opacity(0.76))
                                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
                                    )
                                }
                                .buttonStyle(.plain)
                                .padding(.bottom, 10)
                                .transition(.opacity)
                            }
                        }
                    }
                }
            }
            .frame(width: 296)
        }
        .onChange(of: query) { _, next in
            searchTask?.cancel()
            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.isEmpty {
                debouncedQuery = ""
                cachedFilteredIndices = []
                return
            }
            searchTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                debouncedQuery = trimmed
                recomputeFilter(for: trimmed)
            }
        }
        .onChange(of: viewModel.cues.count) { _, _ in
            if !debouncedQuery.isEmpty {
                recomputeFilter(for: debouncedQuery)
            }
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
    }

    private func recomputeFilter(for trimmed: String) {
        guard !trimmed.isEmpty else {
            cachedFilteredIndices = []
            return
        }
        var matches: [Int] = []
        matches.reserveCapacity(min(viewModel.cues.count, 64))
        for (idx, cue) in viewModel.cues.enumerated() {
            if cue.plainText.localizedCaseInsensitiveContains(trimmed) {
                matches.append(idx)
                continue
            }
            if let tr = viewModel.translations[idx], tr.localizedCaseInsensitiveContains(trimmed) {
                matches.append(idx)
            }
        }
        cachedFilteredIndices = matches
    }
}

/// Standalone immutable row view so unrelated state updates do not rebuild unaffected cues.
private struct SubtitleCueRowView: View {
    let index: Int
    let cue: SubtitleCue
    let isActive: Bool
    let isLooping: Bool
    let translation: String
    let showTranslation: Bool
    let onSeek: () -> Void
    let onToggleLoop: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(PlayerTimelineState.formatTime(cue.start))
                    .font(LexType.tabularCaption)
                    .foregroundStyle(isActive ? LexTheme.overlayAccent : LexTheme.overlayTextSecondary)

                Text(cue.plainText)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(LexTheme.overlayTextPrimary)
                    .lineLimit(3)

                if showTranslation && !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 11.5))
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onToggleLoop) {
                Image(systemName: isLooping ? "repeat.1" : "repeat")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isLooping ? LexTheme.overlayAccent : LexTheme.overlayTextSecondary.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(isLooping ? LexTheme.overlayAccent.opacity(0.2) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(S.currentLanguage == .simplifiedChinese ? "单句循环" : "Loop line")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? LexTheme.overlaySelected : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSeek)
    }
}
