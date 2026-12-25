import LexinemaCore
import LexinemaLearning
import SwiftUI

/// Compact Lexicon book-page hover dictionary card.
///
/// Georgia serif headword, monospaced phonetics, speaker button,
/// up to 3 definition groups, and a highlighter-marked context sentence.
public struct WordHoverCardView: View {
    public let state: HoverWordState
    public let onSpeak: () -> Void
    public let onOpenDetails: () -> Void
    public let onHoverChange: (Bool) -> Void

    public init(
        state: HoverWordState,
        onSpeak: @escaping () -> Void,
        onOpenDetails: @escaping () -> Void,
        onHoverChange: @escaping (Bool) -> Void
    ) {
        self.state = state
        self.onSpeak = onSpeak
        self.onOpenDetails = onOpenDetails
        self.onHoverChange = onHoverChange
    }

    public var body: some View {
        let entry = state.entry
        let phonetic = entry?.pronunciation ?? entry?.phonetics.first?.value ?? ""
        let definitions = Array((entry?.definitions ?? []).prefix(3))

        GlassSurface(
            role: .popover,
            cornerRadius: 12,
            padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Button(action: onOpenDetails) {
                        Text(entry?.word.isEmpty == false ? entry!.word : state.normalizedWord)
                            .font(LexType.serifHeadword)
                            .foregroundStyle(LexTheme.overlayTextPrimary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    if state.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }

                    iconButton(
                        systemImage: "speaker.wave.2",
                        active: false,
                        help: S.speak,
                        action: onSpeak
                    )
                }

                if !phonetic.isEmpty {
                    Text("/\(phonetic)/")
                        .font(LexType.tabularFootnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                }

                Rectangle()
                    .fill(LexTheme.overlayDivider)
                    .frame(height: 0.5)

                if state.isLoading {
                    Text(S.lookingUp)
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                } else if entry == nil {
                    Text(state.errorMessage ?? S.dictLookupFailed)
                        .font(LexType.footnote)
                        .foregroundStyle(Color(rgb: 0xFF9F0A))
                        .lineLimit(2)
                } else if definitions.isEmpty {
                    Text(S.noDictionaryResult)
                        .font(LexType.footnote)
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(definitions.enumerated()), id: \.offset) { idx, def in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if definitions.count > 1 {
                                    Text("\(idx + 1).")
                                        .font(LexType.tabularCaption)
                                        .foregroundStyle(LexTheme.overlayTextSecondary)
                                }
                                if !def.pos.isEmpty {
                                    Text(def.pos)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(LexTheme.overlayAccent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(LexTheme.overlayAccent.opacity(0.18))
                                        )
                                }
                                Text(def.meanings.joined(separator: "；"))
                                    .font(LexType.footnote)
                                    .foregroundStyle(LexTheme.overlayTextPrimary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }

                if !state.contextSentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Rectangle()
                        .fill(LexTheme.overlayDivider)
                        .frame(height: 0.5)

                    highlightedSentence(state.contextSentence, word: state.normalizedWord)
                        .font(.system(size: 12))
                        .lineLimit(3)
                }

                HStack {
                    Spacer()
                    Button(action: onOpenDetails) {
                        Text(S.currentLanguage == .simplifiedChinese ? "展开词典详情 ›" : "Full entry ›")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LexTheme.overlayAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 300)
        }
        .onHover { inside in
            onHoverChange(inside)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }

    private func iconButton(
        systemImage: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? LexTheme.marker : LexTheme.overlayTextPrimary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? LexTheme.marker.opacity(0.18) : LexTheme.overlayChip)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Renders a sentence with whole-word `WordToken` occurrences highlighted in highlighter yellow.
public func highlightedSentence(_ sentence: String, word: String) -> Text {
    let hits = WordToken.findOccurrences(in: sentence, word: word)
    guard !hits.isEmpty else {
        return Text(sentence).foregroundColor(LexTheme.overlayTextSecondary)
    }

    var attributed = AttributedString(sentence)
    attributed.foregroundColor = NSColor(white: 0.85, alpha: 0.9)

    for hit in hits {
        guard let swiftRange = hit.range(in: sentence),
              let attrRange = Range(swiftRange, in: attributed) else { continue }
        attributed[attrRange].foregroundColor = NSColor(srgbRed: 1.0, green: 0.89, blue: 0.42, alpha: 1.0)
        attributed[attrRange].backgroundColor = NSColor(srgbRed: 0.98, green: 0.82, blue: 0.20, alpha: 0.24)
        attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
    }
    return Text(attributed)
}

/// Full Lexicon Dictionary detail modal sheet with US/UK audio, complete
/// definitions, and all example sentences.
public struct DictionaryDetailSheetView: View {
    public let word: String
    public let entry: DictionaryEntry?
    public let contextSentence: String?
    public let onSpeak: (String?) -> Void
    public let onClose: () -> Void

    public init(
        word: String,
        entry: DictionaryEntry?,
        contextSentence: String?,
        onSpeak: @escaping (String?) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.word = word
        self.entry = entry
        self.contextSentence = contextSentence
        self.onSpeak = onSpeak
        self.onClose = onClose
    }

    public var body: some View {
        let displayWord = entry?.word.isEmpty == false ? entry!.word : word
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Text(displayWord)
                    .font(.custom("Georgia", size: 28).weight(.bold))
                    .foregroundStyle(LexTheme.overlayTextPrimary)

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LexTheme.overlayTextSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(LexTheme.overlayChip))
                }
                .buttonStyle(.plain)
            }
            .padding(20)

            // Phonetics & US/UK pronunciation triggers
            if let entry, (!entry.phonetics.isEmpty || entry.pronunciation != nil) {
                HStack(spacing: 12) {
                    ForEach(Array(entry.phonetics.enumerated()), id: \.offset) { _, p in
                        let audioUrl = p.label == "英" ? entry.ukAudioUrl : entry.usAudioUrl
                        Button {
                            onSpeak(audioUrl)
                        } label: {
                            HStack(spacing: 5) {
                                Text(p.displayLabel)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(LexTheme.overlayAccent)
                                Text("/\(p.value)/")
                                    .font(LexType.tabularFootnote)
                                    .foregroundStyle(LexTheme.overlayTextPrimary)
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(LexTheme.overlayChip)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if entry.phonetics.isEmpty, let pron = entry.pronunciation, !pron.isEmpty {
                        Button { onSpeak(entry.usAudioUrl ?? entry.ukAudioUrl) } label: {
                            HStack(spacing: 5) {
                                Text("/\(pron)/")
                                    .font(LexType.tabularFootnote)
                                    .foregroundStyle(LexTheme.overlayTextPrimary)
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule(style: .continuous).fill(LexTheme.overlayChip))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            Rectangle().fill(LexTheme.overlayDivider).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let context = contextSentence, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(S.currentLanguage == .simplifiedChinese ? "影片语境" : "In Context")
                                .font(LexType.caption)
                                .foregroundStyle(LexTheme.overlayTextSecondary)
                            highlightedSentence(context, word: word)
                                .font(.system(size: 14))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(LexTheme.overlayChip)
                                )
                        }
                    }

                    if let entry {
                        if !entry.definitions.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(S.currentLanguage == .simplifiedChinese ? "释义" : "Definitions")
                                    .font(LexType.caption)
                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                                ForEach(Array(entry.definitions.enumerated()), id: \.offset) { _, def in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        if !def.pos.isEmpty {
                                            Text(def.pos)
                                                .font(.system(size: 11.5, weight: .bold))
                                                .foregroundStyle(LexTheme.overlayAccent)
                                                .frame(width: 44, alignment: .leading)
                                        }
                                        Text(def.meanings.joined(separator: "；"))
                                            .font(.system(size: 14))
                                            .foregroundStyle(LexTheme.overlayTextPrimary)
                                    }
                                }
                            }
                        }

                        if !entry.examples.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(S.currentLanguage == .simplifiedChinese ? "例句" : "Examples")
                                    .font(LexType.caption)
                                    .foregroundStyle(LexTheme.overlayTextSecondary)
                                ForEach(Array(entry.examples.enumerated()), id: \.offset) { _, ex in
                                    VStack(alignment: .leading, spacing: 3) {
                                        highlightedSentence(ex.text, word: word)
                                            .font(.system(size: 13.5))
                                        if let tr = ex.translation, !tr.isEmpty {
                                            Text(tr)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(LexTheme.overlayTextSecondary)
                                        }
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.white.opacity(0.05))
                                    )
                                }
                            }
                        }
                    } else {
                        Text(S.lookingUp)
                            .font(LexType.body)
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 500, height: 520)
        .background(Color(rgb: 0x161618))
    }
}
