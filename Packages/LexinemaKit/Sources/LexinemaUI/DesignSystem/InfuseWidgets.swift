import AppKit
import LexinemaCore
import SwiftUI

// MARK: - SectionHeaderRow

public struct SectionHeaderRow: View {
    @Environment(\.lexTheme) private var theme

    public let title: String
    public let subtitle: String?
    public let onViewAll: (() -> Void)?

    public init(
        title: String,
        subtitle: String? = nil,
        onViewAll: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onViewAll = onViewAll
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LexSpace.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(LexType.footnote)
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
            Spacer()
            if let onViewAll {
                Button(action: onViewAll) {
                    HStack(spacing: 3) {
                        Text(S.currentLanguage == .simplifiedChinese ? "查看全部" : "View All")
                            .font(LexType.footnote.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(theme.palette.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, LexSpace.gutter)
    }
}

// MARK: - HorizontalShelfScroll

public struct HorizontalShelfScroll<Item: Identifiable, ItemView: View>: View {
    public let items: [Item]
    public let spacing: CGFloat
    public let itemWidth: CGFloat
    public let content: (Item) -> ItemView

    public init(
        items: [Item],
        spacing: CGFloat = 14,
        itemWidth: CGFloat = 140,
        @ViewBuilder content: @escaping (Item) -> ItemView
    ) {
        self.items = items
        self.spacing = spacing
        self.itemWidth = itemWidth
        self.content = content
    }

    public var body: some View {
        if items.count > 4 {
            ScrollViewReader { proxy in
                ZStack {
                    shelfScrollView
                    ShelfHoverOverlay(
                        onScrollLeading: {
                            if let first = items.first {
                                withAnimation(LexMotion.base) {
                                    proxy.scrollTo(first.id, anchor: .leading)
                                }
                            }
                        },
                        onScrollTrailing: {
                            if let last = items.last {
                                withAnimation(LexMotion.base) {
                                    proxy.scrollTo(last.id, anchor: .trailing)
                                }
                            }
                        }
                    )
                }
            }
        } else {
            shelfScrollView
        }
    }

    private var shelfScrollView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: spacing) {
                ForEach(items) { item in
                    content(item)
                        .frame(width: itemWidth, alignment: .top)
                }
            }
            .padding(.horizontal, LexSpace.gutter)
            .padding(.vertical, 4)
        }
    }
}

/// Isolated hover controller for horizontal shelf paging arrows so vertical
/// scrolling over shelves never invalidates `LazyHStack` or card builders.
private struct ShelfHoverOverlay: View {
    @Environment(\.lexTheme) private var theme
    let onScrollLeading: () -> Void
    let onScrollTrailing: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack {
            if isHovered {
                arrowButton(systemName: "chevron.left", action: onScrollLeading)
            }
            Spacer()
            if isHovered {
                arrowButton(systemName: "chevron.right", action: onScrollTrailing)
            }
        }
        .padding(.horizontal, 10)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
                .padding(EdgeInsets(top: 7, leading: 9, bottom: 7, trailing: 9))
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.isLight ? Color.white.opacity(0.84) : Color.black.opacity(0.58))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    theme.isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.18),
                                    lineWidth: 0.5
                                )
                        )
                )
        }
        .buttonStyle(.plain)
        .transition(.opacity)
    }
}

/// Non-blocking AppKit hover tracker whose `hitTest(_:)` returns `nil`, so it
/// never intercepts clicks or scroll gestures while still updating hover state
/// in an isolated overlay view.
struct PassiveHoverTracker: NSViewRepresentable {
    let onHoverChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    final class TrackingNSView: NSView {
        var onHoverChange: (@MainActor (Bool) -> Void)?
        private var trackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChange?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChange?(false)
        }
    }
}

// MARK: - EmptyStateView

public struct EmptyStateView: View {
    @Environment(\.lexTheme) private var theme

    public let systemImage: String
    public let title: String
    public let message: String?
    public let actionTitle: String?
    public let action: (() -> Void)?

    public init(
        systemImage: String,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: LexSpace.md) {
            Image(systemName: systemImage)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(theme.palette.textTertiary)
            Text(title)
                .font(LexType.headline)
                .foregroundStyle(theme.palette.textPrimary)
            if let message, !message.isEmpty {
                Text(message)
                    .font(LexType.body)
                    .foregroundStyle(theme.palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(LexType.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .fill(theme.accent)
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(LexSpace.xl)
    }
}

// MARK: - LoadingSkeletonRow

public struct LoadingSkeletonRow: View {
    @Environment(\.lexTheme) private var theme

    public let count: Int
    public let cardWidth: CGFloat
    public let aspectRatio: CGFloat

    @State private var pulse = false

    public init(
        count: Int = 6,
        cardWidth: CGFloat = 136,
        aspectRatio: CGFloat = 2.0 / 3.0
    ) {
        self.count = count
        self.cardWidth = cardWidth
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        HStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                        .fill(theme.palette.card.opacity(pulse ? 0.5 : 0.9))
                        .frame(width: cardWidth, height: cardWidth / aspectRatio)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(theme.palette.card.opacity(pulse ? 0.4 : 0.8))
                        .frame(width: cardWidth * 0.72, height: 11)
                }
            }
        }
        .padding(.horizontal, LexSpace.gutter)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
