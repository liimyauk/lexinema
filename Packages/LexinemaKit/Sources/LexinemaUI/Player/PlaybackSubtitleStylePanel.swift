import LexinemaCore
import SwiftUI

/// Dual-mode subtitle style editor popover for both mpv native `PlayerSubtitleStyle`
/// and learning overlay `SubtitleStyle`, with live preview and reset-to-defaults.
public struct PlaybackSubtitleStylePanel: View {
    public enum Tab: String, CaseIterable {
        case player
        case learning
    }

    @Bindable public var viewModel: PlayerViewModel
    @State private var tab: Tab = .player

    public init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let zh = S.currentLanguage == .simplifiedChinese

        GlassSurface(
            role: .popover,
            cornerRadius: 14,
            padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14),
            darkOverlay: true
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(S.playerSubtitleStyle)
                        .font(LexType.headline)
                        .foregroundStyle(LexTheme.overlayTextPrimary)
                    Spacer()
                    Button {
                        viewModel.activePopover = .tracks
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LexTheme.overlayTextSecondary)
                    }
                    .buttonStyle(.plain)
                }

                // Mode switcher
                HStack(spacing: 4) {
                    tabPill(zh ? "播放器字幕" : "Player", active: tab == .player) { tab = .player }
                    tabPill(zh ? "学习双行" : "Learning", active: tab == .learning) { tab = .learning }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))

                if tab == .player {
                    playerStyleSection(zh: zh)
                } else {
                    learningStyleSection(zh: zh)
                }

                Rectangle().fill(LexTheme.overlayDivider).frame(height: 0.5)

                HStack {
                    Spacer()
                    Button {
                        if tab == .player {
                            viewModel.appState.settings.playerSubtitleStyle = .fallback
                            viewModel.appState.settings.playerSubtitleScale = SettingsStore.defaultPlayerSubtitleScale
                            viewModel.rawAssOverride = false
                            viewModel.applyPlayerSubtitleStyleToMpv()
                        } else {
                            viewModel.appState.settings.subtitleStyle = .fallback
                        }
                    } label: {
                        Text(S.resetDefaults)
                            .font(LexType.caption)
                            .foregroundStyle(LexTheme.overlayAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 300)
        }
    }

    private func tabPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LexType.caption)
                .foregroundStyle(active ? Color.white : LexTheme.overlayTextSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? LexTheme.overlayAccent.opacity(0.85) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func playerStyleSection(zh: Bool) -> some View {
        let style = viewModel.appState.settings.playerSubtitleStyle
        let disabled = viewModel.rawAssOverride

        return VStack(alignment: .leading, spacing: 10) {
            // Live preview chip
            HStack {
                Spacer()
                Text(zh ? "字幕样式预览 · Preview" : "Subtitle Preview")
                    .font(.system(size: CGFloat(13 * viewModel.appState.settings.playerSubtitleScale)))
                    .foregroundStyle(Color(argb: style.fontColor))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(argb: style.backgroundColor).opacity(style.backgroundOpacity))
                    )
                Spacer()
            }
            .padding(.vertical, 6)

            colorRow(
                label: S.playerSubtitleFontColor,
                selected: style.fontColor,
                options: PlayerSubtitleStyle.fontColorOptions,
                disabled: disabled
            ) { argb in
                viewModel.appState.settings.playerSubtitleStyle = style.copyWith(fontColor: argb)
                viewModel.applyPlayerSubtitleStyleToMpv()
            }

            colorRow(
                label: S.playerSubtitleBackground,
                selected: style.backgroundColor,
                options: PlayerSubtitleStyle.backgroundOptions,
                disabled: disabled
            ) { argb in
                viewModel.appState.settings.playerSubtitleStyle = style.copyWith(backgroundColor: argb)
                viewModel.applyPlayerSubtitleStyleToMpv()
            }

            sliderRow(
                label: S.playerSubtitleScale,
                valueText: String(format: "%.2fx", viewModel.appState.settings.playerSubtitleScale),
                disabled: disabled
            ) {
                Slider(
                    value: Binding(
                        get: { viewModel.appState.settings.playerSubtitleScale },
                        set: {
                            viewModel.appState.settings.playerSubtitleScale = $0
                            viewModel.applyPlayerSubtitleStyleToMpv()
                        }
                    ),
                    in: PlayerSubtitleStyle.minScale...PlayerSubtitleStyle.maxScale,
                    step: PlayerSubtitleStyle.scaleStep
                )
                .disabled(disabled)
            }

            sliderRow(
                label: S.playerSubtitlePosition,
                valueText: "\(Int(style.positionPercent.rounded()))%",
                disabled: disabled
            ) {
                Slider(
                    value: Binding(
                        get: { style.positionPercent },
                        set: {
                            viewModel.appState.settings.playerSubtitleStyle = style.copyWith(positionPercent: $0)
                            viewModel.applyPlayerSubtitleStyleToMpv()
                        }
                    ),
                    in: PlayerSubtitleStyle.minPositionPercent...PlayerSubtitleStyle.maxPositionPercent
                )
                .disabled(disabled)
            }

            sliderRow(
                label: S.opacity,
                valueText: "\(Int((style.backgroundOpacity * 100).rounded()))%",
                disabled: disabled
            ) {
                Slider(
                    value: Binding(
                        get: { style.backgroundOpacity },
                        set: {
                            viewModel.appState.settings.playerSubtitleStyle = style.copyWith(backgroundOpacity: $0)
                            viewModel.applyPlayerSubtitleStyleToMpv()
                        }
                    ),
                    in: 0...1
                )
                .disabled(disabled)
            }

            HStack {
                Text(zh ? "原始 ASS 样式" : "Original ASS style")
                    .font(LexType.footnote)
                    .foregroundStyle(LexTheme.overlayTextPrimary)
                Spacer()
                LexinemaSwitch(
                    isOn: Binding(
                        get: { viewModel.rawAssOverride },
                        set: {
                            viewModel.rawAssOverride = $0
                            viewModel.applyPlayerSubtitleStyleToMpv()
                        }
                    ),
                    overlay: true
                )
            }
        }
    }

    private func learningStyleSection(zh: Bool) -> some View {
        let style = viewModel.appState.settings.subtitleStyle

        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 2) {
                Text(zh ? "你好，世界。" : "Hello, world.")
                    .font(.system(size: min(16, CGFloat(style.translationSize) * 0.7), weight: .medium))
                    .foregroundStyle(Color(argb: style.translationColor))
                Text("Hello, world.")
                    .font(.system(size: min(16, CGFloat(style.originalSize) * 0.7)))
                    .foregroundStyle(Color(argb: style.originalColor))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(argb: style.backgroundColor).opacity(style.backgroundOpacity))
            )

            colorRow(
                label: zh ? "原文颜色" : "Original Color",
                selected: style.originalColor,
                options: SubtitleStyle.colorOptions,
                disabled: false
            ) { argb in
                viewModel.appState.settings.subtitleStyle = style.copyWith(originalColor: argb)
            }

            colorRow(
                label: zh ? "译文颜色" : "Translation Color",
                selected: style.translationColor,
                options: SubtitleStyle.colorOptions,
                disabled: false
            ) { argb in
                viewModel.appState.settings.subtitleStyle = style.copyWith(translationColor: argb)
            }

            sliderRow(label: zh ? "原文字号" : "Original Size", valueText: "\(style.originalSize)pt", disabled: false) {
                Slider(
                    value: Binding(
                        get: { Double(style.originalSize) },
                        set: { viewModel.appState.settings.subtitleStyle = style.copyWith(originalSize: Int($0.rounded())) }
                    ),
                    in: Double(SubtitleStyle.minFontSize)...Double(SubtitleStyle.maxFontSize),
                    step: 1
                )
            }

            sliderRow(label: zh ? "译文字号" : "Translation Size", valueText: "\(style.translationSize)pt", disabled: false) {
                Slider(
                    value: Binding(
                        get: { Double(style.translationSize) },
                        set: { viewModel.appState.settings.subtitleStyle = style.copyWith(translationSize: Int($0.rounded())) }
                    ),
                    in: Double(SubtitleStyle.minFontSize)...Double(SubtitleStyle.maxFontSize),
                    step: 1
                )
            }

            sliderRow(
                label: zh ? "背景透明度" : "Backdrop Opacity",
                valueText: "\(Int((style.backgroundOpacity * 100).rounded()))%",
                disabled: false
            ) {
                Slider(
                    value: Binding(
                        get: { style.backgroundOpacity },
                        set: { viewModel.appState.settings.subtitleStyle = style.copyWith(backgroundOpacity: $0) }
                    ),
                    in: 0...1
                )
            }
        }
    }

    private func colorRow(
        label: String,
        selected: UInt32,
        options: [UInt32],
        disabled: Bool,
        onSelect: @escaping (UInt32) -> Void
    ) -> some View {
        HStack {
            Text(label)
                .font(LexType.footnote)
                .foregroundStyle(disabled ? LexTheme.overlayTextSecondary : LexTheme.overlayTextPrimary)
            Spacer()
            HStack(spacing: 6) {
                ForEach(options, id: \.self) { argb in
                    Button {
                        onSelect(argb)
                    } label: {
                        Circle()
                            .fill(Color(argb: argb))
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle()
                                    .stroke(argb == selected ? LexTheme.overlayAccent : Color.white.opacity(0.35), lineWidth: argb == selected ? 2 : 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
        }
        .opacity(disabled ? 0.45 : 1.0)
    }

    private func sliderRow<Control: View>(
        label: String,
        valueText: String,
        disabled: Bool,
        @ViewBuilder control: () -> Control
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .font(LexType.footnote)
                    .foregroundStyle(LexTheme.overlayTextSecondary)
                Spacer()
                Text(valueText)
                    .font(LexType.tabularCaption)
                    .foregroundStyle(LexTheme.overlayTextPrimary)
            }
            control()
                .tint(LexTheme.overlayAccent)
        }
        .opacity(disabled ? 0.45 : 1.0)
    }
}
