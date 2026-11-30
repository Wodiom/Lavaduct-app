import AppKit
import SwiftUI

/// What's typed into a key field and why the last try failed. Each field has
/// its own, so an error only shows under the field its key went into.
@MainActor
final class KeyEntry: ObservableObject {
    @Published var text = ""
    @Published private(set) var error: String?
    @Published private(set) var adding = false

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Success empties the field; a failure leaves the key in it to be fixed.
    func submit(to model: AppModel, then done: () -> Void = {}) async {
        guard hasText, !adding else { return }
        error = nil
        adding = true
        defer { adding = false }
        do {
            try await model.activate(text.trimmingCharacters(in: .whitespacesAndNewlines))
            text = ""
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The last key's error in red, with Polar's portal when there's one to go to.
struct KeyErrorText: View {
    let error: String?
    let portalURL: URL?

    var body: some View {
        if let error {
            ErrorText(text: error)
            if let portalURL {
                Button("Manage Activations") { NSWorkspace.shared.open(portalURL) }
                    .buttonStyle(.raycastTertiary)
            }
        }
    }
}

/// The browsers a tier unlocks, as their own app icons. Mixed shows Safari's
/// with Firefox's over its corner.
struct TierIcon: View {
    let tier: LicenseTier

    var body: some View {
        ZStack {
            switch tier {
            case .mixed:
                BrowserGlyph(kind: .safari, size: 20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                BrowserGlyph(kind: .firefox, size: 20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            case .firefox:
                BrowserGlyph(kind: .firefox, size: 24)
            case .safari:
                BrowserGlyph(kind: .safari, size: 24)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

/// One license, its price and Buy, or ACTIVE when a key here covers it.
struct TierRow: View {
    let info: TierInfo
    let highlighted: Bool
    let owned: Bool
    let buy: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
        HStack(spacing: Theme.Space.md) {
            TierIcon(tier: info.tier)
            Text(info.name)
                .font(Theme.Font.bodyStrong())
                .foregroundStyle(Theme.Colors.ink)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if owned {
                StatusBadge(text: "ACTIVE").padding(.trailing, Theme.Space.xs)
            } else {
                Text(info.price)
                    .font(Theme.Font.body().monospacedDigit())
                    .foregroundStyle(Theme.Colors.mute)
                buyButton
            }
        }
        .padding(.vertical, Theme.Space.sm)
        .padding(.leading, Theme.Space.md)
        .padding(.trailing, Theme.Space.sm)
        .frame(minHeight: 52)
        .background(shape.fill(Theme.Colors.surfaceElevated))
        .overlay(shape.strokeBorder(highlighted ? Theme.Colors.primary : Theme.Colors.hairline, lineWidth: highlighted ? 1.5 : 1))
    }

    @ViewBuilder
    private var buyButton: some View {
        let button = Button(action: buy) { Text("Buy").frame(minWidth: 32) }
            .accessibilityLabel("Buy \(info.name)")
        if highlighted {
            button.buttonStyle(.raycastPrimary)
        } else {
            button.buttonStyle(.raycastTertiary)
        }
    }
}

/// The paywall: the licenses, Firefox's highlighted when the free plan sent
/// the user here, and a field for a key bought already.
struct ActivationSheet: View {
    @ObservedObject var model: AppModel
    var highlightFirefox: Bool
    let close: () -> Void
    @StateObject private var entry = KeyEntry()

    private var status: LicenseStatus { model.license }

    private func owned(_ tier: LicenseTier) -> Bool {
        status.tier == tier || (tier == .firefox && status.tier == .mixed)
    }

    var body: some View {
        VStack(spacing: Theme.Space.lg) {
            Image(systemName: "key.fill")
                .font(.system(size: 34))
                .foregroundStyle(Theme.Colors.primary)
                .padding(.bottom, Theme.Space.xs)
            Text(status.paywallTitle)
                .heading()
                .font(Theme.Font.headingMD())
                .foregroundStyle(Theme.Colors.ink)
                .multilineTextAlignment(.center)
            caption(Copy.activationMessage).frame(maxWidth: 360)
            VStack(spacing: Theme.Space.sm) {
                ForEach(Copy.firefoxTiers) { info in
                    TierRow(info: info, highlighted: highlightFirefox && !status.firefoxUnlimited,
                            owned: owned(info.tier)) { model.buy(info.tier, from: .paywall) }
                }
            }
            caption(Copy.haveKey)
            TextField(Copy.keyPlaceholder, text: $entry.text)
                .textFieldStyle(.glass(invalid: entry.error != nil))
                .disabled(entry.adding)
                .accessibilityLabel("License key")
                .onSubmit(submit)
            KeyErrorText(error: entry.error, portalURL: status.portalURL)
                .multilineTextAlignment(.center)
            VStack(spacing: Theme.Space.sm) {
                Button(action: submit) {
                    HStack(spacing: 6) {
                        if entry.adding { ProgressView().controlSize(.small) }
                        Text(entry.adding ? "Activating…" : "Activate")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.raycastPrimary)
                .disabled(!entry.hasText || entry.adding)
                Button(action: close) { Text("Not Now").frame(maxWidth: .infinity) }
                    .buttonStyle(.raycastTertiary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.Space.xxl)
        .frame(width: 460)
        .background(Theme.Colors.canvas)
        .onTourCue("paywall.tryKey") { tryKey(entry, then: submit) }
    }

    private func submit() {
        Task {
            await entry.submit(to: model) {
                if model.license.firefoxUnlimited { close() }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .tracked()
            .font(Theme.Font.caption())
            .foregroundStyle(Theme.Colors.mute)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings → License: what's unlocked, the key on this Mac, a field, and upgrades.
struct LicensePage: View {
    @ObservedObject var model: AppModel
    @StateObject private var entry = KeyEntry()
    @State private var confirming = false
    @State private var removing = false

    private var status: LicenseStatus { model.license }

    var body: some View {
        SettingsSection {
            Text(status.summary)
                .font(Theme.Font.body())
                .foregroundStyle(Theme.Colors.body)
                .fixedSize(horizontal: false, vertical: true)
            KeyErrorText(error: status.problem, portalURL: status.portalURL)
            if let tier = status.tier {
                HStack(spacing: Theme.Space.sm) {
                    StatusBadge(text: tier.displayName.uppercased())
                    Text("••••\(status.keyHint ?? "")")
                        .font(Theme.Font.mono())
                        .foregroundStyle(Theme.Colors.body)
                        .accessibilityLabel("Key ending in \(status.keyHint ?? "")")
                    Spacer()
                    Button("Remove") { confirming = true }
                        .buttonStyle(.raycastTertiary)
                        .disabled(removing)
                        .accessibilityLabel("Remove the \(tier.displayName) license")
                }
                Hairline()
            }
            // Key entry lives here too, so someone who already bought can
            // activate without waiting for the paywall.
            TextField(Copy.keyPlaceholder, text: $entry.text)
                .textFieldStyle(.glass(invalid: entry.error != nil))
                .disabled(entry.adding)
                .accessibilityLabel("License key")
                .onSubmit(submit)
            KeyErrorText(error: entry.error, portalURL: status.portalURL)
            Button(action: submit) {
                HStack(spacing: 6) {
                    if entry.adding { ProgressView().controlSize(.small) }
                    Text(entry.adding ? "Activating…" : "Activate")
                }
            }
            .buttonStyle(.raycastPrimary)
            .disabled(!entry.hasText || entry.adding)
            if !status.firefoxUnlimited {
                Hairline()
                VStack(spacing: Theme.Space.sm) {
                    ForEach(Copy.firefoxTiers) { info in
                        TierRow(info: info, highlighted: false, owned: false) { model.buy(info.tier, from: .settings) }
                    }
                }
            }
        }
        .confirmationDialog(status.tier.map { "Remove the \($0.displayName) license from this computer?" } ?? "",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                removing = true
                Task {
                    await model.deactivate()
                    removing = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This frees it for another computer. You'll need the key to add it again.")
        }
        .onTourCue("license.confirmRemove") { confirming = true }
        .onTourCue("license.tryKey") { tryKey(entry, then: submit) }
    }

    private func submit() {
        Task { await entry.submit(to: model) }
    }
}

/// The tour types a key that the made-up license server refuses.
@MainActor
private func tryKey(_ entry: KeyEntry, then submit: () -> Void) {
    entry.text = "1A2B3C4D-0000-0000-0000-000000000000"
    submit()
}
