import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// The app around the core: what the Tauri app's commands.rs, lib.rs and the
// screens' api.ts did. Both windows run on this one model.

/// Firefox as the Extensions page and the Convert window see it.
struct FirefoxSetup: Equatable {
    var installs: [FirefoxInstall]
    /// The binary conversions go into.
    var selected: String?
    var profiles: [FirefoxProfile]
    var selectedProfile: String?
    var autoUpdate: Bool
    /// macOS won't let Lavaduct read Firefox's profiles until it has Full Disk Access.
    var needsDiskAccess: Bool

    /// The install conversions go into, else the first one found.
    var current: FirefoxInstall? { installs.first { $0.path == selected } ?? installs.first }
}

struct AgentStatus: Equatable {
    var installed: Bool
    var running: Bool
    var lastError: String?
}

struct EngineStatus: Equatable {
    var installed: String?
    var latest: String?
    var usable: Bool
}

/// The Convert window's flow: a source picked, the run with its stage, the
/// finishing beat, and how it ended.
enum ConvertPhase: Equatable {
    case idle, converting, finishing, done, failed
}

struct ConvertSource: Equatable {
    /// What `convert` takes: a path, or a Chrome Web Store link or id.
    var value: String
    /// What the card calls it.
    var name: String
    var fromStore: Bool
}

struct ConversionState: Equatable {
    var phase: ConvertPhase = .idle
    var source: ConvertSource?
    /// The last stage the core reported; nil before the first.
    var stage: Stage?
    var fraction: Double = 0
    var result: ConvertResult?
    var error: String?
    /// The engine is downloading for the first time.
    var preparing = false

    var calm: Bool { phase == .idle || phase == .done || phase == .failed }
    /// A drop, paste, pick or store request may start something new.
    var canDrop: Bool { calm && !preparing }
}

/// A removal the free plan warned about, for the window's banner.
struct RemovalWarning: Equatable {
    var name: String
    var daysLeft: Int
}

/// The text an error carries, as the core words it.
func errorText(of error: Error) -> String {
    (error as? UserError)?.message ?? error.localizedDescription
}

/// The core's link to the app: progress, notifications and the license.
final class AppHost: CoreHost, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _model: AppModel?
    private var _plan: FreePlan?

    func attach(model: AppModel, plan: FreePlan) {
        lock.withLock {
            _model = model
            _plan = plan
        }
    }

    private var model: AppModel? { lock.withLock { _model } }
    private var plan: FreePlan? { lock.withLock { _plan } }

    func progress(_ progress: ConvertProgress) {
        let model = self.model
        Task { @MainActor in model?.progressed(progress) }
    }

    func installedChanged() {
        let model = self.model
        Task { @MainActor in model?.reloadInstalled() }
    }

    func updateFailed(name: String) {
        // The installed version keeps working, so this is a heads-up.
        AppModel.notify(title: "Couldn't update \(name)",
                        body: "The Chrome Web Store has a new version, but Lavaduct couldn't convert it. The version you have still works.")
    }

    func canConvert() -> Bool { LicenseManager.shared.canConvert() }
    func firefoxUnlimited() -> Bool { LicenseManager.shared.firefoxUnlimited() }
    func spendFreeConversion() { LicenseManager.shared.spendFreeConversion() }
    func freePlanChanged() { plan?.sync() }
}

/// Full Disk Access, as `firefox_setup` probes it.
enum DiskAccess {
    private static let lock = NSLock()
    /// The last probe found Firefox's data blocked, so the agent started
    /// without access and has to restart once it's granted.
    private static var wasBlocked = false

