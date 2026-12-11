import AppKit
import SwiftUI

/// The 60pt glass tile with the extension's icon, or the puzzle piece without one.
struct ExtensionTile: View {
    var image: NSImage?
    var glow = false

    var body: some View {
        ZStack {
            Color.clear
                .liquidGlass(radius: Theme.Radius.xl)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 1))
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(8)
            } else {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.Colors.primary)
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .frame(width: 60, height: 60)
        .background {
            if glow { Circle().fill(Theme.Colors.primary.opacity(0.20)).frame(width: 80, height: 80).blur(radius: 14) }
        }
        .accessibilityHidden(true)
    }
}

/// A small glass tile with the extension's icon, or the name's first letter without one.
struct MonogramTile: View {
    let name: String
    var icon: Data?
    var size: CGFloat = 26

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
        Group {
            if let icon, let image = NSImage(data: icon) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(3)
            } else {
                Text(name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?")
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.body)
            }
        }
        .frame(width: size, height: size)
        .background(Color.clear.liquidGlass(radius: Theme.Radius.xs))
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// The small state light on a value row.
struct StateDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// An 18pt leading mark, the value, and an optional trailing control.
struct ValueRow<Lead: View, Value: View, Trailing: View>: View {
    @ViewBuilder var lead: () -> Lead
    @ViewBuilder var value: () -> Value
    @ViewBuilder var trailing: () -> Trailing

    init(@ViewBuilder lead: @escaping () -> Lead,
         @ViewBuilder value: @escaping () -> Value,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.lead = lead
        self.value = value
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            lead().frame(width: 18)
            value().font(Theme.Font.body()).foregroundStyle(Theme.Colors.ink)
            Spacer(minLength: Theme.Space.sm)
            trailing()
        }
        .frame(minHeight: 28)
    }
}

/// An SF Symbol in the accent, sized for a value row's lead.
struct RowSymbol: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12))
            .foregroundStyle(Theme.Colors.primary)
            .accessibilityHidden(true)
    }
}

/// A small capsule tag: white text on a solid fill. Green for success only.
struct StatusBadge: View {
    let text: String
    var color: Color = Theme.Colors.accentGreen
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(Theme.Font.caption())
        .foregroundStyle(.white)
        .padding(.horizontal, systemImage == nil ? 6 : Theme.Space.sm)
        .padding(.vertical, systemImage == nil ? 2 : 3)
        .background(Capsule().fill(color))
        .fixedSize()
    }
}

/// A glass card with a symbol and title header. A page's only card goes
/// without a title: the page title already says it.
struct SettingsSection<Content: View>: View {
    var title: String? = nil
    var symbol: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        RaycastCard(glass: true) {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                if let title {
                    HStack(spacing: Theme.Space.sm) {
                        if let symbol {
                            Image(systemName: symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.Colors.primary)
                                .frame(width: 18)
                        }
                        Text(title)
                            .font(Theme.Font.headingSM())
                            .foregroundStyle(Theme.Colors.ink)
                        Spacer()
                    }
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A hairline between rows of a card.
struct Hairline: View {
    var body: some View {
        Divider().overlay(Theme.Colors.hairlineSoft)
    }
}

/// Error text in red.
struct ErrorText: View {
    let text: String
    var body: some View {
        Text(text)
            .tracked()
            .font(Theme.Font.caption())
            .foregroundStyle(Theme.Colors.accentRed)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A browser's own app icon, taken from the copy installed on this Mac so
/// Lavaduct never ships another company's logo; a globe when it isn't there.
struct BrowserGlyph: View {
    enum Kind { case firefox, safari }

    let kind: Kind
    var size: CGFloat = 12

    var body: some View {
        Image(nsImage: Self.icon(kind))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityLabel(kind == .firefox ? "Firefox" : "Safari")
    }

    private static let bundleIds: [Kind: [String]] = [
        .firefox: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"],
        .safari: ["com.apple.Safari"],
    ]

    @MainActor private static var found: [Kind: NSImage] = [:]

    @MainActor static func icon(_ kind: Kind) -> NSImage {
        if let icon = found[kind] { return icon }
        let app = bundleIds[kind, default: []].lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        guard let app else {
            // Not cached, so a browser installed later shows up next time.
            return NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        found[kind] = icon
        return icon
    }
}

extension Notification.Name {
    /// The Debug UI tour asking a view for a state only it can reach.
    static let tourCue = Notification.Name("com.wodiom.lavaduct.tourCue")
}

extension View {
    /// Runs `perform` when the Debug UI tour sends `name`. Nothing in a release build.
    @ViewBuilder
    func onTourCue(_ name: String, perform: @escaping () -> Void) -> some View {
        #if DEBUG
        onReceive(NotificationCenter.default.publisher(for: .tourCue).filter { $0.object as? String == name }) { _ in
            perform()
        }
        #else
        self
        #endif
    }
}
