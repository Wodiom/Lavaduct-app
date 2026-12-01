import AppKit
import SwiftUI

/// The pages in the Settings sidebar.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, license, extensions

    var id: Self { self }

    var title: String {
        switch self {
        case .general: return "General"
        case .license: return "License"
        case .extensions: return "Extensions"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .license: return "checkmark.seal"
        case .extensions: return "puzzlepiece.extension"
        }
    }
}

/// Which page shows, with back and forward through the pages visited.
@MainActor
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published var history = PageHistory(SettingsTab.general)
}

/// Owns the Settings window: its own window, as in the Tauri app, built in
/// AppKit so it gets `.fullSizeContentView` (the sidebar's system glass).
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: SettingsWindowController?

    /// Opens Settings, or brings it forward on `tab` when it's already open.
    static func show(_ tab: SettingsTab? = nil) {
        if let tab { SettingsNavigation.shared.history.go(tab) }
        if shared == nil { shared = SettingsWindowController() }
        shared?.showWindow(nil)
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 580),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Settings"
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.toolbarStyle = .automatic
        window.minSize = NSSize(width: 680, height: 520)
        window.setFrameAutosaveName("SettingsWindow")
        window.center()
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: SettingsView(model: .shared).tint(Theme.Colors.primary))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        Self.shared = nil
        SettingsNavigation.shared.history = PageHistory(.general)
    }
}

/// The Settings window: a sidebar of pages and one readable column.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var navigation = SettingsNavigation.shared

    private var current: SettingsTab { navigation.history.current }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding(get: { current }, set: { if let tab = $0 { navigation.history.go(tab) } })) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.systemImage).tag(tab)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 190, max: 190)
            .removingSidebarToggle()
        } detail: {
            page
                .navigationTitle(current.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 680, minHeight: 520)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { navigation.history.step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(!navigation.history.canBack)
                    .help("Back")
                Button { navigation.history.step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(!navigation.history.canForward)
                    .help("Forward")
            }
        }
        .onAppear { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                switch current {
                case .general: GeneralPage(model: model)
                case .license: LicensePage(model: model)
                case .extensions: ExtensionsPage(model: model) { navigation.history.go(.license) }
                }
            }
            // System Settings' rhythm: one readable column.
            .frame(maxWidth: 560, alignment: .leading)
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.Colors.canvas)
        // A page of its own, so switching pages doesn't keep the last scroll offset.
        .id("\(current.rawValue)-\(model.revision)")
    }
}

extension View {
    /// The sidebar toggle hides the page list, which Settings never wants.
    @ViewBuilder
    func removingSidebarToggle() -> some View {
        if #available(macOS 14.0, *) {
            toolbar(removing: .sidebarToggle)
        } else {
            self
        }
    }
}

/// A version line with its update control and the inline status.
private struct VersionRow: View {
    let version: String
    let status: String?
    /// Update Now in place of Check for Updates once a newer one is known.
    let updateAvailable: Bool
    let working: Bool
    let check: () -> Void
    let update: () -> Void

    var body: some View {
        ValueRow {
            RowSymbol(name: "shippingbox")
        } value: {
            Text(version).font(Theme.Font.mono()).foregroundStyle(Theme.Colors.body)
        } trailing: {
            if let status {
                Text(status)
                    .tracked()
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.mute)
                    .lineLimit(2)
                    .transition(.opacity)
            }
            if updateAvailable {
                Button("Update Now", action: update)
                    .buttonStyle(.raycastPrimary)
                    .fixedSize()
                    .disabled(working)
            } else {
                Button("Check for Updates", action: check)
                    .buttonStyle(.raycastTertiary)
                    .fixedSize()
                    .disabled(working)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: status)
    }
}

// MARK: - General

private struct GeneralPage: View {
    @ObservedObject var model: AppModel
    @State private var engine: EngineStatus?
    @State private var agent: AgentStatus?
    @State private var report: ProblemReport?

