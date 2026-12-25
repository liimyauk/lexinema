import SwiftUI

/// macOS-proportioned capsule toggle switch matching the original app's
/// pixel-measured geometry (`34×20pt` track, `16pt` thumb, `2pt` inset, `180ms` ease-out).
public struct LexinemaSwitch: View {
    nonisolated public static let trackWidth: CGFloat = 34
    nonisolated public static let trackHeight: CGFloat = 20
    nonisolated public static let thumbDiameter: CGFloat = 16
    nonisolated public static let inset: CGFloat = 2

    public static let darkTrackOff = Color(argb: 0xFF3F3F42)
    public static let darkThumbOff = Color(argb: 0xFF929294)
    public static let lightTrackOff = Color(argb: 0xFFE9E9EB)

    @Environment(\.lexTheme) private var theme

    @Binding public var isOn: Bool
    public var isEnabled: Bool
    public var activeColor: Color?
    public var overlay: Bool

    public init(
        isOn: Binding<Bool>,
        isEnabled: Bool = true,
        activeColor: Color? = nil,
        overlay: Bool = false
    ) {
        self._isOn = isOn
        self.isEnabled = isEnabled
        self.activeColor = activeColor
        self.overlay = overlay
    }

    private var resolvedActive: Color {
        activeColor ?? (overlay ? LexTheme.overlayAccent : theme.accent)
    }

    private var useLightOffStyle: Bool {
        !overlay && theme.isLight
    }

    public var body: some View {
        Button {
            guard isEnabled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? resolvedActive : (useLightOffStyle ? Self.lightTrackOff : Self.darkTrackOff))
                    .frame(width: Self.trackWidth, height: Self.trackHeight)
                Circle()
                    .fill(isOn ? Color.white : (useLightOffStyle ? Color.white : Self.darkThumbOff))
                    .frame(width: Self.thumbDiameter, height: Self.thumbDiameter)
                    .padding(Self.inset)
            }
            .opacity(isEnabled ? 1.0 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
