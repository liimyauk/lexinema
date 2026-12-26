import LexinemaCore
import LexinemaLearning
import LexinemaPlayback
import SwiftUI

/// Dual-line interactive learning subtitle overlay.
///
/// Consumes precomputed `viewModel.currentCuePieces` tokens (with cached `lookupKey`)
/// and isolates `WordHoverCardView` into its own observation leaf so dictionary network
/// responses never re-render or relayout the interactive subtitle word flow.
public struct LearningSubtitleOverlayView: View {
    @Bindable public var viewModel: PlayerViewModel

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let style = viewModel.appState.settings.subtitleStyle
        let showMicroCapsule = viewModel.bottomBarVisible
            && viewModel.appState.settings.learningMode
            && !viewModel.cues.isEmpty
        let trailingAvoidance: CGFloat = viewModel.activeDrawer != nil ? 324 : 40
        let bottomOffset: CGFloat = viewModel.bottomBarVisible
            ? 108
            : CGFloat(max(24, viewModel.appState.settings.playerSubtitleStyle.positionPercent * 3.0 + 28))

        if viewModel.currentCue != nil || showMicroCapsule {
            VStack(spacing: 8) {
                HoverWordCardContainer(viewModel: viewModel)

                if let cue = viewModel.currentCue {
                    LearningSubtitleLineView(
                        viewModel: viewModel,
                        line: cue.plainText,
                        cueIndex: viewModel.currentCueIndex,
                        style: style
                    )
                }

                if showMicroCapsule {
                    LearningSubtitleMicroCapsule(viewModel: viewModel)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .padding(.leading, 40)
            .padding(.trailing, trailingAvoidance)
            .padding(.bottom, bottomOffset)
            .animation(.easeOut(duration: 0.16), value: viewModel.bottomBarVisible)
            .animation(.easeOut(duration: 0.22), value: viewModel.activeDrawer != nil)
            .animation(.easeOut(duration: 0.18), value: showMicroCapsule)
        }
    }
}

/// Isolated observation leaf for the hover dictionary card.
/// Dictionary network responses (`entry`, `isLoading`, `errorMessage`) update only this view.
private struct HoverWordCardContainer: View {
    let viewModel: PlayerViewModel

    var body: some View {
        if let hover = viewModel.hoverWord {
            WordHoverCardView(
                state: hover,
                onSpeak: {
                    viewModel.speakWord(hover.normalizedWord, audioUrlString: hover.entry?.usAudioUrl ?? hover.entry?.ukAudioUrl)
                },
                onOpenDetails: {
                    viewModel.openDictionaryModal(from: hover)
                },
                onHoverChange: { inside in
                    if inside {
                        viewModel.onHoverCardEntered()
                    } else {
                        viewModel.onHoverCardExited()
                    }
                }
            )
        }
    }
}

/// Isolated dual-line cue renderer that reads `activeHoverLookupKey` instead of `hoverWord`,
/// so dictionary entry arrival does not invalidate or relayout the word flow.
private struct LearningSubtitleLineView: View {
    let viewModel: PlayerViewModel
    let line: String
    let cueIndex: Int
    let style: SubtitleStyle

