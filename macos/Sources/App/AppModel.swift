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

@MainActor
final class AppModel: ObservableObject {
    static let shared: AppModel = {
        #if DEBUG
        if let tour = UITour.backend { return AppModel(backend: tour) }
        #endif
        return AppModel(backend: LiveBackend())
    }()

    let backend: AppBackend
    let appVersion = Updater.currentVersion
    /// First-launch setup, and the way back to its disk access step.
    private(set) lazy var flow = SetupFlow(model: self)

    @Published private(set) var conversion = ConversionState() {
        didSet {
            // Store requests wait for a calm window; one behind the paywall
            // still runs, so its store page hears about the free limit.
            if conversion.canDrop && !oldValue.canDrop { takeRequest() }
        }
    }
    @Published private(set) var installed: [InstalledAddon] = []
    @Published private(set) var setup: FirefoxSetup?
    @Published private(set) var license: LicenseStatus
    /// A warning the free plan just sent; cleared once the paywall opens.
    @Published var warning: RemovalWarning?
    @Published var paywall = false
    /// A file is being dragged over the Convert window.
    @Published var dragging = false
    /// The add-on whose sheet is open, from the recent list.
    @Published var openAddon: String?
    /// Bumped to load the Settings pages' own statuses again.
    @Published private(set) var revision = 0
    /// The picked file's icon, read once per source.
    @Published private(set) var sourceIcon: (path: String, image: NSImage?)?
    /// macOS keeps Firefox's profiles from Lavaduct. Nil until first checked;
    /// true brings setup back on its Full Disk Access step.
    @Published private(set) var needsDiskAccess: Bool?

    /// A cancelled or reset run must not land on whatever came after it.
    private var generation = 0
    private var cancelledRun = false
    /// The source the last store request started, so its free-limit paywall comes to the front.
    private var storeRun: ConvertSource?
    private var launched = false

    init(backend: AppBackend) {
        self.backend = backend
        license = backend.license
        backend.observeLicense { [weak self] status in self?.license = status }
    }

    // MARK: Launch

    /// What lib.rs's setup did: the license check and free plan, Viaduct's
    /// take-over then the button sync, the background loop, the quiet app
    /// update check. Called once the app has finished launching.
    func launch() {
        guard !launched else { return }
        launched = true
        backend.launch(self)
        reload()
        flow.startIfFreshInstall()
        prepareEngine()
        takeRequest()
    }

