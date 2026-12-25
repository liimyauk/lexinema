import AppKit
import SwiftUI

// MARK: - Native NSVisualEffectView wrapper

/// Real AppKit vibrancy backdrop wrapping `NSVisualEffectView`.
public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State
    public var isEmphasized: Bool
    public var isLight: Bool?

    public init(
        material: NSVisualEffectView.Material = .sidebar,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .followsWindowActiveState,
        isEmphasized: Bool = false,
        isLight: Bool? = nil
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
        self.isEmphasized = isEmphasized
        self.isLight = isLight
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = isEmphasized
        applyAppearance(to: view)
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != state { nsView.state = state }
        if nsView.isEmphasized != isEmphasized { nsView.isEmphasized = isEmphasized }
        applyAppearance(to: nsView)
    }

    private func applyAppearance(to view: NSVisualEffectView) {
        let targetName: NSAppearance.Name? = isLight.map { $0 ? .aqua : .darkAqua }
        if view.appearance?.name != targetName {
            view.appearance = targetName.flatMap { NSAppearance(named: $0) }
        }
    }
}

// MARK: - GlassSurface

/// Unified surface container honoring the active `InterfaceStyle`:
/// - `liquidGlass`: native `NSVisualEffectView` (`.hudWindow`/`.popover`/`.sidebar`)
///   + translucent tint + top specular highlight + 0.5pt hairline border + soft shadows.
/// - `frostedGlass`: native `NSVisualEffectView` (`.menu`/`.sidebar`) + matte tint + thin border + light shadow.
/// - `classic`: no `NSVisualEffectView`, solid color fill + crisp 1pt border + zero shadow.
public struct GlassSurface<Content: View>: View {
    public enum Role: Sendable {
        case panel
        case popover
        case sidebar
    }

    @Environment(\.lexTheme) private var theme

    private let role: Role
    private let cornerRadius: CGFloat?
    private let padding: EdgeInsets?
    private let fillColor: Color?
    private let borderColor: Color?
    private let showShadow: Bool
    private let darkOverlay: Bool
    private let showBorder: Bool
    private let content: Content

    public init(
        role: Role = .panel,
        cornerRadius: CGFloat? = nil,
        padding: EdgeInsets? = nil,
        color: Color? = nil,
        borderColor: Color? = nil,
        showShadow: Bool = true,
        darkOverlay: Bool = false,
        border: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.role = role
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.fillColor = color
        self.borderColor = borderColor
        self.showShadow = showShadow
        self.darkOverlay = darkOverlay
        self.showBorder = border
        self.content = content()
    }

    private var resolvedRadius: CGFloat {
        cornerRadius ?? theme.panelRadius
    }

    private var resolvedFill: Color {
        fillColor ?? (darkOverlay ? theme.playerOverlaySurface : theme.glassSurface)
    }

    private var resolvedBorder: Color {
        borderColor ?? (darkOverlay ? theme.playerOverlayBorder : theme.glassBorder)
    }

    private var resolvedSpecular: LinearGradient? {
        darkOverlay ? theme.playerSpecularGradient : theme.liquidSpecularGradient
    }

    private var resolvedMaterial: NSVisualEffectView.Material {
        if theme.isFrostedGlass {
            return role == .sidebar ? .sidebar : .menu
        }
        switch role {
        case .panel: return theme.isLight ? .popover : .hudWindow
        case .popover: return .popover
        case .sidebar: return theme.isLight ? .popover : .sidebar
        }
    }

    private var resolvedBlendingMode: NSVisualEffectView.BlendingMode {
        if darkOverlay || role == .panel || role == .popover {
            return .withinWindow
        }
        if role == .sidebar && theme.isLiquidGlass && theme.isLight {
            return .withinWindow
        }
        return .behindWindow
    }

