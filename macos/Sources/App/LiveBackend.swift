import AppKit
import Combine
import UserNotifications

/// What the windows need from the rest of the app: the commands.rs surface.
/// `LiveBackend` runs it on the core, the license and persist; the Debug UI
/// tour stands in made-up answers so it never touches real state.
@MainActor
protocol AppBackend: AnyObject {
    var license: LicenseStatus { get }
    /// Calls `changed` with each new license status.
    func observeLicense(_ changed: @escaping (LicenseStatus) -> Void)
    /// lib.rs's setup, once the app has finished launching.
    func launch(_ model: AppModel)
    /// First-launch setup has been finished, or skipped for an existing user.
    var setupDone: Bool { get set }

    func acceptStoreInstall(id: String, name: String?)
    func takeStoreRequest() -> InstallRequest?
    func removeFromStore(id: String, restart: Bool)
    /// The name of what `removeFromStore` would remove, or nil when it would
    /// remove nothing.
    func storeRemovalName(id: String) -> String?

    func convert(source: String) async throws -> ConvertResult
    func cancel()
    func logLines() -> [String]
    func sourceIcon(path: String) async -> Data?
    /// A store extension's icon from its listing, before it's downloaded.
    func storeIcon(id: String) async -> Data?

    func installed() async throws -> [InstalledAddon]
    func removeAddon(_ id: String, restart: Bool) async throws
    func updateAddon(_ id: String) async throws

    func firefoxSetup() async throws -> FirefoxSetup
    /// Whether macOS still keeps Firefox's profiles from Lavaduct.
    func needsDiskAccess() async -> Bool
    func setSettings(firefox: String??, profile: String??, autoUpdate: Bool?) throws

    func agentStatus() async -> AgentStatus
    func agentRestart() async throws
    func engineStatus() async -> EngineStatus
    func engineUpdate() async throws
    /// The engine version a report names, without asking npm.
    func engineVersion() -> String?

    func activate(_ key: String) async throws
    func deactivate() async
    func checkoutURL(tier: LicenseTier, source: CheckoutSource, installed: Int) -> URL?

    func buttonStatus() async throws -> ButtonStatus
    func installButton() async throws -> ButtonStatus
    func removeButton(restart: Bool) async throws -> ButtonStatus
    func openStore() async throws

    /// Files a problem report through the relay.
    func sendReport(_ payload: ProblemReport.Payload) async throws
}

