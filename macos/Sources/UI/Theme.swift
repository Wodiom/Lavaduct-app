import SwiftUI

/// Design tokens and the shared surfaces, buttons and fields (see DESIGN.md).
/// Neutral chrome that follows the system's light or dark appearance, with the
/// lava arch icon's ember as the one brand accent.
enum Theme {

    // MARK: - Colors

    /// Every surface and text token is an adaptive light/dark pair; the accent
    /// is the icon's ember in both, deep in light and bright in dark.
    enum Colors {
        // Brand accent: the arch icon's lava. Symbols, selection, the primary
        // action and focus, nothing else.
        static let primary        = Color(light: 0xC73C1A, dark: 0xEF7A3B)
        static let primaryPressed = Color(light: 0x942A10, dark: 0xCD6731)
        static let onPrimary      = Color(light: 0xFFFFFF, dark: 0x1F0A05)   // text on the ember pill

        // Surface ladder (canvas → surface → elevated → card).
        static let canvas          = Color(light: 0xF5F5F7, dark: 0x1A1A1C)
        static let surface         = Color(light: 0xFFFFFF, dark: 0x222225)
        static let surfaceElevated = Color(light: 0xF0F0F2, dark: 0x2A2A2E)
        static let surfaceCard     = Color(light: 0xEAEAEC, dark: 0x323237)

        // Hairlines: neutral separators, visible in both themes.
        static let hairline       = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.10)
        static let hairlineSoft   = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.05)
        static let hairlineStrong = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.18)

        // Text: hierarchy by value, not hue.
        static let ink      = Color(light: 0x1D1D1F, dark: 0xF5F5F7)   // headlines
        static let body     = Color(light: 0x3A3A3C, dark: 0xD4D4D8)   // paragraph
        static let mute     = Color(light: 0x6E6E73, dark: 0x98989F)   // metadata
        static let ash      = Color(light: 0x9A9AA0, dark: 0x68686E)   // disabled
        static let stone    = Color(light: 0xBFBFC4, dark: 0x49494E)   // least-emphasis

        // Status. Green is success and progress only.
        static let accentRed    = Color(light: 0xE5484D, dark: 0xFF6369)
        static let accentGreen  = Color(light: 0x1A9D5A, dark: 0x30D158)
        static let accentYellow = Color(light: 0xD4A017, dark: 0xFFC53D)

        // Brand wash behind the icon glow: the arch's glowing crown into deep lava.
        static let washStart = Color(light: 0xF17B3C, dark: 0xF17B3C)
        static let washEnd   = Color(light: 0xC73C1A, dark: 0xBA3718)
    }

    // MARK: - Radius

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 10
        static let xl: CGFloat = 16
        static let full: CGFloat = 9999
    }

    // MARK: - Spacing

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let section: CGFloat = 96
    }

    // MARK: - Typography

    /// SF Pro at the DESIGN.md scale. Tracking lives in `.tracked()` and
    /// `.heading()` below.
    enum Font {
        static func displayXL() -> SwiftUI.Font { .system(size: 40, weight: .bold) }
        static func displayLG() -> SwiftUI.Font { .system(size: 30, weight: .semibold) }
        static func headingXL() -> SwiftUI.Font { .system(size: 22, weight: .semibold) }
        static func headingMD() -> SwiftUI.Font { .system(size: 18, weight: .semibold) }
        static func headingSM() -> SwiftUI.Font { .system(size: 16, weight: .medium) }
        static func bodyLG()    -> SwiftUI.Font { .system(size: 16, weight: .regular) }
        static func body()      -> SwiftUI.Font { .system(size: 14, weight: .regular) }
        static func bodyStrong()-> SwiftUI.Font { .system(size: 14, weight: .medium) }
        static func caption()   -> SwiftUI.Font { .system(size: 12, weight: .regular) }
        static func button()    -> SwiftUI.Font { .system(size: 13, weight: .medium) }
        static func mono()      -> SwiftUI.Font { .system(size: 12, weight: .regular, design: .monospaced) }
    }
}