    private var strokeWidth: CGFloat {
        theme.isClassic ? 1.0 : 0.5
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        let inner = content
            .padding(padding ?? EdgeInsets())
            .background {
                ZStack {
                    if !theme.isClassic {
                        VisualEffectBackground(
                            material: resolvedMaterial,
                            blendingMode: resolvedBlendingMode,
                            state: .followsWindowActiveState,
                            isLight: darkOverlay ? false : theme.isLight
                        )
                        .environment(\.colorScheme, darkOverlay ? .dark : theme.colorScheme)
                    }
                    resolvedFill
                    if let specular = resolvedSpecular {
                        specular
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                if showBorder {
                    shape.strokeBorder(resolvedBorder, lineWidth: strokeWidth)
                }
            }

        if showShadow && !theme.isClassic {
            inner.background {
                StaticGlassShadowLayer(
                    cornerRadius: resolvedRadius,
                    shadows: darkOverlay
                        ? [LexShadow(colorARGB: theme.isLiquidGlass ? 0x73000000 : 0x47000000, radius: theme.isLiquidGlass ? 18 : 10, x: 0, y: 6)]
                        : theme.glassShadows
                )
            }
        } else {
            inner
        }
    }
}

// MARK: - Pure SwiftUI Lightweight Glass Surface (Zero NSVisualEffectView)

/// Pure SwiftUI GPU-composited glass container with zero AppKit `NSVisualEffectView` overhead.
/// Use inside scrolling containers and floating bars where AppKit vibrancy views would cause
/// per-frame offscreen recomposites or view churn.
public struct SwiftUIGlassSurface<Content: View>: View {
    public enum MaterialWeight: Sendable {
        case ultraThin
        case regular
    }

    @Environment(\.lexTheme) private var theme

    private let cornerRadius: CGFloat?
    private let materialWeight: MaterialWeight
    private let padding: EdgeInsets?
    private let fillColor: Color?
    private let borderColor: Color?
    private let showShadow: Bool
    private let darkOverlay: Bool
    private let showBorder: Bool
    private let content: Content

    public init(
        cornerRadius: CGFloat? = nil,
        material: MaterialWeight = .ultraThin,
        padding: EdgeInsets? = nil,
        color: Color? = nil,
        borderColor: Color? = nil,
        showShadow: Bool = true,
        darkOverlay: Bool = false,
        border: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.materialWeight = material
        self.padding = padding
        self.fillColor = color
        self.borderColor = borderColor
        self.showShadow = showShadow
        self.darkOverlay = darkOverlay
        self.showBorder = border
        self.content = content()
    }

    private var resolvedRadius: CGFloat {
        cornerRadius ?? theme.pillRadius
    }

    private var resolvedFill: Color {
        fillColor ?? (darkOverlay ? theme.playerOverlaySurface : theme.glassSurface)
    }

    private var resolvedBorder: Color {
        borderColor ?? (darkOverlay ? theme.playerOverlayBorder : theme.glassBorder)
    }

    private var resolvedSpecular: LinearGradient? {
        darkOverlay ? theme.playerSpecularGradient : theme.liquidSpecularGradient
    }

    private var strokeWidth: CGFloat {
        theme.isClassic ? 1.0 : 0.5
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        let inner = content
            .padding(padding ?? EdgeInsets())
            .background {
                ZStack {
                    if !theme.isClassic {
                        Group {
                            switch materialWeight {
                            case .ultraThin:
                                shape.fill(.ultraThinMaterial)
                            case .regular:
                                shape.fill(.regularMaterial)
                            }
                        }
                        .environment(\.colorScheme, darkOverlay ? .dark : theme.colorScheme)
                    }
                    shape.fill(resolvedFill)
                    if let specular = resolvedSpecular {
                        shape.fill(specular)
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                if showBorder {
                    shape.strokeBorder(resolvedBorder, lineWidth: strokeWidth)
                }
            }

        if showShadow && !theme.isClassic {
            inner.background {
                StaticGlassShadowLayer(
                    cornerRadius: resolvedRadius,
                    shadows: darkOverlay
                        ? [LexShadow(colorARGB: theme.isLiquidGlass ? 0x73000000 : 0x47000000, radius: theme.isLiquidGlass ? 18 : 10, x: 0, y: 6)]
                        : theme.glassShadows
                )
            }
        } else {
            inner
        }
    }
}

/// Static shadow caster decoupled from foreground child subtrees.
/// Cuts out the interior rounded rect with an even-odd fill so shadows never
/// double-tint translucent glass or interfere with vibrancy blending.
private struct StaticGlassShadowLayer: View {
    let cornerRadius: CGFloat
    let shadows: [LexShadow]

    var body: some View {
        if !shadows.isEmpty {
            let maxExtent = shadows.map { $0.radius * 2.5 + max(abs($0.x), abs($0.y)) }.max() ?? 32
            let pad = max(48, maxExtent)
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shadowCaster(shape: shape)
                .padding(pad)
                .clipShape(
                    ShadowCutoutShape(cornerRadius: cornerRadius, inset: pad),
                    style: FillStyle(eoFill: true)
                )
                .padding(-pad)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func shadowCaster(shape: RoundedRectangle) -> some View {
        if shadows.count == 1 {
            let s = shadows[0]
            shape.fill(Color.black)
                .shadow(color: s.color, radius: s.radius, x: s.x, y: s.y)
        } else {
            let first = shadows[0]
            let second = shadows[1]
            shape.fill(Color.black)
                .shadow(color: first.color, radius: first.radius, x: first.x, y: first.y)
                .shadow(color: second.color, radius: second.radius, x: second.x, y: second.y)
        }
    }
}

private struct ShadowCutoutShape: Shape {
    let cornerRadius: CGFloat
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let innerRect = rect.insetBy(dx: inset, dy: inset)
        if innerRect.width > 0 && innerRect.height > 0 {
            let r = min(cornerRadius, min(innerRect.width, innerRect.height) / 2)
            path.addRoundedRect(
                in: innerRect,
                cornerSize: CGSize(width: r, height: r),
                style: .continuous
            )
        }
        return path
    }
}

// MARK: - AmbientStyleBackdrop

/// Uniform window background canvas ensuring seamless transitions between hero fade,
/// main content, library grids, detail sheets, and settings panes.
public struct AmbientStyleBackdrop<Content: View>: View {
    public let baseColor: Color
    private let content: Content

    public init(baseColor: Color, @ViewBuilder content: () -> Content) {
        self.baseColor = baseColor
        self.content = content()
    }

    public var body: some View {
        ZStack {
            baseColor.ignoresSafeArea()
            content
        }
    }
}