    var body: some View {
        AppUpdateCard()
        EngineCard(model: model, engine: engine) { Task { engine = await model.engineStatus() } }
        if !model.installed.isEmpty || agent?.installed == true {
            AgentCard(model: model, agent: agent) { Task { agent = await model.agentStatus() } }
        }
        SettingsSection(title: "Support", symbol: "ladybug") {
            Button("Report a Bug") { openReport() }
                .buttonStyle(.raycastTertiary)
        }
        .onTourCue("support.report") { openReport() }
        .sheet(item: $report) { report in
            ReportSheet(model: model, report: report) { self.report = nil }
        }
        .task {
            async let engineStatus = model.engineStatus()
            async let agentStatus = model.agentStatus()
            engine = await engineStatus
            agent = await agentStatus
        }
    }

    private func openReport() {
        var context = model.reportContext(firefoxVersion: model.setup?.current?.version)
        if let engineVersion = engine?.installed { context.engineVersion = engineVersion }
        report = .general(context: context, lastError: agent?.lastError, log: model.logLines())
    }
}

/// App updates: this version with Check for Updates, or Update Now once a
/// newer one is known (from a check here or the launch check).
private struct AppUpdateCard: View {
    @ObservedObject private var updater = Updater.shared
    @State private var status: String?
    @State private var working = false

    var body: some View {
        let update = updater.available
        SettingsSection(title: "App updates", symbol: "arrow.down.app") {
            VersionRow(version: update?.currentVersion ?? Updater.currentVersion,
                       status: shownStatus,
                       updateAvailable: update != nil,
                       working: working,
                       check: check,
                       update: install)
            if let update {
                Text("Lavaduct \(update.version) is available.\(update.notes.map { " \($0)" } ?? "")")
                    .tracked()
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onTourCue("appUpdate.check", perform: check)
        .onTourCue("appUpdate.install", perform: install)
    }

    private var shownStatus: String? {
        if let downloaded = updater.downloaded, working {
            return Copy.downloadStatus(downloaded: downloaded.bytes, total: downloaded.total)
        }
        return status ?? (updater.available != nil ? "Update available" : nil)
    }

    private func upToDate() {
        status = "Up to date"
        // A confirmation, not permanent chrome.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if status == "Up to date" { status = nil } }
    }

    private func check() {
        working = true
        status = "Checking…"
        Task {
            do {
                if try await updater.check() != nil { status = nil } else { upToDate() }
            } catch {
                status = errorText(of: error)
            }
            working = false
        }
    }

    private func install() {
        working = true
        status = "Downloading…"
        Task {
            do {
                // Lavaduct relaunches into the new version once this is done.
                try await updater.install()
                status = "Installing…"
            } catch {
                let message = errorText(of: error)
                if message == Updater.upToDate { upToDate() } else { status = message }
                working = false
            }
        }
    }
}

/// Command-line tool: the converter's version and its update.
private struct EngineCard: View {
    let model: AppModel
    let engine: EngineStatus?
    let changed: () -> Void
    @State private var status: String?
    @State private var working = false

    private var available: Bool {
        guard let engine, let installed = engine.installed, let latest = engine.latest else { return false }
        return latest != installed
    }

    var body: some View {
        SettingsSection(title: "Command-line tool", symbol: "terminal") {
            VersionRow(version: engine?.installed ?? "Not installed",
                       status: status ?? (available ? "Update available" : nil),
                       updateAvailable: available,
                       working: working,
                       check: check,
                       update: update)
        }
    }

    private func check() {
        working = true
        status = "Checking…"
        Task {
            do {
                let fresh = await model.engineStatus()
                if fresh.installed == nil || (fresh.latest != nil && fresh.latest != fresh.installed) {
                    status = "Installing…"
                    try await model.engineUpdate()
                }
                changed()
                status = "Up to date"
                // A confirmation, not permanent chrome.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { status = nil }
            } catch {
                status = errorText(of: error)
            }
            working = false
        }
    }

    private func update() {
        working = true
        status = "Installing…"
        Task {
            do {
                try await model.engineUpdate()
                changed()
                status = nil
            } catch {
                status = errorText(of: error)
            }
            working = false
        }
    }
}

/// Firefox agent: whether it runs, and when each profile last loaded.
private struct AgentCard: View {
    @ObservedObject var model: AppModel
    let agent: AgentStatus?
    let changed: () -> Void
    @State private var restartError: String?
    @State private var restarting = false

    /// The latest load per profile the add-ons live in, in the order they first appear.
    private var profiles: [(path: String, lastLoad: Date?)] {
        var order: [String] = []
        var latest: [String: Date?] = [:]
        for addon in model.installed {
            if let seen = latest[addon.profilePath] {
                if let load = addon.lastLoad, seen.map({ load > $0 }) ?? true { latest[addon.profilePath] = load }
            } else {
                order.append(addon.profilePath)
                latest[addon.profilePath] = addon.lastLoad
            }
        }
        return order.map { ($0, latest[$0] ?? nil) }
    }

    var body: some View {
        SettingsSection(title: "Firefox agent", symbol: "flame") {
            ValueRow {
                StateDot(color: dot)
            } value: {
                Text(stateText)
            } trailing: {
                Button("Restart Agent", action: restart)
                    .buttonStyle(.raycastTertiary)
                    .fixedSize()
                    .disabled(restarting)
            }
            if let lastError = agent?.lastError {
                ErrorText(text: lastError)
            }
            ForEach(profiles, id: \.path) { profile in
                Hairline()
                ValueRow {
                    RowSymbol(name: "person.crop.circle")
                } value: {
                    Text(Copy.profileName(profile.path, profiles: model.setup?.profiles ?? []))
                        .lineLimit(1).truncationMode(.middle)
                } trailing: {
                    // "Loaded 5 seconds ago" goes stale while Settings stays open.
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(Copy.loadedAgo(profile.lastLoad, now: context.date))
                            .tracked()
                            .font(Theme.Font.caption())
                            .foregroundStyle(Theme.Colors.mute)
                            .fixedSize()
                    }
                }
            }
        }
        .alert("Couldn't restart the Firefox agent",
               isPresented: Binding(get: { restartError != nil }, set: { if !$0 { restartError = nil } }),
               presenting: restartError) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
        .onTourCue("agent.restart", perform: restart)
    }

    private var stateText: String {
        guard let agent else { return " " }
        if !agent.installed { return "Not installed" }
        return agent.running ? "Running" : "Not running"
    }

    private var dot: Color {
        guard let agent else { return Theme.Colors.ash }
        if !agent.installed { return Theme.Colors.accentRed }
        return agent.running ? Theme.Colors.accentGreen : Theme.Colors.ash
    }

    private func restart() {
        restarting = true
        Task {
            do {
                try await model.agentRestart()
            } catch {
                restartError = errorText(of: error)
            }
            // The agent takes a moment to come back.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            restarting = false
            changed()
        }
    }
}

// MARK: - Extensions

private struct ExtensionsPage: View {
    @ObservedObject var model: AppModel
    let unlock: () -> Void