    /// First launch: the converter engine comes from npm, not the app. One
    /// short wait, said out loud on the card.
    private func prepareEngine() {
        Task {
            let engine = await backend.engineStatus()
            guard engine.installed == nil else { return }
            conversion.preparing = true
            do {
                try await backend.engineUpdate()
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
            if let list = try? await backend.installed() { installed = list }
        }
    }

    func reloadSetup() {
        Task { await loadSetup() }
    }

    func loadSetup() async {
        guard let fresh = try? await backend.firefoxSetup() else { return }
        setup = fresh
        diskAccessChecked(needed: fresh.needsDiskAccess)
    }

    /// Looks at Full Disk Access again. Once it's granted setup moves on and
    /// Firefox's profiles load; the probe itself restarts an agent that
    /// started without access.
    func recheckDiskAccess() {
        Task { diskAccessChecked(needed: await backend.needsDiskAccess()) }
    }

    private func diskAccessChecked(needed: Bool) {
        let was = needsDiskAccess
        needsDiskAccess = needed
        if needed { flow.diskAccessMissing() }
        if was == true && !needed { reloadSetup() }
    }

    /// The Settings pages load their statuses again.
    func refreshSettings() {
        revision += 1
    }

    // MARK: Store requests

    /// A lavaduct:// link that didn't come from the Add to Firefox button,
    /// waiting for the user to say yes.
    struct LinkQuestion: Equatable {
        var request: StoreRequest
        /// For an install, the name the link gave; for a removal, the name of
        /// what would be removed.
        var name: String?
    }

    @Published var linkQuestion: LinkQuestion?

    /// A lavaduct:// link. One from the store page's button (`fromButton`,
    /// sent by LavaductHelper) runs straight away. Any web page or app can
    /// open these links too, so the rest ask first.
    func handle(_ url: URL, fromButton: Bool) {
        guard let request = StoreRequest(url: url) else {
            MainWindow.show()
            return
        }
        if fromButton {
            perform(request)
            return
        }
        // One question at a time: links that arrive while it's up are dropped.
        guard linkQuestion == nil else { return }
        switch request {
        case .install(_, let name):
            linkQuestion = LinkQuestion(request: request, name: name)
        case .remove(let id, _):
            // Nothing to remove, nothing to ask.
            guard let name = backend.storeRemovalName(id: id) else { return }
            linkQuestion = LinkQuestion(request: request, name: name)
        }
        MainWindow.show()
    }

    /// The answer to a link question. Takes the question the alert showed, so
    /// it doesn't matter whether the alert clears `linkQuestion` first.
    func answerLink(_ question: LinkQuestion, yes: Bool) {
        linkQuestion = nil
        if yes { perform(question.request) }
    }

    /// An install waits for the Convert window, which runs it like a pasted
    /// store link; a removal runs here.
    private func perform(_ request: StoreRequest) {
        switch request {
        case .install(let id, let name):
            backend.acceptStoreInstall(id: id, name: name)
            takeRequest()
        case .remove(let id, let restart):
            backend.removeFromStore(id: id, restart: restart)
        }
    }

    /// Converts the oldest store click waiting, when the window is free.
    func takeRequest() {
        guard launched, conversion.canDrop, let request = backend.takeStoreRequest() else { return }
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
        Task {
            do {
                let result = try await backend.convert(source: source.value)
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
        backend.cancel()
    }

    /// The finishing animation has played out.
    func complete() {
        #if DEBUG
        // The tour holds the finishing beat on screen until its shot is taken.
        guard !holdingForTour else { return }
        #endif
        if conversion.phase == .finishing { conversion.phase = .done }
    }

    func progressed(_ progress: ConvertProgress) {
        guard conversion.phase == .converting else { return }
        conversion.stage = progress.stage
        conversion.fraction = max(conversion.fraction, progress.fraction)
    }

    /// The last run's log, for Copy log.
    func logLines() -> [String] { backend.logLines() }

    /// The source's icon, off the main thread: a file's from its manifest, a
    /// store link's from its listing. One that comes back after the source
    /// changed is dropped.
    private func loadIcon(for source: ConvertSource) {
        let value = source.value
        let id = source.fromStore ? Copy.storeLink(value)?.id : nil
        if source.fromStore && id == nil { return }
        Task {
            let data = if let id { await backend.storeIcon(id: id) } else { await backend.sourceIcon(path: value) }
            guard conversion.source?.value == value else { return }
            sourceIcon = (value, data.flatMap(NSImage.init(data:)))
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
        try await backend.removeAddon(id, restart: restart)
    }

    func updateAddon(_ id: String) async throws {
        try await backend.updateAddon(id)
    }

    // MARK: Firefox

    /// Settings → Extensions changes. A different Firefox has different
    /// profiles, so that one asks again.
    func setFirefox(_ binary: String) {
        guard (try? backend.setSettings(firefox: .some(binary), profile: nil, autoUpdate: nil)) != nil else { return }
        reloadSetup()
    }

    func setProfile(_ path: String) {
        guard (try? backend.setSettings(firefox: nil, profile: .some(path), autoUpdate: nil)) != nil else { return }
        setup?.selectedProfile = path
    }

    func setAutoUpdate(_ on: Bool) {
        guard (try? backend.setSettings(firefox: nil, profile: nil, autoUpdate: on)) != nil else { return }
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

    // MARK: Agent and engine

    func agentStatus() async -> AgentStatus { await backend.agentStatus() }
    func agentRestart() async throws { try await backend.agentRestart() }
    func engineStatus() async -> EngineStatus { await backend.engineStatus() }
    func engineUpdate() async throws { try await backend.engineUpdate() }

    // MARK: License

    func activate(_ key: String) async throws {
        try await backend.activate(key)
        reloadInstalled()
    }

    func deactivate() async {
        await backend.deactivate()
        reloadInstalled()
    }

    func buy(_ tier: LicenseTier, from source: CheckoutSource) {
        if let url = backend.checkoutURL(tier: tier, source: source, installed: installed.count) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Add to Firefox button

    func buttonStatus() async throws -> ButtonStatus { try await backend.buttonStatus() }
    func installButton() async throws -> ButtonStatus { try await backend.installButton() }
    func removeButton(restart: Bool) async throws -> ButtonStatus { try await backend.removeButton(restart: restart) }
    func openStore() async throws { try await backend.openStore() }

    // MARK: Reports

    func reportContext(firefoxVersion: String?) -> ReportContext {
        ReportContext(appVersion: appVersion, engineVersion: backend.engineVersion(),
                      firefoxVersion: firefoxVersion, os: IssueReport.os)
    }

    func sendReport(_ report: ProblemReport, description: String, email: String) async throws {
        try await backend.sendReport(report.payload(description: description, email: email))
    }

    // MARK: Debug UI tour

    #if DEBUG
    private var holdingForTour = false

    /// Puts the Convert window in a made-up state.
    func showForTour(_ state: ConversionState, icon: NSImage? = nil) {
        holdingForTour = true
        generation += 1
        conversion = state
        sourceIcon = state.source.map { ($0.value, icon) }
    }
    #endif
}
