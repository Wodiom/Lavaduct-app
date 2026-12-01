import AppKit
import SwiftUI

/// A remove or update that didn't go through, as its alert shows it.
struct ActionFailure: Identifiable {
    let id = UUID()
    let addon: InstalledAddon
    let title: String
    let message: String
    /// Firefox only lets go of the add-on by restarting, which waits for a yes.
    let needsRestart: Bool
}

/// Removing and updating add-ons, with each one's progress and the outcome
/// kept for the alert. A removal Firefox refuses keeps its row and says why.
@MainActor
final class AddonActions: ObservableObject {
    enum Busy { case removing, updating }

    @Published private(set) var busy: [String: Busy] = [:]
    @Published var failure: ActionFailure?

    private let model: AppModel

    init(model: AppModel) { self.model = model }

    /// True when it went through.
    @discardableResult
    func remove(_ addon: InstalledAddon, restart: Bool = false) async -> Bool {
        await run(addon, .removing) { try await self.model.removeAddon(addon.id, restart: restart) }
    }

    @discardableResult
    func update(_ addon: InstalledAddon) async -> Bool {
        await run(addon, .updating) { try await self.model.updateAddon(addon.id) }
    }

    private func run(_ addon: InstalledAddon, _ kind: Busy, _ action: () async throws -> Void) async -> Bool {
        busy[addon.id] = kind
        defer { busy[addon.id] = nil }
        do {
            try await action()
            return true
        } catch {
            let message = errorText(of: error)
            failure = ActionFailure(addon: addon,
                                    title: kind == .removing ? "Couldn't remove \(addon.name)" : "Couldn't update \(addon.name)",
                                    message: message,
                                    needsRestart: kind == .removing && message == restartNotice)
            return false
        }
    }
}

