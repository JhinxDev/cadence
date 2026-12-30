import SwiftUI

/// The tokens of DESIGN.md.
enum Theme {
    static let canvas = Color(hex: 0x0B0A10)
    static let surface = Color(hex: 0x15131D)
    static let surfaceRaised = Color(hex: 0x1F1C2A)
    static let stroke = Color.white.opacity(0.08)
    static let ink = Color(hex: 0xF5F3FA)
    static let inkSecondary = Color(hex: 0xB5B0C4)
    static let inkMuted = Color(hex: 0x918CA3)
    static let accent = Color(hex: 0x7C3AED)
    static let accentHover = Color(hex: 0x8B4DF5)
    static let accentInk = Color(hex: 0xB8A1FF)
    static let success = Color(hex: 0x4ADE9A)
    static let danger = Color(hex: 0xFF6B81)

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let row: CGFloat = 6
        static let card: CGFloat = 10
        static let large: CGFloat = 14
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Scales slightly while pressed.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Icon and title close together. A list gives the system's icon a wide column of its own, and three
/// buttons in a row then cut their words off.
private struct ActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            // The title says it all to VoiceOver.
            configuration.icon.accessibilityHidden(true)
            configuration.title
        }
    }
}

/// The main action of a screen (filled) or the one next to it (quiet).
struct ActionStyle: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(ActionLabelStyle())
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(filled ? Color.white : Theme.ink)
            // Three buttons have to fit side by side on the narrowest phone.
            .padding(.horizontal, Theme.Space.m)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                filled ? (configuration.isPressed ? Theme.accentHover : Theme.accent) : Theme.surfaceRaised,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card)
            )
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ActionStyle {
    static var primaryAction: ActionStyle { ActionStyle(filled: true) }
    static var secondaryAction: ActionStyle { ActionStyle() }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

extension View {
    /// The dark page behind a screen.
    func pageBackground() -> some View {
        background(Theme.canvas.ignoresSafeArea())
    }

    /// Liquid Glass on iOS 26, a material before that. Only for controls that float.
    @ViewBuilder
    func floatingSurface(_ shape: some Shape) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}