/// The core's link to the app: progress, notifications and the license.
final class AppHost: CoreHost, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _model: AppModel?
    private var _plan: FreePlan?

    func attach(model: AppModel?, plan: FreePlan) {
        lock.withLock {
            if let model { _model = model }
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
        LiveBackend.notify(title: "Couldn't update \(name)",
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

/// The real thing: the core, persist, the license and the free plan.
@MainActor
final class LiveBackend: AppBackend {
    let core: Core
    let button: ButtonFiles
    let inbox = StoreInbox()
    let plan: FreePlan
    private let host: AppHost
    private let licenses = LicenseManager.shared
    private var licenseWatch: AnyCancellable?
    private var warningObserver: NSObjectProtocol?

    init() {
        let paths = Paths.platform()
        let runtime = Runtime.locate()
        let engine = EngineUpdater(dir: paths.cliDir, runtime: runtime)
        host = AppHost()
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
        host.attach(model: nil, plan: plan)
    }

    var license: LicenseStatus { licenses.current }

    func observeLicense(_ changed: @escaping (LicenseStatus) -> Void) {
        licenseWatch = licenses.$current.receive(on: DispatchQueue.main).sink(receiveValue: changed)
    }

    func launch(_ model: AppModel) {
        host.attach(model: model, plan: plan)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        warningObserver = NotificationCenter.default.addObserver(forName: .freePlanWarning, object: nil, queue: .main) { note in
            guard let name = note.userInfo?["name"] as? String, let days = note.userInfo?["daysLeft"] as? Int else { return }
            Task { @MainActor in AppModel.shared.warning = RemovalWarning(name: name, daysLeft: days) }
        }
        let licenses = self.licenses
        plan.start(after: { await licenses.validateStoredKey() })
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
    }

    var setupDone: Bool {
        get { UserDefaults.standard.bool(forKey: "setupDone") }
        set { UserDefaults.standard.set(newValue, forKey: "setupDone") }
    }

    // MARK: Store requests

    func acceptStoreInstall(id: String, name: String?) {
        core.acceptStoreInstall(id: id)
        inbox.push(InstallRequest(id: id, name: name))
    }

    func takeStoreRequest() -> InstallRequest? { inbox.take() }

    func removeFromStore(id: String, restart: Bool) {
        let core = self.core
        Task.detached { await core.removeFromStore(id: id, restart: restart) }
    }

    func storeRemovalName(id: String) -> String? {
        core.records().first { $0.browser == .firefox && $0.storeId == id }?.name
    }

    // MARK: Converting

    func convert(source: String) async throws -> ConvertResult { try await core.convert(source: source) }
    func cancel() { core.cancel() }
    func logLines() -> [String] { core.logLines() }

    func sourceIcon(path: String) async -> Data? {
        await Task.detached { imageIcon(inspect(URL(fileURLWithPath: path))?.icon) }.value
    }

    func storeIcon(id: String) async -> Data? {
        await Task.detached { await StoreIcon.fetch(id: id) }.value
    }

    // MARK: Add-ons

    func installed() async throws -> [InstalledAddon] { try await core.installed() }
    func removeAddon(_ id: String, restart: Bool) async throws { try await core.removeAddon(id: id, restart: restart) }
    func updateAddon(_ id: String) async throws { _ = try await core.updateAddon(id: id) }

    // MARK: Firefox

    func needsDiskAccess() async -> Bool {
        await Task.detached { DiskAccess.needed() }.value
    }

    func firefoxSetup() async throws -> FirefoxSetup {
        let (installs, selected, profiles) = try await core.firefoxSetup()
        let settings = core.settings()
        let needsDiskAccess = await Task.detached { DiskAccess.needed() }.value
        return FirefoxSetup(installs: installs, selected: selected, profiles: profiles,
                            selectedProfile: resolveProfile(stored: settings.profile, in: profiles)?.path,
                            autoUpdate: settings.autoUpdate, needsDiskAccess: needsDiskAccess)
    }

    func setSettings(firefox: String??, profile: String??, autoUpdate: Bool?) throws {
        try core.setSettings(firefox: firefox, profile: profile, autoUpdate: autoUpdate)
    }

    // MARK: Agent and engine

    func agentStatus() async -> AgentStatus {
        let status = try? await core.persist.status()
        let (installed, viaduct) = await Task.detached { (Agent.installed(), Agent.viaductRunning()) }.value
        let lastError = viaduct ? Agent.viaductKeepsAddons : status?.profiles.lazy.compactMap(\.lastError).first
        return AgentStatus(installed: installed, running: status?.agent.running ?? false, lastError: lastError)
    }

    func agentRestart() async throws {
        try await Task.detached { try Agent.restart() }.value
    }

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

    func engineVersion() -> String? {
        core.engineUpdater.flatMap { $0.script() != nil ? $0.installedVersion() : nil }
    }

    // MARK: License

    func activate(_ key: String) async throws {
        // Rust syncs the free plan whether or not the key went in.
        defer { plan.sync() }
        try await licenses.activate(key)
    }

    func deactivate() async {
        await licenses.deactivate()
        plan.sync()
    }

    func checkoutURL(tier: LicenseTier, source: CheckoutSource, installed: Int) -> URL? {
        licenses.checkoutURL(tier: tier, source: source, installed: installed)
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

    func sendReport(_ payload: ProblemReport.Payload) async throws {
        try await ReportClient().send(payload)
    }

    nonisolated static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