extension View {
    /// The alert for a remove or update that didn't go through. When Firefox
    /// has to restart to let the add-on go, it offers Restart Firefox, and
    /// `restart` tries again with the restart allowed.
    func failureAlert(_ failure: Binding<ActionFailure?>, restart: @escaping (InstalledAddon) -> Void) -> some View {
        alert(failure.wrappedValue?.title ?? "",
              isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }),
              presenting: failure.wrappedValue) { shown in
            if shown.needsRestart {
                Button("Not Now", role: .cancel) {}
                Button("Restart Firefox") { restart(shown.addon) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { shown in
            Text(shown.message)
        }
    }
}

/// The main window's quiet list under the button: the add-ons persist keeps,
/// soonest free-plan removal first, as rows that open their detail sheet.
struct RecentConversions: View {
    @ObservedObject var model: AppModel
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("Recently converted")
                .tracked()
                .font(Theme.Font.caption())
                .foregroundStyle(Theme.Colors.mute)
            VStack(spacing: 2) {
                ForEach(Copy.recentOrder(model.installed).prefix(5)) { row($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .sheet(isPresented: Binding(get: { model.openAddon != nil }, set: { if !$0 { model.openAddon = nil } })) {
            if let addon = model.installed.first(where: { $0.id == model.openAddon }) {
                AddonSheet(model: model, addon: addon) { model.openAddon = nil }
            }
        }
    }

    private func row(_ addon: InstalledAddon) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
        return HStack(spacing: Theme.Space.sm) {
            MonogramTile(name: addon.name, icon: addon.icon)
            VStack(alignment: .leading, spacing: 0) {
                Text(addon.name)
                    .font(Theme.Font.body())
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    BrowserGlyph(kind: .firefox)
                    Text(Copy.addonStatus(addon))
                        .font(Theme.Font.caption())
                        .foregroundStyle(addon.removesAt == nil ? Theme.Colors.stone : Theme.Colors.mute)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.Colors.primary)
        }
        .padding(.horizontal, Theme.Space.sm)
        .padding(.vertical, 6)
        .background(shape.fill(hovered == addon.id ? Theme.Colors.surfaceElevated : .clear))
        .contentShape(shape)
        .onHover { hovered = $0 ? addon.id : (hovered == addon.id ? nil : hovered) }
        .onTapGesture { model.openAddon = addon.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// One add-on in Firefox: its icon, name and line, the profile it's in, and
/// what to do with it. Stays up until a removal's outcome is known.
struct AddonSheet: View {
    @ObservedObject var model: AppModel
    let addon: InstalledAddon
    let dismiss: () -> Void
    @StateObject private var actions: AddonActions
    @State private var report: ProblemReport?

    init(model: AppModel, addon: InstalledAddon, dismiss: @escaping () -> Void) {
        self.model = model
        self.addon = addon
        self.dismiss = dismiss
        _actions = StateObject(wrappedValue: AddonActions(model: model))
    }

    private var busy: AddonActions.Busy? { actions.busy[addon.id] }
    private var firefox: FirefoxInstall? { model.setup?.current }

    var body: some View {
        VStack(spacing: Theme.Space.lg) {
            VStack(spacing: Theme.Space.sm) {
                ExtensionTile(image: addon.icon.flatMap(NSImage.init(data:)), glow: true)
                Text(addon.name)
                    .font(Theme.Font.headingMD())
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    BrowserGlyph(kind: .firefox, size: 10).accessibilityHidden(true)
                    Text(addon.removesAt != nil ? "\(Copy.addonStatus(addon)) from Firefox" : "Version \(addon.version) in Firefox")
                        .tracked()
                        .font(Theme.Font.caption())
                        .foregroundStyle(Theme.Colors.mute)
                }
            }

            HStack(spacing: Theme.Space.sm) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.Colors.primary)
                Text(Copy.profileName(addon.profilePath, profiles: model.setup?.profiles ?? []))
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.body)
                    .lineLimit(1).truncationMode(.middle)
                    .help(addon.profilePath)
            }
            .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.clear.liquidGlass(radius: Theme.Radius.sm))

            VStack(spacing: Theme.Space.sm) {
                if let firefox {
                    Button {
                        model.openFirefox(firefox.path)
                        dismiss()
                    } label: {
                        Label("Open Firefox", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.raycastPrimary)
                }
                Button {
                    Task { await actions.update(addon) }
                } label: {
                    Label(busy == .updating ? "Updating…" : "Update", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.raycastTertiary)
                .disabled(busy != nil)

                HStack {
                    Button(busy == .removing ? "Removing…" : "Remove") { remove() }
                        .buttonStyle(.raycastGhost)
                        .disabled(busy != nil)
                    Button("Report a Problem") { openReport() }
                        .buttonStyle(.raycastGhost)
                        .help("It installed but doesn't work right in Firefox")
                    Spacer()
                    Button("Close") { dismiss() }
                        .buttonStyle(.raycastGhost)
                        .keyboardShortcut(.cancelAction)
                        .disabled(busy != nil)
                }
            }
        }
        .padding(Theme.Space.lg)
        .frame(width: 340)
        .background(AmbientBackground())
        .interactiveDismissDisabled(busy != nil)
        .failureAlert($actions.failure) { remove($0, restart: true) }
        .onTourCue("addon.remove") { remove() }
        .onTourCue("addon.update") { Task { await actions.update(addon) } }
        .onTourCue("addon.report") { openReport() }
        .sheet(item: $report) { report in
            ReportSheet(model: model, report: report) { self.report = nil }
        }
    }

    private func remove(_ target: InstalledAddon? = nil, restart: Bool = false) {
        Task {
            if await actions.remove(target ?? addon, restart: restart) { dismiss() }
        }
    }

    private func openReport() {
        report = .convertedButBroken(addon: addon, context: model.reportContext(firefoxVersion: firefox?.version))
    }
}

/// Settings → Extensions → Converted extensions: every add-on with update and remove.
struct InstalledList: View {
    @ObservedObject var model: AppModel
    @StateObject private var actions: AddonActions

    init(model: AppModel) {
        self.model = model
        _actions = StateObject(wrappedValue: AddonActions(model: model))
    }

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            ForEach(model.installed) { row($0) }
        }
        .failureAlert($actions.failure) { addon in Task { await actions.remove(addon, restart: true) } }
        .onTourCue("installed.remove") {
            if let first = model.installed.first { Task { await actions.remove(first) } }
        }
    }

    private func row(_ addon: InstalledAddon) -> some View {
        let busy = actions.busy[addon.id]
        return HStack(spacing: Theme.Space.md) {
            MonogramTile(name: addon.name, icon: addon.icon, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(addon.name)
                    .font(Theme.Font.bodyStrong())
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    BrowserGlyph(kind: .firefox)
                    Text("\(Copy.profileName(addon.profilePath, profiles: model.setup?.profiles ?? [])) · \(addon.version)")
                        .font(Theme.Font.caption())
                        .foregroundStyle(Theme.Colors.mute)
                        .lineLimit(1)
                }
                if let removesAt = addon.removesAt {
                    Label("\(Copy.removalLine(removesAt)) on the free plan", systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.Font.caption())
                        .foregroundStyle(Theme.Colors.accentYellow)
                }
            }
            Spacer()
            Button {
                Task { await actions.update(addon) }
            } label: {
                if busy == .updating { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.raycastGhost)
            .disabled(busy != nil)
            .help("Update to the store's latest version")
            .accessibilityLabel("Update \(addon.name)")
            Button {
                Task { await actions.remove(addon) }
            } label: {
                if busy == .removing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "trash").foregroundStyle(Theme.Colors.accentRed)
                }
            }
            .buttonStyle(.raycastGhost)
            .disabled(busy != nil)
            .help("Remove this extension")
            .accessibilityLabel("Remove \(addon.name)")
        }
        .padding(.vertical, Theme.Space.xs)
        .padding(.horizontal, Theme.Space.sm)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).fill(Theme.Colors.surfaceElevated))
    }
}