    var body: some View {
        let licensed = model.license.tier != nil
        SettingsSection(title: "Chrome Web Store", symbol: "safari") {
            StoreButtonRow(model: model)
            Hairline()
            // Without a license the switch reads, and stays, off.
            Toggle("Update Chrome Web Store extensions weekly",
                   isOn: Binding(get: { licensed && (model.setup?.autoUpdate ?? false) },
                                 set: { model.setAutoUpdate($0) }))
                .toggleStyle(.glass)
                .disabled(!licensed || model.setup == nil)
            if !licensed {
                HStack(spacing: Theme.Space.sm) {
                    StatusBadge(text: "FIREFOX", color: Theme.Colors.primary)
                    Button("Unlock with a license", action: unlock)
                        .buttonStyle(.plain)
                        .font(Theme.Font.caption())
                        .foregroundStyle(Theme.Colors.primary)
                }
            }
        }
        FirefoxCard(model: model)
        SettingsSection(title: "Converted extensions", symbol: "clock.arrow.circlepath") {
            if !model.installed.isEmpty {
                InstalledList(model: model)
            }
        }
    }
}

/// The Add to Firefox button on store pages in Firefox, with its install and removal.
private struct StoreButtonRow: View {
    let model: AppModel
    private enum Work { case installing, removing }