// MARK: - Type tracking

extension Text {
    /// Metadata and helper text, tracked open so 12pt reads as intentional.
    func tracked() -> Text { self.tracking(0.3) }
    /// Headings: a hair of positive tracking.
    func heading() -> Text { self.tracking(0.2) }
}

// MARK: - Hex + adaptive helpers

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue:  Double(hex & 0xFF) / 255,
            opacity: alpha)
    }

    /// Resolves to `light` in light mode and `dark` in dark mode, following
    /// the system the way AppKit's semantic colors do.
    init(light: UInt, dark: UInt, alpha: Double = 1) {
        let l = NSColor(Color(hex: light, alpha: alpha))
        let d = NSColor(Color(hex: dark, alpha: alpha))
        self = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
        })
    }
}

// MARK: - Liquid Glass
//
// Apple's Liquid Glass (`.glassEffect`, macOS 26) where available, and a tuned
// `.ultraThinMaterial` glass on macOS 13–15.

extension View {
    /// Liquid Glass clipped to a rounded rect. `tint` lightly colors the glass;
    /// `interactive` turns on the press/hover lensing of the native API.
    @ViewBuilder
    func liquidGlass(radius: CGFloat = Theme.Radius.lg, tint: Color? = nil, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(Self.buildGlass(tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.fill((tint ?? Theme.Colors.surfaceCard).opacity(0.45)))
                .overlay(                       // top edge highlight, standing in for refraction
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.06), .clear],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1))
        }
    }

    @available(macOS 26.0, *)
    private static func buildGlass(tint: Color?, interactive: Bool) -> Glass {
        var glass: Glass = .regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }

    /// A soft glow disc behind a square tile: the icon motif.
    func glowRing(_ color: Color, diameter: CGFloat, opacity: Double = 0.20) -> some View {
        background(Circle().fill(color.opacity(opacity)).frame(width: diameter, height: diameter).blur(radius: 14))
    }
}

/// Fuses nearby glass shapes on the native API; a passthrough before macOS 26.
struct LiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat = Theme.Space.sm
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

// MARK: - Brand

/// The top-of-window identity anchor: the wordmark and an optional subtitle.
struct BrandLockup: View {
    var subtitle: String? = nil
    var body: some View {
        VStack(spacing: Theme.Space.xxs) {
            Text("Lavaduct")
                .heading()
                .font(Theme.Font.headingMD())
                .foregroundStyle(Theme.Colors.ink)
            if let subtitle {
                Text(subtitle)
                    .tracked()
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.mute)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

/// The empty drop card's focal point: a glass tile with the puzzle piece in
/// the accent. Brightens when a file is dragged over.
struct DropGlyph: View {
    var active: Bool = false
    var body: some View {
        ZStack {
            Color.clear.liquidGlass(radius: Theme.Radius.lg)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .strokeBorder(active ? Theme.Colors.primary : Theme.Colors.hairline, lineWidth: active ? 1.5 : 1))
            // The symbol is a body with a knob on its right; nudged so the body
            // sits centered and the knob overhangs.
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(Theme.Colors.primary)
                .symbolRenderingMode(.hierarchical)
                .opacity(active ? 1 : 0.92)
                .offset(x: 3)
        }
        .frame(width: 64, height: 64)
    }
}

/// The flat, neutral canvas behind every window.
struct AmbientBackground: View {
    var body: some View {
        Theme.Colors.canvas.ignoresSafeArea()
    }
}

// MARK: - Surfaces

/// A hairline-bordered card on the surface ladder. Depth comes from the
/// surface step, never a drop shadow; `glass` floats it on Liquid Glass.
struct RaycastCard<Content: View>: View {
    var surface: Color = Theme.Colors.surface
    var radius: CGFloat = Theme.Radius.lg
    var padding: CGFloat = Theme.Space.xl
    var border: Color = Theme.Colors.hairline
    var glass: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content()
            .padding(padding)
            .background {
                if glass {
                    Color.clear.liquidGlass(radius: radius)
                } else {
                    shape.fill(surface)
                }
            }
            .overlay(shape.strokeBorder(border, lineWidth: 1))
    }
}

// MARK: - Button styles

/// The one primary action per screen: an ember-tinted interactive glass pill.
/// Disabled, it turns gray rather than a faded ember.
struct RaycastPrimaryButtonStyle: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = destructive ? Theme.Colors.accentRed : Theme.Colors.primary
        return configuration.label
            .font(Theme.Font.button())
            .foregroundStyle(isEnabled ? (destructive ? Color.white : Theme.Colors.onPrimary) : Theme.Colors.ash)
            .padding(.horizontal, Theme.Space.lg)
            .frame(height: 36)
            .background {
                let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                if !isEnabled {
                    shape.fill(Theme.Colors.hairline)
                } else if #available(macOS 26.0, *) {
                    Color.clear.liquidGlass(radius: Theme.Radius.md, tint: fill, interactive: true)
                } else {
                    shape.fill(configuration.isPressed && !destructive ? Theme.Colors.primaryPressed : fill)
                        .opacity(configuration.isPressed && destructive ? 0.85 : 1)
                }
            }
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

