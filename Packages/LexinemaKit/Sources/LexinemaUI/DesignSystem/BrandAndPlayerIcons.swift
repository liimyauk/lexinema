import LexinemaCore
import SwiftUI

// MARK: - Media Server Brand Vector Icons
// Pure SwiftUI vector shapes reproducing assets/brands/{emby,jellyfin,plex}.svg
// for razor-sharp Retina rendering without relying on NSImage raw SVG loading.

public struct EmbyBrandIcon: View {
    public var size: CGFloat

    public init(size: CGFloat = 16) {
        self.size = size
    }

    public var body: some View {
        ZStack {
            EmbyDiamondShape()
                .fill(Color(rgb: 0x52B54B))
            EmbyPlayTriangle()
                .fill(Color.white)
        }
        .frame(width: size, height: size)
    }
}

private struct EmbyDiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 512.0
        let ox = rect.midX - 256 * s
        let oy = rect.midY - 256 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + (y - 97) * s)
        }
        var p = Path()
        p.move(to: pt(97.1, 229.4))
        p.addLine(to: pt(123.6, 255.9))
        p.addLine(to: pt(0, 379.5))
        p.addLine(to: pt(132.4, 511.9))
        p.addLine(to: pt(158.9, 485.4))
        p.addLine(to: pt(282.5, 609))
        p.addLine(to: pt(423.7, 467.8))
        p.addLine(to: pt(397.2, 441.3))
        p.addLine(to: pt(512, 326.5))
        p.addLine(to: pt(379.6, 194.1))
        p.addLine(to: pt(353.1, 220.6))
        p.addLine(to: pt(229.5, 97))
        p.closeSubpath()
        return p
    }
}

private struct EmbyPlayTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 512.0
        let ox = rect.midX - 256 * s
        let oy = rect.midY - 256 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        p.move(to: pt(196.8, 351.2))
        p.addLine(to: pt(196.8, 158.2))
        p.addLine(to: pt(366, 254.7))
        p.closeSubpath()
        return p
    }
}

public struct JellyfinBrandIcon: View {
    public var size: CGFloat

    public init(size: CGFloat = 16) {
        self.size = size
    }

    public var body: some View {
        let gradient = LinearGradient(
            colors: [Color(rgb: 0xAA5CC3), Color(rgb: 0x00A4DC)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        ZStack {
            JellyfinOuterShape()
                .fill(gradient, style: FillStyle(eoFill: true))
            JellyfinInnerShape()
                .fill(gradient)
        }
        .frame(width: size, height: size)
    }
}

private struct JellyfinOuterShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 512.0
        let ox = rect.midX - 256 * s
        let oy = rect.midY - 256 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        p.move(to: pt(256, 23.3))
        p.addCurve(to: pt(26.4, 443.4), control1: pt(194.4, 23.3), control2: pt(-3.8, 382.7))
        p.addCurve(to: pt(485.6, 443.4), control1: pt(56.6, 504.1), control2: pt(455.7, 503.4))
        p.addCurve(to: pt(256, 23.3), control1: pt(515.5, 383.4), control2: pt(317.6, 23.3))
        p.closeSubpath()

        p.move(to: pt(406.5, 390.8))
        p.addCurve(to: pt(105.6, 390.8), control1: pt(386.9, 430.1), control2: pt(125.4, 430.6))
        p.addCurve(to: pt(256, 115.5), control1: pt(85.8, 351), control2: pt(215.7, 115.5))
        p.addCurve(to: pt(406.5, 390.8), control1: pt(296.3, 115.5), control2: pt(426.1, 351.4))
        p.closeSubpath()
        return p
    }
}

private struct JellyfinInnerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 512.0
        let ox = rect.midX - 256 * s
        let oy = rect.midY - 256 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        p.move(to: pt(256, 201.6))
        p.addCurve(to: pt(179.8, 341.0), control1: pt(235.6, 201.6), control2: pt(169.8, 320.9))
        p.addCurve(to: pt(332.2, 341.0), control1: pt(189.8, 361.1), control2: pt(322.3, 360.9))
        p.addCurve(to: pt(256, 201.6), control1: pt(342.1, 321.1), control2: pt(276.5, 201.6))
        p.closeSubpath()
        return p
    }
}

public struct PlexBrandIcon: View {
    public var size: CGFloat

    public init(size: CGFloat = 16) {
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.15, style: .continuous)
                .fill(Color(rgb: 0x282A2D))
            PlexChevronShape()
                .fill(Color(rgb: 0xE5A00D))
        }
        .frame(width: size, height: size)
    }
}

private struct PlexChevronShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 512.0
        let ox = rect.midX - 256 * s
        let oy = rect.midY - 256 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }
        var p = Path()
        p.move(to: pt(256, 70))
        p.addLine(to: pt(148, 70))
        p.addLine(to: pt(256, 256))
        p.addLine(to: pt(148, 442))
        p.addLine(to: pt(256, 442))
        p.addLine(to: pt(364, 256))
        p.closeSubpath()
        return p
    }
}

/// Unified brand / source kind icon used in sidebar, home scope switcher, and cards.
public struct SourceKindIcon: View {
    public let kind: SourceKind?
    public let size: CGFloat
    @Environment(\.lexTheme) private var theme

    public init(kind: SourceKind?, size: CGFloat = 14) {
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        switch kind {
        case .emby:
            EmbyBrandIcon(size: size)
        case .jellyfin:
            JellyfinBrandIcon(size: size)
        case .plex:
            PlexBrandIcon(size: size)
        case .local:
            Image(systemName: "folder.fill")
                .font(.system(size: size * 0.9, weight: .semibold))
                .foregroundStyle(theme.accent)
        case .smb, .nfs, .ftp, .webdav:
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: size * 0.9, weight: .semibold))
                .foregroundStyle(theme.accent)
        case .remoteFiles:
            Image(systemName: "cloud.fill")
                .font(.system(size: size * 0.9, weight: .semibold))
                .foregroundStyle(theme.accent)
        case nil:
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: size * 0.9, weight: .semibold))
                .foregroundStyle(theme.accent)
        }
    }
}

// MARK: - Player Control Icons

public enum PlayerControlGlyph: String, Sendable, CaseIterable {
    case play
    case pause
    case rewind
    case fastForward
    case skipNext
    case skipPrevious
    case volumeHigh
    case volumeMute
    case subtitles
    case danmaku
    case fullscreen
    case exitFullscreen
    case pip
    case pin

    public var systemName: String {
        switch self {
        case .play: return "play.fill"
        case .pause: return "pause.fill"
        case .rewind: return "gobackward.10"
        case .fastForward: return "goforward.10"
        case .skipNext: return "forward.end.fill"
        case .skipPrevious: return "backward.end.fill"
        case .volumeHigh: return "speaker.wave.2.fill"
        case .volumeMute: return "speaker.slash.fill"
        case .subtitles: return "captions.bubble.fill"
        case .danmaku: return "text.bubble.fill"
        case .fullscreen: return "arrow.up.left.and.arrow.down.right"
        case .exitFullscreen: return "arrow.down.right.and.arrow.up.left"
        case .pip: return "pip.enter"
        case .pin: return "pin.fill"
        }
    }
}

public struct PlayerIconView: View {
    public let glyph: PlayerControlGlyph
    public var size: CGFloat
    public var color: Color

    public init(glyph: PlayerControlGlyph, size: CGFloat = 18, color: Color = .white) {
        self.glyph = glyph
        self.size = size
        self.color = color
    }

    public var body: some View {
        Image(systemName: glyph.systemName)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .symbolRenderingMode(.hierarchical)
    }
}