    @State private var status: ButtonStatus?
    @State private var working: Work?
    @State private var error: String?
    @State private var confirmRestart = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: Theme.Space.sm) {
                Text("Add to Firefox button")
                    .font(Theme.Font.body())
                    .foregroundStyle(Theme.Colors.ink)
                if status?.state == .on { StatusBadge(text: "ON") }
                Spacer()
                actions
            }
            if let caption {
                Text(caption)
                    .tracked()
                    .font(Theme.Font.caption())
                    .foregroundStyle(Theme.Colors.mute)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error { ErrorText(text: error) }
        }
        .task { status = try? await model.buttonStatus() }
        .alert("Remove the Add to Firefox button?", isPresented: $confirmRestart) {
            Button("Cancel", role: .cancel) {}
            Button("Restart Firefox") { perform(.removing) { try await model.removeButton(restart: true) } }
        } message: {
            Text(restartNotice)
        }
        .onTourCue("button.remove") { perform(.removing) { try await model.removeButton(restart: false) } }
    }

    @ViewBuilder
    private var actions: some View {
        if let working {
            Button(working == .installing ? "Installing…" : "Removing…") {}
                .buttonStyle(.raycastTertiary)
                .disabled(true)
        } else if let state = status?.state {
            if state == .on {
                Button("Open Store", action: openStore).buttonStyle(.raycastTertiary)
                Button("Remove") { perform(.removing) { try await model.removeButton(restart: false) } }
                    .buttonStyle(.raycastTertiary)
            } else {
                Button("Install") { perform(.installing) { try await model.installButton() } }
                    .buttonStyle(.raycastTertiary)
                    .disabled(state == .noFirefox)
            }
        }
    }

    private var caption: String? {
        switch status?.state {
        case .off: return "Adds an Add to Firefox button to Chrome Web Store pages in Firefox."
        case .noFirefox: return "Install Firefox first."
        case .on: return status?.arrivalNote
        case nil: return nil
        }
    }

    private func perform(_ work: Work, _ request: @escaping () async throws -> ButtonStatus) {
        working = work
        error = nil
        Task {
            do {
                status = try await request()
            } catch {
                let message = errorText(of: error)
                // Firefox only lets go of it by restarting, which needs a yes first.
                if work == .removing && message == restartNotice { confirmRestart = true } else { self.error = message }
            }
            working = nil
        }
    }

    private func openStore() {
        error = nil
        Task {
            do { try await model.openStore() } catch { self.error = errorText(of: error) }
        }
    }
}

/// Firefox: which install conversions go into, and the profile.
private struct FirefoxCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsSection(title: "Firefox", symbol: "flame") {
            if let setup = model.setup {
                if let selected = setup.current {
                    ValueRow {
                        StateDot(color: Theme.Colors.accentGreen)
                    } value: {
                        Text(Copy.firefoxName(channel: selected.channel) + " ")
                            + Text(selected.version).font(Theme.Font.mono()).foregroundColor(Theme.Colors.body)
                    }
                    if setup.installs.count > 1 {
                        Hairline()
                        popup("Install", selection: Binding(get: { selected.path }, set: { model.setFirefox($0) })) {
                            ForEach(setup.installs, id: \.path) { install in
                                Text("\(Copy.firefoxName(channel: install.channel)) \(install.version)").tag(install.path)
                            }
                        }
                    }
                    if setup.profiles.count > 1 {
                        // The profile the next install goes into, so a deleted one reads as the default.
                        let profile = setup.profiles.first { $0.path == setup.selectedProfile }
                            ?? setup.profiles.first { $0.isDefault } ?? setup.profiles.first
                        Hairline()
                        popup("Profile", selection: Binding(get: { profile?.path ?? "" }, set: { model.setProfile($0) })) {
                            ForEach(setup.profiles) { Text(Copy.profileLabel($0)).tag($0.path) }
                        }
                    }
                } else {
                    ValueRow {
                        StateDot(color: Theme.Colors.ash)
                    } value: {
                        Text("Not installed").foregroundColor(Theme.Colors.mute)
                    } trailing: {
                        Button("Get Firefox") { NSWorkspace.shared.open(Copy.firefoxDownloadURL) }
                            .buttonStyle(.raycastTertiary)
                            .fixedSize()
                    }
                }
            }
        }
    }

    private func popup<Content: View>(_ label: String, selection: Binding<String>,
                                      @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Theme.Space.sm) {
            Text(label)
                .font(Theme.Font.body())
                .foregroundStyle(Theme.Colors.body)
            Spacer(minLength: Theme.Space.sm)
            Picker(label, selection: selection, content: content)
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
        }
    }
}