/// Mid-emphasis: clear interactive glass with a hairline edge.
struct RaycastTertiaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.button())
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, Theme.Space.lg)
            .frame(height: 36)
            .background(Color.clear.liquidGlass(radius: Theme.Radius.md, interactive: true))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 1))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

/// Lowest emphasis: text only.
struct RaycastGhostButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.button())
            .foregroundStyle(Theme.Colors.body)
            .padding(.horizontal, Theme.Space.md)
            .frame(height: 32)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : (isEnabled ? 1 : 0.4))
    }
}

extension ButtonStyle where Self == RaycastPrimaryButtonStyle {
    static var raycastPrimary: RaycastPrimaryButtonStyle { .init() }
    static var raycastDestructive: RaycastPrimaryButtonStyle { .init(destructive: true) }
}
extension ButtonStyle where Self == RaycastTertiaryButtonStyle {
    static var raycastTertiary: RaycastTertiaryButtonStyle { .init() }
}
extension ButtonStyle where Self == RaycastGhostButtonStyle {
    static var raycastGhost: RaycastGhostButtonStyle { .init() }
}

// MARK: - Glass form controls

/// A Liquid Glass text field: clear glass, ink text, hairline edge (red when
/// the last try failed).
struct GlassTextFieldStyle: TextFieldStyle {
    var invalid = false

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(Theme.Font.body())
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, Theme.Space.md)
            .frame(height: 32)
            .background(Color.clear.liquidGlass(radius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(invalid ? Theme.Colors.accentRed : Theme.Colors.hairline, lineWidth: 1))
    }
}

extension TextFieldStyle where Self == GlassTextFieldStyle {
    static var glass: GlassTextFieldStyle { .init() }
    static func glass(invalid: Bool) -> GlassTextFieldStyle { .init(invalid: invalid) }
}

/// A switch with a green on-track and a white knob.
struct GlassToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
                .font(Theme.Font.body())
                .foregroundStyle(Theme.Colors.body)
            Spacer(minLength: Theme.Space.md)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? AnyShapeStyle(Theme.Colors.accentGreen.opacity(0.9)) : AnyShapeStyle(.clear))
                    .background(configuration.isOn ? nil : Color.clear.liquidGlass(radius: Theme.Radius.full))
                    .overlay(Capsule().strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 1))
                    .frame(width: 40, height: 24)
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(configuration.isOn ? Color.clear : Theme.Colors.hairlineStrong, lineWidth: 1))
                    .frame(width: 18, height: 18)
                    .padding(3)
                    .shadow(color: Theme.Colors.ink.opacity(0.18), radius: 2, y: 1)
            }
            .frame(width: 40, height: 24)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
            .onTapGesture {
                guard isEnabled else { return }
                withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) { configuration.isOn.toggle() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

extension ToggleStyle where Self == GlassToggleStyle {
    static var glass: GlassToggleStyle { .init() }
}
