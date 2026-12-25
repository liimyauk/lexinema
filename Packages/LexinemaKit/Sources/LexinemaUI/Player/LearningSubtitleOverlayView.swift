import LexinemaCore
import LexinemaLearning
import LexinemaPlayback
import SwiftUI

/// Dual-line interactive learning subtitle overlay.
///
/// Splits the original cue into hoverable/clickable `SubtitleWordPiece` tokens
/// normalized via `WordToken.normalize`, and honors the user's `SubtitleStyle`
/// settings. Hovering exposes the 350ms dictionary preview; tapping opens the
/// full entry sheet.
public struct LearningSubtitleOverlayView: View {
    @Bindable public var viewModel: PlayerViewModel

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let style = viewModel.appState.settings.subtitleStyle
        let showTranslation = viewModel.appState.settings.showSubtitleTranslation
        let showMicroCapsule = viewModel.bottomBarVisible
            && viewModel.appState.settings.learningMode
            && !viewModel.cues.isEmpty
        let trailingAvoidance: CGFloat = viewModel.activeDrawer != nil ? 324 : 40
        let bottomOffset: CGFloat = viewModel.bottomBarVisible
            ? 108
            : CGFloat(max(24, viewModel.appState.settings.playerSubtitleStyle.positionPercent * 3.0 + 28))

        if viewModel.currentCue != nil || showMicroCapsule {
            VStack(spacing: 8) {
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

                if let cue = viewModel.currentCue {
                    let line = cue.plainText
                    let translation = viewModel.translations[viewModel.currentCueIndex] ?? ""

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

                        interactiveLine(line, style: style)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(argb: style.backgroundColor).opacity(style.backgroundOpacity))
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

    private func interactiveLine(_ line: String, style: SubtitleStyle) -> some View {
        let pieces = SubtitleWordTokenizer.tokenize(line)
        let activeNorm = viewModel.hoverWord?.normalizedWord.lowercased()

        return FlowWordLayout(spacing: 0, lineSpacing: 3) {
            ForEach(pieces) { piece in
                if let norm = piece.normalizedWord {
                    let isActive = activeNorm == norm.lowercased()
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

/// Centered wrapping layout for interactive subtitle word tokens.
private struct FlowWordLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = computeLines(subviews: subviews, maxWidth: maxWidth)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + CGFloat(max(0, lines.count - 1)) * lineSpacing
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = computeLines(subviews: subviews, maxWidth: bounds.width)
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

    private struct LineItem {
        let index: Int
        let size: CGSize
    }

    private struct Line {
        var items: [LineItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeLines(subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for (idx, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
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
        return lines
    }
}

/// Compact dark liquid glass micro-capsule shown right below dual-line subtitles
/// during active learning playback when controls are visible.
private struct LearningSubtitleMicroCapsule: View {
    @Bindable var viewModel: PlayerViewModel

    var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese
        let isLooping = viewModel.isLoopingCurrentSentence
        let showTranslation = viewModel.appState.settings.showSubtitleTranslation

        GlassSurface(
            role: .popover,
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
