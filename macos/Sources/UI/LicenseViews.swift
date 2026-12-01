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

/// The paywall: a field for a key bought already, and a way to buy one.
struct ActivationSheet: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @StateObject private var entry = KeyEntry()

    private var status: LicenseStatus { model.license }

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
                Button { model.buy(.firefox, from: .paywall) } label: {
                    Text("Buy a License").frame(maxWidth: .infinity)
                }
                .buttonStyle(.raycastTertiary)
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
}

/// Settings → License: what's unlocked, the key on this Mac, and a field and
/// Buy a License until Firefox is unlimited.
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
            }
            // Unlimited leaves nothing to activate or buy. Key entry lives
            // here too, so someone who already bought can activate without
            // waiting for the paywall.
            if !status.firefoxUnlimited {
                if status.tier != nil { Hairline() }
                TextField(Copy.keyPlaceholder, text: $entry.text)
                    .textFieldStyle(.glass(invalid: entry.error != nil))
                    .disabled(entry.adding)
                    .accessibilityLabel("License key")
                    .onSubmit(submit)
                KeyErrorText(error: entry.error, portalURL: status.portalURL)
                HStack {
                    Button(action: submit) {
                        HStack(spacing: 6) {
                            if entry.adding { ProgressView().controlSize(.small) }
                            Text(entry.adding ? "Activating…" : "Activate")
                        }
                    }
                    .buttonStyle(.raycastPrimary)
                    .disabled(!entry.hasText || entry.adding)
                    Spacer()
                    Button("Buy a License") { model.buy(.firefox, from: .settings) }
                        .buttonStyle(.raycastTertiary)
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