    static func needed() -> Bool {
        let blocked = dataBlocked(folder: firefoxDataFolder)
        let was: Bool = lock.withLock {
            defer { wasBlocked = blocked }
            return wasBlocked
        }
        if was && !blocked && Agent.installed() { try? Agent.restart() }
        return blocked
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let core: Core
    let button: ButtonFiles
    let inbox = StoreInbox()
    let plan: FreePlan
    let license = LicenseManager.shared
    let appVersion = Updater.currentVersion

    @Published private(set) var conversion = ConversionState() {
        didSet {
            // Store requests wait for a calm window; one behind the paywall
            // still runs, so its store page hears about the free limit.
            if conversion.canDrop && !oldValue.canDrop { takeRequest() }
        }
    }
    @Published private(set) var installed: [InstalledAddon] = []
    @Published private(set) var setup: FirefoxSetup?
    /// A warning the free plan just sent; cleared once the paywall opens.
    @Published var warning: RemovalWarning?
    @Published var paywall = false
    /// The picked file's icon, read once per source.
    @Published private(set) var sourceIcon: (path: String, image: NSImage?)?

    /// A cancelled or reset run must not land on whatever came after it.
    private var generation = 0
    private var cancelledRun = false
    /// The source the last store request started, so its free-limit paywall comes to the front.
    private var storeRun: ConvertSource?
    private var launched = false
    private var warningObserver: NSObjectProtocol?

    private init() {
        let paths = Paths.platform()
        let runtime = Runtime.locate()
        let engine = EngineUpdater(dir: paths.cliDir, runtime: runtime)
        let host = AppHost()
        core = Core(paths: paths,
                    persist: Persist(client: NodePersist(node: runtime.node, script: runtime.persist)),
                    converter: NodeConverter(updater: engine, node: runtime.node),
                    host: host)
        button = ButtonFiles.locate(runtime: runtime, version: Updater.currentVersion)
        let changed: @Sendable () -> Void = { [host] in host.installedChanged() }
        plan = FreePlan(conversions: CoreFreeConversions(core: core),
                        entitlement: LicenseManager.shared,
                        notifier: SystemFreePlanNotifier(onChanged: changed),
                        stateURL: paths.config.appendingPathComponent("free-plan.json"),
                        clock: FreePlan.clock)
        host.attach(model: self, plan: plan)
    }

    // MARK: Launch

    /// What lib.rs's setup did: the license check and free plan, Viaduct's
    /// take-over then the button sync, the background loop, the quiet app
    /// update check. Called once the app has finished launching.
    func launch() {
        guard !launched else { return }
        launched = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        warningObserver = NotificationCenter.default.addObserver(forName: .freePlanWarning, object: nil, queue: .main) { note in
            guard let name = note.userInfo?["name"] as? String, let days = note.userInfo?["daysLeft"] as? Int else { return }
            Task { @MainActor in AppModel.shared.warning = RemovalWarning(name: name, daysLeft: days) }
        }
        let license = self.license
        plan.start(after: { await license.validateStoredKey() })
        let core = self.core, button = self.button
        Task.detached {
            // launchd keeps the agent running across an app update, still on
            // the old build's persist, until it's restarted.
            if Agent.installed() { try? Agent.install() }
            await core.takeOver(button: button)
            await core.syncButton(button)
        }
        Task.detached { await core.runBackground() }
        Updater.shared.start()
        #if !DEBUG
        Updater.shared.checkAtLaunch()
        #endif
        reload()
        prepareEngine()
        takeRequest()
    }

    /// First launch: the converter engine comes from npm, not the app. One
    /// short wait, said out loud on the card.
    private func prepareEngine() {
        Task {
            let engine = await engineStatus()
            guard engine.installed == nil else { return }
            conversion.preparing = true
            do {
                try await engineUpdate()
                conversion.preparing = false
            } catch {
                conversion.preparing = false
                conversion.phase = .failed
                conversion.error = errorText(of: error)
            }
        }
    }

    /// Everything a window shows, again: as on macOS, a change made in
    /// another window or outside the app shows up without a restart.
    func reload() {
        reloadInstalled()
        reloadSetup()
    }

    func reloadInstalled() {
        Task {
            if let list = try? await core.installed() { installed = list }
        }
    }

    func reloadSetup() {
        Task {
            if let fresh = try? await firefoxSetup() { setup = fresh }
        }
    }

    // MARK: Store requests

    /// A lavaduct:// link from the store page's button. An install waits for
    /// the Convert window, which runs it like a pasted store link; a removal
    /// runs here.
    func handle(_ url: URL) {
        guard let request = StoreRequest(url: url) else {
            MainWindow.show()
            return
        }
        switch request {
        case .install(let id, let name):
            core.acceptStoreInstall(id: id)
            inbox.push(InstallRequest(id: id, name: name))
            takeRequest()
        case .remove(let id, let restart):
            let core = self.core
            Task.detached { await core.removeFromStore(id: id, restart: restart) }
        }
    }

    /// Converts the oldest store click waiting, when the window is free.
    func takeRequest() {
        guard launched, conversion.canDrop, let request = inbox.take() else { return }
        let source = ConvertSource(value: request.source,
                                   name: request.name ?? Copy.storeLink(request.source)?.name ?? request.id,
                                   fromStore: true)
        storeRun = source
        run(source)
    }

    // MARK: Converting

    func choose(_ source: ConvertSource) {
        generation += 1
        conversion = ConversionState(source: source, preparing: conversion.preparing)
        loadIcon(for: source)
    }

    func reset() {
        generation += 1
        conversion = ConversionState(preparing: conversion.preparing)
    }

    /// Convert & Install.
    func start() {
        guard let source = conversion.source, conversion.phase != .converting, !conversion.preparing else { return }
        begin(source)
    }

    /// Picks `source` and converts it in one step.
    func run(_ source: ConvertSource) {
        guard conversion.phase != .converting, conversion.phase != .finishing, !conversion.preparing else { return }
        begin(source)
    }

    private func begin(_ source: ConvertSource) {
        generation += 1
        let run = generation
        cancelledRun = false
        var next = conversion
        next.source = source
        next.phase = .converting
        next.stage = nil
        next.fraction = 0.03
        next.result = nil
        next.error = nil
        conversion = next
        if sourceIcon?.path != source.value { loadIcon(for: source) }
        let core = self.core
        Task {
            do {
                let result = try await core.convert(source: source.value)
                guard run == generation else { return }
                conversion.phase = .finishing
                conversion.result = result
                conversion.fraction = 1
            } catch {
                let message = errorText(of: error)
                guard run == generation, !cancelledRun else { return }
                switch message {
                case CoreText.cancelled:
                    // Cancelled from somewhere else: back to an empty card, not a failure.
                    conversion = ConversionState(preparing: conversion.preparing)
                case CoreText.freeLimit:
                    // The card stays ready behind the paywall.
                    conversion.phase = .idle
                    conversion.stage = nil
                    conversion.fraction = 0
                    freeLimitReached(source)
                default:
                    conversion.phase = .failed
                    conversion.error = message
                }
            }
        }
    }

    private func freeLimitReached(_ source: ConvertSource) {
        paywall = true
        // The click came from Firefox, so Lavaduct is likely behind it.
        if source == storeRun { MainWindow.show() }
    }

    /// Cancel stops the run and goes back to an empty card.
    func cancel() {
        cancelledRun = true
        generation += 1
        conversion = ConversionState(preparing: conversion.preparing)
        core.cancel()
    }

    /// The finishing animation has played out.
    func complete() {
        if conversion.phase == .finishing { conversion.phase = .done }
    }

    fileprivate func progressed(_ progress: ConvertProgress) {
        guard conversion.phase == .converting else { return }
        conversion.stage = progress.stage
        conversion.fraction = max(conversion.fraction, progress.fraction)
    }

    /// The last run's log, for Copy log.
    func logLines() -> [String] { core.logLines() }

    private func loadIcon(for source: ConvertSource) {
        guard !source.fromStore else { return }
        let path = source.value
        Task {
            let data = await Task.detached { imageIcon(inspect(URL(fileURLWithPath: path))?.icon) }.value
            guard conversion.source?.value == path else { return }
            sourceIcon = (path, data.flatMap(NSImage.init(data:)))
        }
    }

    /// The picked file's icon, when the card shows that file.
    var currentSourceIcon: NSImage? {
        guard let path = conversion.source?.value, sourceIcon?.path == path else { return nil }
        return sourceIcon?.image
    }

    // MARK: Picking

    /// A dropped file or folder; only the first of several counts.
    func drop(_ url: URL) {
        guard conversion.canDrop else { return }
        let path = Copy.sourcePath(url)
        choose(ConvertSource(value: path, name: Copy.sourceName(path), fromStore: false))
    }

    /// A Chrome Web Store link or id pasted anywhere in the window. Returns
    /// whether it took it.
    func paste(_ text: String) -> Bool {
        guard conversion.canDrop, let link = Copy.storeLink(text) else { return false }
        choose(ConvertSource(value: link.source, name: link.name, fromStore: true))
        return true
    }

    /// The system file picker: a .crx or .zip, a folder, or a folder by its manifest.json.
    func pick() {
        let panel = NSOpenPanel()
        panel.title = "Choose extension"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["crx", "zip", "json"].compactMap { UTType(filenameExtension: $0) } + [.folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = Copy.sourcePath(url)
        choose(ConvertSource(value: path, name: Copy.sourceName(path), fromStore: false))
    }

    /// Clicking the card reopens the picker whenever nothing is running.
    func reselect() {
        guard conversion.canDrop else { return }
        reset()
        pick()
    }

    // MARK: Add-ons

    func removeAddon(_ id: String, restart: Bool) async throws {
        try await core.removeAddon(id: id, restart: restart)
    }

    func updateAddon(_ id: String) async throws {
        _ = try await core.updateAddon(id: id)
    }

    // MARK: Firefox

    func firefoxSetup() async throws -> FirefoxSetup {
        let (installs, selected, profiles) = try await core.firefoxSetup()
        let settings = core.settings()
        let needsDiskAccess = await Task.detached { DiskAccess.needed() }.value
        return FirefoxSetup(installs: installs, selected: selected, profiles: profiles,
                            selectedProfile: resolveProfile(stored: settings.profile, in: profiles)?.path,
                            autoUpdate: settings.autoUpdate, needsDiskAccess: needsDiskAccess)
    }

    /// Settings → Extensions changes. A different Firefox has different
    /// profiles, so that one asks again.
    func setFirefox(_ binary: String) {
        do {
            try core.setSettings(firefox: .some(binary), profile: nil, autoUpdate: nil)
            reloadSetup()
        } catch {}
    }

    func setProfile(_ path: String) {
        guard (try? core.setSettings(firefox: nil, profile: .some(path), autoUpdate: nil)) != nil else { return }
        setup?.selectedProfile = path
    }

    func setAutoUpdate(_ on: Bool) {
        guard (try? core.setSettings(firefox: nil, profile: nil, autoUpdate: on)) != nil else { return }
        setup?.autoUpdate = on
    }

    func openFirefox(_ binary: String) {
        NSWorkspace.shared.open(Self.appURL(forBinary: binary))
    }

    /// Firefox.app for a binary inside one, else the binary itself.
    nonisolated static func appURL(forBinary binary: String) -> URL {
        var url = URL(fileURLWithPath: binary)
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return URL(fileURLWithPath: binary)
    }

    // MARK: Agent

    func agentStatus() async -> AgentStatus {
        let status = try? await core.persist.status()
        let (installed, viaduct) = await Task.detached { (Agent.installed(), Agent.viaductRunning()) }.value
        let lastError = viaduct ? Agent.viaductKeepsAddons : status?.profiles.lazy.compactMap(\.lastError).first
        return AgentStatus(installed: installed, running: status?.agent.running ?? false, lastError: lastError)
    }

    func agentRestart() async throws {
        try await Task.detached { try Agent.restart() }.value
    }

    // MARK: Engine

    func engineStatus() async -> EngineStatus {
        guard let updater = core.engineUpdater else { return EngineStatus(installed: nil, latest: nil, usable: false) }
        let installed = updater.script() != nil ? updater.installedVersion() : nil
        let latest = try? await updater.latestVersion()
        return EngineStatus(installed: installed, latest: latest,
                            usable: installed.map { !semverLess($0, EngineText.minimumEngine) } ?? false)
    }

    func engineUpdate() async throws {
        guard let updater = core.engineUpdater else { throw UserError(EngineText.engineMissing) }
        _ = try await updater.update(log: { _ in })
    }

    // MARK: License

    func activate(_ key: String) async throws {
        defer { plan.sync() }
        try await license.activate(key)
        reloadInstalled()
    }

    func deactivate() async {
        await license.deactivate()
        plan.sync()
        reloadInstalled()
    }

    func buy(_ tier: LicenseTier, from source: CheckoutSource) {
        if let url = license.checkoutURL(tier: tier, source: source, installed: installed.count) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Add to Firefox button

    func buttonStatus() async throws -> ButtonStatus { try await core.buttonStatus() }
    func installButton() async throws -> ButtonStatus { try await core.installButton(button) }
    func removeButton(restart: Bool) async throws -> ButtonStatus { try await core.removeButton(button, restart: restart) }

    /// The Chrome Web Store, in the Firefox Lavaduct installs into: the
    /// default browser may well be Chrome.
    func openStore() async throws {
        let (_, firefox, _) = try await core.firefoxSetup()
        guard let firefox else { throw UserError(CoreText.noFirefox) }
        try openInFirefox(binary: firefox, url: StoreButtonText.storeURL)
    }

    // MARK: Reports

    func reportContext(firefoxVersion: String?) async -> ReportContext {
        let engine = core.engineUpdater.flatMap { $0.script() != nil ? $0.installedVersion() : nil }
        return ReportContext(appVersion: appVersion, engineVersion: engine, firefoxVersion: firefoxVersion, os: IssueReport.os)
    }

    // MARK: Notifications

    nonisolated static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