    var body: some View {
        let showTranslation = viewModel.appState.settings.showSubtitleTranslation
        let translation = viewModel.translations[cueIndex] ?? ""
        let pieces = viewModel.currentCuePieces
        let activeKey = viewModel.activeHoverLookupKey

        VStack(spacing: 4) {
            if showTranslation && !translation.isEmpty {
                Text(translation)
                    .font(.system(
                        size: CGFloat(style.translationSize),
                        weight: fontWeight(for: style.translationWeight)
                    ))
                    .foregroundStyle(Color(argb: style.translationColor))
                    .multilineTextAlignment(.center)
            }

            FlowWordLayout(spacing: 0, lineSpacing: 3) {
                ForEach(pieces) { piece in
                    if let norm = piece.normalizedWord {
                        let isActive = activeKey == piece.lookupKey
                        Text(piece.text)
                            .font(.system(
                                size: CGFloat(style.originalSize),
                                weight: fontWeight(for: style.originalWeight)
                            ))
                            .foregroundStyle(isActive ? LexTheme.marker : Color(argb: style.originalColor))
                            .padding(.horizontal, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(isActive ? LexTheme.marker.opacity(0.22) : Color.clear)
                            )
                            .onHover { hovering in
                                if hovering {
                                    viewModel.onWordHoverBegan(rawWord: piece.text, contextSentence: line)
                                } else {
                                    viewModel.onWordHoverEnded()
                                }
                            }
                            .onTapGesture {
                                viewModel.onWordHoverBegan(rawWord: piece.text, contextSentence: line)
                                if !viewModel.isPaused {
                                    viewModel.pause()
                                    viewModel.pausedByWordHover = true
                                }
                                let state = HoverWordState(
                                    rawWord: piece.text,
                                    normalizedWord: norm,
                                    contextSentence: line,
                                    entry: viewModel.hoverWord?.normalizedWord == norm ? viewModel.hoverWord?.entry : nil,
                                    isLoading: viewModel.hoverWord?.normalizedWord == norm ? (viewModel.hoverWord?.isLoading ?? true) : true
                                )
                                viewModel.openDictionaryModal(from: state)
                            }
                    } else {
                        Text(piece.text)
                            .font(.system(
                                size: CGFloat(style.originalSize),
                                weight: fontWeight(for: style.originalWeight)
                            ))
                            .foregroundStyle(Color(argb: style.originalColor))
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(argb: style.backgroundColor).opacity(style.backgroundOpacity))
        )
    }

    private func fontWeight(for weight: Int) -> Font.Weight {
        switch weight {
        case ...200: return .ultraLight
        case 201...300: return .light
        case 301...400: return .regular
        case 401...500: return .medium
        case 501...600: return .semibold
        case 601...700: return .bold
        default: return .heavy
        }
    }
}

/// Centered wrapping layout for interactive subtitle word tokens with `Layout.Cache`
/// so `sizeThatFits` and `placeSubviews` measure each subview only once per content change.
private struct FlowWordLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 2

    struct CacheData {
        var sizes: [CGSize] = []
        var lastMaxWidth: CGFloat = -1
        var lines: [Line] = []
    }

    struct LineItem {
        let index: Int
        let size: CGSize
    }

    struct Line {
        var items: [LineItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> CacheData {
        CacheData(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout CacheData, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        cache.lastMaxWidth = -1
        cache.lines.removeAll(keepingCapacity: true)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CacheData) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = resolvedLines(maxWidth: maxWidth, subviews: subviews, cache: &cache)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + CGFloat(max(0, lines.count - 1)) * lineSpacing
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CacheData) {
        let lines = resolvedLines(maxWidth: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for line in lines {
            var x = bounds.midX - line.width / 2
            for item in line.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func resolvedLines(maxWidth: CGFloat, subviews: Subviews, cache: inout CacheData) -> [Line] {
        if cache.sizes.count != subviews.count {
            cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            cache.lastMaxWidth = -1
        }
        if abs(cache.lastMaxWidth - maxWidth) < 0.5 && !cache.lines.isEmpty {
            return cache.lines
        }
        var lines: [Line] = []
        var current = Line()
        for (idx, size) in cache.sizes.enumerated() {
            let extra = current.items.isEmpty ? size.width : spacing + size.width
            if !current.items.isEmpty && current.width + extra > maxWidth {
                lines.append(current)
                current = Line()
            }
            current.items.append(LineItem(index: idx, size: size))
            current.width += current.items.count == 1 ? size.width : spacing + size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            lines.append(current)
        }
        cache.lastMaxWidth = maxWidth
        cache.lines = lines
        return lines
    }
}

/// Compact dark liquid glass micro-capsule shown right below dual-line subtitles
/// during active learning playback when controls are visible.
/// Uses pure SwiftUI `SwiftUIGlassSurface` to avoid `NSVisualEffectView` overhead over video.
private struct LearningSubtitleMicroCapsule: View {
    @Bindable var viewModel: PlayerViewModel

    var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        let isLooping = viewModel.isLoopingCurrentSentence
        let showTranslation = viewModel.appState.settings.showSubtitleTranslation

        SwiftUIGlassSurface(
            cornerRadius: 999,
            padding: EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6),
            darkOverlay: true
        ) {
            HStack(spacing: 4) {
                capsuleButton(
                    icon: "chevron.left",
                    label: zh ? "上一句" : "Prev",
                    active: false,
                    iconTrailing: false,
                    help: zh ? "上一句 (A / ⇧←)" : "Previous Line (A / ⇧←)"
                ) {
                    viewModel.jumpToPreviousSentence()
                }

                capsuleButton(
                    icon: isLooping ? "repeat.1" : "repeat",
                    label: zh ? "单句复读" : "Loop",
                    active: isLooping,
                    iconTrailing: false,
                    help: zh ? "单句复读 (R)" : "Repeat Line (R)"
                ) {
                    viewModel.toggleRepeatCurrentSentence()
                }

                capsuleButton(
                    icon: "chevron.right",
                    label: zh ? "下一句" : "Next",
                    active: false,
                    iconTrailing: true,
                    help: zh ? "下一句 (D / ⇧→)" : "Next Line (D / ⇧→)"
                ) {
                    viewModel.jumpToNextSentence()
                }

                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: 12)
                    .padding(.horizontal, 2)

                Button {
                    viewModel.toggleSubtitleTranslation()
                } label: {
                    Text(zh ? "译" : "TR")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(showTranslation ? LexTheme.overlayAccent : LexTheme.overlayTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(showTranslation ? LexTheme.overlayAccent.opacity(0.24) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(zh ? "显示/隐藏译文 (⇧T)" : "Toggle Translation (⇧T)")
            }
        }
    }

    private func capsuleButton(
        icon: String,
        label: String,
        active: Bool,
        iconTrailing: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if !iconTrailing {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                if iconTrailing {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .foregroundStyle(active ? LexTheme.overlayAccent : LexTheme.overlayTextPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? LexTheme.overlayAccent.opacity(0.24) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
