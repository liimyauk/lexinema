import LexinemaCore
import SwiftUI

// MARK: - Color Hex Helper

public extension Color {
    /// Construct a `Color` from a 32-bit `0xAARRGGBB` integer (matching Dart's `Color(0xAARRGGBB)`).
    init(argb: UInt32) {
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// Construct a `Color` from a 24-bit `0xRRGGBB` integer and optional alpha.
    init(rgb: UInt32, alpha: Double = 1.0) {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Typography, Spacing & Motion Tokens (port of lib/theme/tokens.dart)

public enum LexType {
    public static let caption = Font.system(size: 11, weight: .medium)
    public static let footnote = Font.system(size: 12, weight: .regular)
    public static let body = Font.system(size: 13, weight: .regular)
    public static let headline = Font.system(size: 15, weight: .semibold)
    public static let title = Font.system(size: 20, weight: .bold)
    public static let display = Font.system(size: 30, weight: .bold)
    public static let serifHeadword = Font.custom("Georgia", size: 21).weight(.semibold)

    /// Monospaced digits modifier helper for timecodes, ratings, and counts.
    public static var tabularCaption: Font { caption.monospacedDigit() }
    public static var tabularFootnote: Font { footnote.monospacedDigit() }
    public static var tabularBody: Font { body.monospacedDigit() }
}

public enum LexSpace {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    public static let gutter: CGFloat = 28
}

public enum LexMotion {
    public static let fastDuration: TimeInterval = 0.12
    public static let baseDuration: TimeInterval = 0.20
    public static let slowDuration: TimeInterval = 0.36

    public static let fast = Animation.timingCurve(0.2, 0.8, 0.2, 1.0, duration: fastDuration)
    public static let base = Animation.timingCurve(0.2, 0.8, 0.2, 1.0, duration: baseDuration)
    public static let slow = Animation.timingCurve(0.2, 0.8, 0.2, 1.0, duration: slowDuration)
    public static let exit = Animation.timingCurve(0.4, 0.0, 1.0, 1.0, duration: fastDuration)
    public static let spring = Animation.spring(response: 0.28, dampingFraction: 0.84)
}

// MARK: - Shadow descriptor

public struct LexShadow: Sendable, Equatable {
    public let colorARGB: UInt32
    public let radius: CGFloat
    public let x: CGFloat
    public let y: CGFloat

    public init(colorARGB: UInt32, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
        self.colorARGB = colorARGB
        self.radius = radius
        self.x = x
        self.y = y
    }

    public var color: Color { Color(argb: colorARGB) }
}

// MARK: - Semantic 24-Slot Palette (port of lib/theme/lexinema_colors.dart)

public struct LexinemaPalette: Sendable, Equatable {
    public let backgroundHex: UInt32
    public let sidebarHex: UInt32
    public let selectedHex: UInt32
    public let selectedForegroundHex: UInt32
    public let tabSelectedHex: UInt32
    public let tabContainerHex: UInt32
    public let tabUnselectedTextHex: UInt32
    public let cardHex: UInt32
    public let cardHoverHex: UInt32
    public let textPrimaryHex: UInt32
    public let textSecondaryHex: UInt32
    public let textTertiaryHex: UInt32
    public let dividerHex: UInt32
    public let sidebarTextHex: UInt32
    public let settingsNavHex: UInt32
    public let settingsSeparatorHex: UInt32
    public let settingsCardHex: UInt32
    public let settingsRowTitleHex: UInt32
    public let settingsRowHintHex: UInt32
    public let settingsSegmentHex: UInt32
    public let settingsSegmentBorderHex: UInt32
    public let settingsBackgroundHex: UInt32
    public let settingsNavTextHex: UInt32
    public let settingsNavSelectedTextHex: UInt32

    public var background: Color { Color(argb: backgroundHex) }
    public var sidebar: Color { Color(argb: sidebarHex) }
    public var selected: Color { Color(argb: selectedHex) }
    public var selectedForeground: Color { Color(argb: selectedForegroundHex) }
    public var tabSelected: Color { Color(argb: tabSelectedHex) }
    public var tabContainer: Color { Color(argb: tabContainerHex) }
    public var tabUnselectedText: Color { Color(argb: tabUnselectedTextHex) }
    public var card: Color { Color(argb: cardHex) }
    public var cardHover: Color { Color(argb: cardHoverHex) }
    public var textPrimary: Color { Color(argb: textPrimaryHex) }
    public var textSecondary: Color { Color(argb: textSecondaryHex) }
    public var textTertiary: Color { Color(argb: textTertiaryHex) }
    public var divider: Color { Color(argb: dividerHex) }
    public var sidebarText: Color { Color(argb: sidebarTextHex) }
    public var settingsNav: Color { Color(argb: settingsNavHex) }
    public var settingsSeparator: Color { Color(argb: settingsSeparatorHex) }
    public var settingsCard: Color { Color(argb: settingsCardHex) }
    public var settingsRowTitle: Color { Color(argb: settingsRowTitleHex) }
    public var settingsRowHint: Color { Color(argb: settingsRowHintHex) }
    public var settingsSegment: Color { Color(argb: settingsSegmentHex) }
    public var settingsSegmentBorder: Color { Color(argb: settingsSegmentBorderHex) }
    public var settingsBackground: Color { Color(argb: settingsBackgroundHex) }
    public var settingsNavText: Color { Color(argb: settingsNavTextHex) }
    public var settingsNavSelectedText: Color { Color(argb: settingsNavSelectedTextHex) }

    /// 4-layer cool-neutral dark palette (`#121215` / `#1A1A1F` / `#222228` / `#2C2C33`).
    public static let dark = LexinemaPalette(
        backgroundHex: 0xFF121215,
        sidebarHex: 0xFF1A1A1F,
        selectedHex: 0xFF2C2C33,
        selectedForegroundHex: 0xEBFFFFFF,
        tabSelectedHex: 0xFF2C2C33,
        tabContainerHex: 0xFF1A1A1F,
        tabUnselectedTextHex: 0x99FFFFFF,
        cardHex: 0xFF222228,
        cardHoverHex: 0xFF2C2C33,
        textPrimaryHex: 0xEBFFFFFF,
        textSecondaryHex: 0x99FFFFFF,
        textTertiaryHex: 0x61FFFFFF,
        dividerHex: 0x14FFFFFF,
        sidebarTextHex: 0x99FFFFFF,
        settingsNavHex: 0xFF1A1A1F,
        settingsSeparatorHex: 0xFF2E2E36,
        settingsCardHex: 0xFF222228,
        settingsRowTitleHex: 0xEBFFFFFF,
        settingsRowHintHex: 0x99FFFFFF,
        settingsSegmentHex: 0xFF2C2C33,
        settingsSegmentBorderHex: 0x00000000,
        settingsBackgroundHex: 0xFF121215,
        settingsNavTextHex: 0x99FFFFFF,
        settingsNavSelectedTextHex: 0xEBFFFFFF
    )

    /// 4-layer light palette (`#FFFFFF` / `#F5F6F8` / `#EEEFF2` / `#E4E6EB`).
    public static let light = LexinemaPalette(
        backgroundHex: 0xFFFFFFFF,
        sidebarHex: 0xFFF5F6F8,
        selectedHex: 0xFFE2ECFC,
        selectedForegroundHex: 0xFF1A5CD3,
        tabSelectedHex: 0xFFE4E6EB,
        tabContainerHex: 0xFFF5F6F8,
        tabUnselectedTextHex: 0x991D1D1F,
        cardHex: 0xFFEEEFF2,
        cardHoverHex: 0xFFE4E6EB,
        textPrimaryHex: 0xEB1D1D1F,
        textSecondaryHex: 0x991D1D1F,
        textTertiaryHex: 0x611D1D1F,
        dividerHex: 0xFFE5E5E7,
        sidebarTextHex: 0xFF465368,
        settingsNavHex: 0xFFF5F6F8,
        settingsSeparatorHex: 0xFFE1E1E3,
        settingsCardHex: 0xFFFFFFFF,
        settingsRowTitleHex: 0xEB1D1D1F,
        settingsRowHintHex: 0x991D1D1F,
        settingsSegmentHex: 0xFFFFFFFF,
        settingsSegmentBorderHex: 0xFFD7D8DA,
        settingsBackgroundHex: 0xFFF5F6F8,
        settingsNavTextHex: 0x991D1D1F,
        settingsNavSelectedTextHex: 0xEB1D1D1F
    )

    public static func of(isLight: Bool) -> LexinemaPalette {
        isLight ? .light : .dark
    }
}

// MARK: - LexTheme (Environment-Injectable Theme)

public struct LexTheme: Sendable, Equatable {
    public let isLight: Bool
    public let accentColor: AccentColor
    public let interfaceStyle: InterfaceStyle
    public let palette: LexinemaPalette

    public init(
        themeMode: AppThemeMode = .dark,
        systemColorScheme: ColorScheme = .dark,
        accentColor: AccentColor = .blue,
        interfaceStyle: InterfaceStyle = .liquidGlass
    ) {
        let resolvedLight: Bool
        switch themeMode {
        case .light: resolvedLight = true
        case .dark: resolvedLight = false
        case .system: resolvedLight = (systemColorScheme == .light)
        }
        self.isLight = resolvedLight
        self.accentColor = accentColor
        self.interfaceStyle = interfaceStyle
        self.palette = LexinemaPalette.of(isLight: resolvedLight)
    }

    public init(
        isLight: Bool,
        accentColor: AccentColor = .blue,
        interfaceStyle: InterfaceStyle = .liquidGlass
    ) {
        self.isLight = isLight
        self.accentColor = accentColor
        self.interfaceStyle = interfaceStyle
        self.palette = LexinemaPalette.of(isLight: isLight)
    }

    public static let defaultDark = LexTheme(isLight: false)
    public static let defaultLight = LexTheme(isLight: true)

    public var colorScheme: ColorScheme { isLight ? .light : .dark }
    public var accent: Color { Color(argb: accentColor.argb) }

    public var isLiquidGlass: Bool { interfaceStyle == .liquidGlass }
    public var isFrostedGlass: Bool { interfaceStyle == .frostedGlass }
    public var isClassic: Bool { interfaceStyle == .classic }

    // MARK: - Radii & Blur Metrics

    public var glassBlurSigma: Double {
        switch interfaceStyle {
        case .liquidGlass: return 24.0
        case .frostedGlass: return 14.0
        case .classic: return 0.0
        }
    }

    public var panelRadius: CGFloat {
        switch interfaceStyle {
        case .liquidGlass: return 18
        case .frostedGlass: return 13
        case .classic: return 8
        }
    }

    public var pillRadius: CGFloat {
        switch interfaceStyle {
        case .liquidGlass: return 22
        case .frostedGlass: return 13
        case .classic: return 8
        }
    }

    public var controlRadius: CGFloat {
        switch interfaceStyle {
        case .liquidGlass: return 12
        case .frostedGlass: return 9
        case .classic: return 6
        }
    }

    public var cardRadius: CGFloat {
        switch interfaceStyle {
        case .liquidGlass: return 14
        case .frostedGlass: return 11
        case .classic: return 7
        }
    }

    public var cardBorderWidth: CGFloat {
        isClassic ? 1.0 : 0.5
    }

    // MARK: - Glass & Surface Colors

    public var glassSurface: Color {
        switch interfaceStyle {
        case .classic:
            return isLight ? Color(argb: 0xF8F5F6F8) : Color(argb: 0xF5222228)
        case .frostedGlass:
            return isLight ? Color.white.opacity(0.74) : Color(rgb: 0x222228, alpha: 0.74)
        case .liquidGlass:
            return isLight ? Color.white.opacity(0.90) : Color(rgb: 0x1A1A1F, alpha: 0.54)
        }
    }

    public var glassBorder: Color {
        switch interfaceStyle {
        case .classic:
            return isLight ? Color(rgb: 0xDCDCE0) : Color(rgb: 0x3A3A3E)
        case .frostedGlass:
            return isLight ? Color(rgb: 0x0F172A, alpha: 0.08) : Color.white.opacity(0.08)
        case .liquidGlass:
            return isLight ? Color.black.opacity(0.055) : Color.white.opacity(0.11)
        }
    }

    public var liquidSpecularGradient: LinearGradient? {
        guard isLiquidGlass else { return nil }
        return LinearGradient(
            stops: isLight
                ? [
                    .init(color: .white.opacity(0.55), location: 0.0),
                    .init(color: .white.opacity(0.14), location: 0.28),
                    .init(color: .clear, location: 1.0),
                ]
                : [
                    .init(color: .white.opacity(0.09), location: 0.0),
                    .init(color: .white.opacity(0.02), location: 0.28),
                    .init(color: .white.opacity(0.0), location: 1.0),
                ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    public var glassShadows: [LexShadow] {
        switch interfaceStyle {
        case .classic:
            return []
        case .frostedGlass:
            return [
                LexShadow(
                    colorARGB: isLight ? 0x0C000000 : 0x2E000000,
                    radius: 14,
                    x: 0,
                    y: 4
                ),
            ]
        case .liquidGlass:
            if isLight {
                return [
                    LexShadow(
                        colorARGB: 0x08000000,
                        radius: 12,
                        x: 0,
                        y: 3
                    ),
                ]
            }
            return [
                LexShadow(
                    colorARGB: 0x4D000000,
                    radius: 24,
                    x: 0,
                    y: 10
                ),
                LexShadow(
                    colorARGB: (accentColor.argb & 0x00FFFFFF) | 0x10000000,
                    radius: 16,
                    x: 0,
                    y: 2
                ),
            ]
        }
    }

    public var styledSidebarSurface: Color {
        switch interfaceStyle {
        case .classic: return palette.sidebar
        case .frostedGlass:
            return isLight ? Color(rgb: 0xF5F6F8, alpha: 0.86) : Color(rgb: 0x1A1A1F, alpha: 0.84)
        case .liquidGlass:
            return isLight ? Color.white.opacity(0.94) : Color(rgb: 0x1A1A1F, alpha: 0.72)
        }
    }

    public var styledSidebarSelected: Color {
        switch interfaceStyle {
        case .classic: return palette.selected
        case .frostedGlass:
            return isLight ? accent.opacity(0.13) : Color.white.opacity(0.13)
        case .liquidGlass:
            return isLight ? accent.opacity(0.17) : Color.white.opacity(0.18)
        }
    }

    public var styledSettingsCard: Color {
        switch interfaceStyle {
        case .classic: return palette.settingsCard
        case .frostedGlass:
            return isLight ? Color.white.opacity(0.78) : Color(rgb: 0x222228, alpha: 0.76)
        case .liquidGlass:
            return isLight ? Color.white.opacity(0.94) : Color(rgb: 0x222228, alpha: 0.56)
        }
    }

    public var styledSettingsSegment: Color {
        switch interfaceStyle {
        case .classic: return palette.settingsSegment
        case .frostedGlass:
            return isLight ? Color.black.opacity(0.05) : Color.white.opacity(0.07)
        case .liquidGlass:
            return isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.09)
        }
    }

    public func cardBorderColor(hovered: Bool) -> Color {
        if !hovered { return isClassic ? palette.divider : glassBorder }
        return isLight ? Color(rgb: 0x0F172A, alpha: 0.16) : Color.white.opacity(0.20)
    }

    public func cardHoverShadows(hovered: Bool) -> [LexShadow] {
        guard hovered && !isClassic else { return [] }
        return [
            LexShadow(
                colorARGB: isLight ? 0x1F000000 : 0x59000000,
                radius: isLight ? 16 : 20,
                x: 0,
                y: isLight ? 8 : 10
            ),
        ]
    }

    // MARK: - Player dark overlay (always dark regardless of light/dark theme)

    public var playerOverlaySurface: Color {
        switch interfaceStyle {
        case .classic: return Color(argb: 0xF01A1A1F)
        case .frostedGlass: return Color(argb: 0xBA1A1A1F)
        case .liquidGlass: return Color(argb: 0x94121215)
        }
    }

    public var playerOverlayBorder: Color {
        switch interfaceStyle {
        case .classic: return Color(rgb: 0x3A3A3E)
        case .frostedGlass: return Color.white.opacity(0.09)
        case .liquidGlass: return Color.white.opacity(0.13)
        }
    }

    public var playerSpecularGradient: LinearGradient? {
        guard isLiquidGlass else { return nil }
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(0.10), location: 0.0),
                .init(color: .white.opacity(0.02), location: 0.30),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - Fixed Semantic & Learning Colors

    public static let success = Color(argb: 0xFF30D158)
    public static let warning = Color(argb: 0xFFFF9F0A)
    public static let danger = Color(argb: 0xFFFF453A)
    public static let marker = Color(argb: 0xFFFFD60A)

    // MARK: - Fixed Player Overlay Constants

    public static let overlayCard = Color(argb: 0xFF222228)
    public static let overlaySidebar = Color(argb: 0xFF1A1A1F)
    public static let overlaySelected = Color(argb: 0xFF2C2C33)
    public static let overlayTextPrimary = Color(argb: 0xEBFFFFFF)
    public static let overlayTextSecondary = Color(argb: 0x99FFFFFF)
    public static let overlayTextTertiary = Color(argb: 0x61FFFFFF)
    public static let overlayDivider = Color(argb: 0x14FFFFFF)
    public static let overlayTrackOff = Color(argb: 0xFF3A3A44)
    public static let overlayThumbOff = Color(argb: 0xFF9494A0)
    public static let overlayAccent = Color(argb: 0xFF0A84FF)
    public static let overlayChip = Color(argb: 0xFF32323B)
}

// MARK: - SwiftUI Environment Key

private struct LexThemeKey: EnvironmentKey {
    static let defaultValue: LexTheme = .defaultDark
}

public extension EnvironmentValues {
    var lexTheme: LexTheme {
        get { self[LexThemeKey.self] }
        set { self[LexThemeKey.self] = newValue }
    }
}
