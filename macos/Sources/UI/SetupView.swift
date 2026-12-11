import AppKit
import Combine
import SwiftUI

/// The first-launch setup screen, Viaduct's: every step as a row in one glass
/// card, the current one open with its explanation, and the step's fix as the
/// one full-width primary underneath. Past the last step it becomes the
/// welcome screen. It takes the whole main window, so there's no way out but
/// through it, and Full Disk Access has no Later.
struct SetupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var flow: SetupFlow

    /// The step on screen and whether it's done, as last seen. A step that
    /// turns done while it's open moves setup on; picking a row that's
    /// already done doesn't.
    @State private var seen = Seen(step: .firefox, done: false)
    @StateObject private var keyEntry = KeyEntry()
    @FocusState private var keyFocused: Bool
    /// The grant lands in System Settings with Lavaduct still behind it, so
    /// the open disk access step looks again every couple of seconds.
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private var buttonOn: Bool { flow.button?.state == .on }
    private var current: Seen { Seen(step: flow.step, done: flow.isDone(flow.step)) }

    var body: some View {
        ZStack {
            AmbientBackground()
            Group {
                if flow.showingWelcome {
                    SetupWelcome(storeButtonOn: buttonOn) { flow.finish() }
                        .transition(.opacity)
                } else {
                    checklist
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: 440)
            .padding(Theme.Space.xl)
        }
        .frame(minWidth: 540, minHeight: 600)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: flow.step)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: current.done)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: flow.showingWelcome)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: flow.preparing)
        // Every fix happens in another app (System Settings, Firefox), so
        // coming back is when to look again.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            flow.refresh()
        }
        .onReceive(poll) { _ in
            if flow.step == .diskAccess, !flow.showingWelcome, !flow.isDone(.diskAccess) { model.recheckDiskAccess() }
        }
        .onAppear { seen = current }
        .onChange(of: current) { now in
            if now.done, !seen.done, now.step == seen.step, !flow.preparing { flow.stepCompleted() }
            seen = now
        }
    }

    // MARK: - Checklist

    private var checklist: some View {
        VStack(spacing: Theme.Space.lg) {
            Text("Set up Lavaduct")
                .heading()
                .font(Theme.Font.headingMD())
                .foregroundStyle(Theme.Colors.ink)
            VStack(spacing: 0) {
                ForEach(SetupFlow.steps) { step in
                    if step != SetupFlow.steps.first {
                        Rectangle().fill(Theme.Colors.hairline).frame(height: 1)
                    }
                    row(step)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
            .background(Color.clear.liquidGlass(radius: Theme.Radius.xl))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 1))
            VStack(spacing: Theme.Space.sm) {
                primary
                // Skipping is a real button under the primary, the same pair
                // the welcome screen ends on. Full Disk Access can't be skipped.
                if !flow.preparing, !flow.isDone(flow.step), flow.step != .diskAccess {
                    Button { flow.next() } label: {
                        Text("Later").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.raycastTertiary)
                }
            }
        }
    }

    private func row(_ step: SetupFlow.Step) -> some View {
        let open = step == flow.step && !flow.preparing
        let done = flow.isDone(step)
        return VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(alignment: .top, spacing: Theme.Space.md) {
                // The header is a real button so rows are reachable by
                // keyboard and VoiceOver.
                Button { flow.select(step) } label: {
                    HStack(alignment: .top, spacing: Theme.Space.md) {
                        StepGlyph(symbol: Self.symbol(step), open: open, waiting: !open && !done)
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(title(step))
                                .font(open ? Theme.Font.bodyStrong() : Theme.Font.body())
                                .foregroundStyle(open || done ? Theme.Colors.ink : Theme.Colors.mute)
                            if open, let explanation = explanation(step) {
                                Text(explanation)
                                    .font(Theme.Font.body())
                                    .foregroundStyle(Theme.Colors.body)
                                    .lineSpacing(2)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .transition(.opacity)
                            }
                        }
                        .padding(.top, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(open ? .isSelected : [])
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white, Theme.Colors.accentGreen)
                        .padding(.top, 7)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                        .accessibilityLabel("Done")
                }
            }
            // Ready to type in as soon as setup reaches this step. It sits
            // outside the header button so it can take focus, and lines up
            // under the title.
            if open, step == .license, !done {
                keyField
                    .padding(.leading, 32 + Theme.Space.md)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md)
        .background(open ? Theme.Colors.primary.opacity(0.06) : .clear)
    }

    // MARK: - License

    private var keyField: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            TextField(Copy.keyPlaceholder, text: $keyEntry.text)
                .textFieldStyle(.glass(invalid: keyEntry.error != nil))
                .focused($keyFocused)
                .disabled(keyEntry.adding)
                .onSubmit(activate)
                .accessibilityLabel("License key")
                .onAppear { keyFocused = true }
            KeyErrorText(error: keyEntry.error, portalURL: model.license.portalURL)
        }
    }

    private func activate() {
        Task { await keyEntry.submit(to: model) }
    }

    // MARK: - Primary

    /// One full-width primary: the open step's fix until it's done, then Continue.
    @ViewBuilder
    private var primary: some View {
        if flow.preparing || flow.checking {
            busy("Checking")
        } else if flow.isDone(flow.step) {
            wide("Continue") { flow.next() }
                .keyboardShortcut(.defaultAction)
        } else {
            switch flow.step {
            case .firefox:
                wide("Get Firefox") { NSWorkspace.shared.open(Copy.firefoxDownloadURL) }
            case .diskAccess:
                wide("Open Full Disk Access") {
                    flow.openDiskAccess()
                    NSWorkspace.shared.open(Copy.fullDiskAccessURL)
                }
                .keyboardShortcut(.defaultAction)
            case .firefoxStoreButton:
                if flow.installingButton {
                    busy("Installing")
                } else if flow.button?.state == .noFirefox {
                    wide("Get Firefox") { NSWorkspace.shared.open(Copy.firefoxDownloadURL) }
                } else {
                    wide("Add to Firefox") { flow.installButton() }
                }
            case .license:
                if keyEntry.adding {
                    busy("Activating")
                } else {
                    wide("Activate", action: activate)
                        .disabled(!keyEntry.hasText)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func busy(_ title: String) -> some View {
        Button {} label: {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.raycastPrimary)
        .disabled(true)
    }

    // MARK: - Copy

    /// Says where things stand, not what the step is called: "Firefox is
    /// ready" once it is, never "Install Firefox" beside a done mark.
    private func title(_ step: SetupFlow.Step) -> String {
        switch step {
        case .firefox:
            return flow.isDone(.firefox) ? "Firefox is ready" : "Install Firefox"
        case .diskAccess:
            return flow.isDone(.diskAccess) ? "Lavaduct can read Firefox" : "Let Lavaduct read Firefox"
        case .firefoxStoreButton:
            return buttonOn ? "Add to Firefox is on" : "Add to Firefox button"
        case .license:
            return model.license.firefoxUnlimited ? "Firefox is unlimited" : "Activate a license"
        }
    }

    /// Nil when the title says enough, like Activate a license over its key field.
    private func explanation(_ step: SetupFlow.Step) -> String? {
        switch step {
        case .firefox:
            return flow.isDone(.firefox)
                ? "Lavaduct puts your extensions in Firefox."
                : "Lavaduct puts your extensions in Firefox. Firefox is free to download."
        case .diskAccess:
            if flow.isDone(.diskAccess) { return "Lavaduct can add extensions to Firefox." }
            return flow.openedDiskAccess
                ? "Lavaduct still can't read Firefox. Turn Lavaduct on under Full Disk Access, then come back."
                : "To add extensions to Firefox. Turn Lavaduct on under Full Disk Access, then come back."
        case .firefoxStoreButton:
            if let error = flow.buttonError { return error }
            guard buttonOn else {
                return "Puts a button on Chrome Web Store pages, so extensions install straight from the store."
            }
            return flow.button?.arrivalNote ?? "Chrome Web Store pages in Firefox show the button."
        case .license:
            return model.license.firefoxUnlimited
                ? "No conversion limit, and your extensions stay in Firefox."
                : nil
        }
    }

    static func symbol(_ step: SetupFlow.Step) -> String {
        switch step {
        case .firefox:            return "flame.fill"
        case .diskAccess:         return "lock.open.fill"
        case .firefoxStoreButton: return "puzzlepiece.extension.fill"
        case .license:            return "key.fill"
        }
    }

    struct Seen: Equatable {
        let step: SetupFlow.Step
        let done: Bool
    }
}

/// The full-width primary every Convert-window CTA uses. The style sizes to
/// its label, so the label is what has to stretch.
private func wide(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title).frame(maxWidth: .infinity)
    }
    .buttonStyle(.raycastPrimary)
}

/// A row's glyph: a small glass tile, ember-edged on the open row, dimmed on
/// rows still waiting their turn.
private struct StepGlyph: View {
    let symbol: String
    let open: Bool
    let waiting: Bool

    var body: some View {
        ZStack {
            Color.clear.liquidGlass(radius: Theme.Radius.md)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(open ? Theme.Colors.primary.opacity(0.55) : Theme.Colors.hairline,
                                  lineWidth: 1))
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(waiting ? Theme.Colors.mute : Theme.Colors.primary)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: 32, height: 32)
    }
}

/// The screen that ends setup: Lavaduct's mark, then the ways extensions get
/// in on this Mac.
private struct SetupWelcome: View {
    /// Whether the store button is on, so it's listed as a way in.
    let storeButtonOn: Bool
    let finish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    private struct Way: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    /// Only the ways that work here: the store button once it's on.
    private var ways: [Way] {
        var ways = [
            Way(symbol: "tray.and.arrow.down.fill",
                title: "Drop one on the window",
                detail: "A .zip, .crx or an unpacked folder."),
            Way(symbol: "doc.on.clipboard.fill",
                title: "Paste a Chrome Web Store link",
                detail: "Anywhere in the window."),
        ]
        if storeButtonOn {
            ways.append(Way(symbol: "puzzlepiece.extension.fill",
                            title: "Use the button on the Chrome Web Store",
                            detail: "It sits on every extension's page."))
        }
        return ways
    }

    private var lead: String {
        ways.count == 2 ? "Extensions come in two ways." : "Extensions come in three ways."
    }

    var body: some View {
        VStack(spacing: Theme.Space.lg) {
            // The arch alone, from the app icon's glyph layer, the way Viaduct shows its own.
            Image("Mark")
                .resizable()
                .interpolation(.high)
                .frame(width: 88, height: 88)
                .glowRing(Theme.Colors.primary, diameter: 120, opacity: 0.22)
                .scaleEffect(settled ? 1 : 0.85)
                .opacity(settled ? 1 : 0)
                .accessibilityHidden(true)
                .padding(.bottom, Theme.Space.xs)
            VStack(spacing: Theme.Space.sm) {
                Text("Welcome to Lavaduct")
                    .font(Theme.Font.displayLG())
                    .foregroundStyle(Theme.Colors.ink)
                Text(lead)
                    .font(Theme.Font.body())
                    .foregroundStyle(Theme.Colors.body)
            }
            VStack(spacing: 0) {
                ForEach(ways) { way in
                    if way.id != ways.first?.id {
                        Rectangle().fill(Theme.Colors.hairline).frame(height: 1)
                    }
                    HStack(alignment: .top, spacing: Theme.Space.md) {
                        StepGlyph(symbol: way.symbol, open: false, waiting: false)
                        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                            Text(way.title)
                                .font(Theme.Font.bodyStrong())
                                .foregroundStyle(Theme.Colors.ink)
                            Text(way.detail)
                                .font(Theme.Font.body())
                                .foregroundStyle(Theme.Colors.body)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, Theme.Space.lg)
                    .padding(.vertical, Theme.Space.md)
                    .accessibilityElement(children: .combine)
                }
            }
            .background(Color.clear.liquidGlass(radius: Theme.Radius.xl))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 1))
            wide("Start using Lavaduct", action: finish)
                .keyboardShortcut(.defaultAction)
                .padding(.top, Theme.Space.xs)
        }
        .onAppear {
            if reduceMotion {
                settled = true
            } else {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { settled = true }
            }
        }
    }
}
