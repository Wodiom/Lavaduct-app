#if DEBUG
import AppKit
import SwiftUI

/// A scripted walk through every screen and state, for the ui-board.
///
/// Launch a Debug build with `LAVADUCT_UI_TOUR=<dir>` and it skips the normal
/// launch work and runs this instead. Every step sets up one state, shows it
/// in light and then dark, and for each writes `<dir>/steps/<n>.json` naming
/// the windows to shoot, then waits for `<dir>/steps/<n>.done` from whoever
/// takes the screenshots. After the last one it writes `<dir>/steps/end` and
/// quits.
///
/// What's on screen comes from `TourBackend`: no core, no persist, no license
/// server, no agent, no network, nothing written under Application Support.
/// The app never comes forward, and the defaults the windows write along the
/// way are put back before it quits.
@MainActor
enum UITour {
    /// The made-up backend the app runs on during a tour; nil on a normal launch.
    static let backend: TourBackend? = directory == nil ? nil : TourBackend()

    /// Called from the app's initializer, before anything reads defaults.
    static func prepare() {
        guard directory != nil, !prepared else { return }
        prepared = true
        let defaults = UserDefaults.standard
        savedDefaults = defaults.persistentDomain(forName: bundleID)
        // The argument domain wins over the app's own; no window state to leave behind.
        var overlay = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        overlay["ApplePersistence"] = false
        overlay["NSQuitAlwaysKeepsWindows"] = false
        defaults.setVolatileDomain(overlay, forName: UserDefaults.argumentDomain)
        stayInBackground()
        drawWindowsAsActive()
        restoreDefaultsOnSignal()
    }

    /// Runs the tour if LAVADUCT_UI_TOUR asks for one. False on a normal launch.
    static func start() -> Bool {
        guard directory != nil else { return false }
        prepare()
        Task { await run() }
        return true
    }

    // MARK: - Setup

    private nonisolated static let directory: URL? = {
        guard let path = ProcessInfo.processInfo.environment["LAVADUCT_UI_TOUR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()

    private static var stepsDir: URL { directory!.appendingPathComponent("steps", isDirectory: true) }
    private static let bundleID = Bundle.main.bundleIdentifier ?? Paths.identifier
    private static var savedDefaults: [String: Any]?
    private static var prepared = false
    private static var stepCount = 0
    private static var signalSources: [DispatchSourceSignal] = []

    private static var model: AppModel { .shared }
    private static var data: TourBackend { backend! }

    private static func restoreDefaults() {
        let defaults = UserDefaults.standard
        if let savedDefaults {
            defaults.setPersistentDomain(savedDefaults, forName: bundleID)
        } else {
            defaults.removePersistentDomain(forName: bundleID)
        }
        CFPreferencesAppSynchronize(bundleID as CFString)
    }

    /// Killed partway, the tour still leaves the real defaults as it found them.
    private static func restoreDefaultsOnSignal() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                Task { @MainActor in
                    restoreDefaults()
                    exit(1)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Settings and a few other paths bring the app forward. During the tour
    /// that would pull focus away from whatever the user is doing.
    private static func stayInBackground() {
        let app: AnyClass = NSApplication.self
        let ignoringOtherApps: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let plain: @convention(block) (AnyObject) -> Void = { _ in }
        if let method = class_getInstanceMethod(app, NSSelectorFromString("activateIgnoringOtherApps:")) {
            method_setImplementation(method, imp_implementationWithBlock(ignoringOtherApps))
        }
        if let method = class_getInstanceMethod(app, NSSelectorFromString("activate")) {
            method_setImplementation(method, imp_implementationWithBlock(plain))
        }
    }

    /// The app stays in the background, so its windows would otherwise be
    /// shot the way an inactive window looks: grey traffic lights, no accent
    /// on the buttons. These are AppKit's own answers to "does this window
    /// look active", private but stable for years.
    private static func drawWindowsAsActive() {
        let window: AnyClass = NSWindow.self
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        let yesForButton: @convention(block) (AnyObject, Int) -> Bool = { _, _ in true }
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance",
                     "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasMainAppearance",
                     "isKeyWindow", "isMainWindow"] {
            if let method = class_getInstanceMethod(window, NSSelectorFromString(name)) {
                method_setImplementation(method, imp_implementationWithBlock(yes))
            }
        }
        if let method = class_getInstanceMethod(window, NSSelectorFromString("_hasActiveAppearanceForStandardWindowButton:")) {
            method_setImplementation(method, imp_implementationWithBlock(yesForButton))
        }
        for name in ["_isActiveApp", "isActive"] {
            if let method = class_getInstanceMethod(NSApplication.self, NSSelectorFromString(name)) {
                method_setImplementation(method, imp_implementationWithBlock(yes))
            }
        }
    }

    // MARK: - Running

    private struct TourError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func run() async {
        var finished = false
        do {
            try FileManager.default.createDirectory(at: stepsDir, withIntermediateDirectories: true)
            try await walk()
            finished = true
        } catch {
            NSLog("UI tour stopped: %@", String(describing: error))
        }
        for window in NSApp.windows where window.isVisible {
            closeSheets(of: window)
            window.orderOut(nil)
        }
        restoreDefaults()
        if finished {
            FileManager.default.createFile(atPath: stepsDir.appendingPathComponent("end").path, contents: Data())
        }
        exit(0)
    }

    private static func walk() async throws {
        Updater.shared.showForTour(available: nil)
        let main = try await mainWindow()
        try await setup(main)
        try await convertWindow(main)
        try await paywall(main)
        try await storeLink(main)
        try await addonSheet(main)
        try await reportSheet(main)
        try await settingsGeneral()
        try await settingsLicense()
        try await settingsExtensions()
    }

    // MARK: - Convert window

    private static func convertWindow(_ main: NSWindow) async throws {
        try await showMain(main, "empty-first-launch", "Empty, first launch: 2 free conversions") {
            data.reset(installed: [], license: .free(2))
        }
        try await showMain(main, "dragging", "A file dragged over the card") {
            data.reset(installed: [], license: .free(2))
            model.dragging = true
        }
        try await showMain(main, "preparing", "Getting Lavaduct ready (engine downloads once)") {
            data.reset(installed: [], license: .free(2))
            model.showForTour(ConversionState(preparing: true))
        }
        try await showMain(main, "empty", "Empty, with recently converted") {
            data.reset(license: .free(1))
        }
        try await showMain(main, "source-file", "A .crx picked, with its icon") {
            data.reset(license: .free(1))
            model.showForTour(ConversionState(source: Sample.picked.fileSource), icon: Sample.picked.icon)
        }
        try await showMain(main, "source-store", "A Chrome Web Store link pasted, with the listing's icon") {
            data.reset(license: .free(1))
            model.showForTour(ConversionState(source: Sample.picked.storeSource), icon: Sample.picked.icon)
        }
        try await showMain(main, "no-firefox", "Source picked, Firefox not installed") {
            data.reset(license: .free(1))
            data.setup = Fixtures.setup(installs: [])
            model.showForTour(ConversionState(source: Sample.picked.fileSource), icon: Sample.picked.icon)
        }
        let running: [(String, String, ConvertSource, Stage?, Double, ConvertPhase)] = [
            ("converting-unpacking", "Converting: unpacking a file", Sample.picked.fileSource, nil, 0.05, .converting),
            ("converting-downloading", "Converting: downloading from the store", Sample.picked.storeSource, .downloading, 0.05, .converting),
            ("converting-converting", "Converting: converting for Firefox", Sample.picked.fileSource, .converting, 3.0 / 7, .converting),
            ("converting-installing", "Converting: adding to Firefox (Cancel off)", Sample.picked.fileSource, .installing, 6.0 / 7, .converting),
            ("converting-finishing", "Converting: finishing up", Sample.picked.fileSource, .done, 1, .finishing),
        ]
        for (state, title, source, stage, fraction, phase) in running {
            try await showMain(main, state, title, settle: 1500) {
                data.reset(license: .free(1))
                model.showForTour(ConversionState(phase: phase, source: source, stage: stage, fraction: fraction),
                                  icon: Sample.picked.icon)
            }
        }
        try await showMain(main, "done", "Installed in Firefox") {
            data.reset(license: .free(0))
            model.showForTour(ConversionState(phase: .done, source: Sample.picked.fileSource, stage: .done, fraction: 1,
                                              result: Sample.picked.result(pending: false)), icon: Sample.picked.icon)
        }
        try await showMain(main, "done-pending", "Installed, arrives when Firefox opens the profile") {
            data.reset(license: .free(0))
            model.showForTour(ConversionState(phase: .done, source: Sample.picked.fileSource, stage: .done, fraction: 1,
                                              result: Sample.picked.result(pending: true)), icon: Sample.picked.icon)
        }
        try await showMain(main, "failed", "Failed while converting, with Copy log") {
            data.reset(license: .free(1))
            data.log = Fixtures.failureLog
            model.showForTour(ConversionState(phase: .failed, source: Sample.picked.fileSource, stage: .converting,
                                              fraction: 3.0 / 7, error: CoreText.stoppedPartway), icon: Sample.picked.icon)
        }
        try await showMain(main, "failed-no-log", "Failed before anything ran, no log") {
            data.reset(license: .free(1))
            model.showForTour(ConversionState(phase: .failed, source: Sample.picked.storeSource,
                                              error: CoreText.storeUnreachable))
        }
        try await showMain(main, "removal-banner", "Free plan: the next removal, 3 days out") {
            data.reset(installed: Fixtures.installed(freePlan: true, soon: true), license: .free(0))
        }
        try await showMain(main, "licensed", "Licensed: no badge, no removals") {
            data.reset(installed: Fixtures.installed(freePlan: false), license: .firefox)
        }
    }

    // MARK: - Setup

    private static func setup(_ main: NSWindow) async throws {
        try await setupStep(main, "firefox", "First launch: Install Firefox open") {
            data.setup = Fixtures.setup(installs: [])
            model.flow.showForTour(.firefox)
        }
        try await setupStep(main, "disk-access", "Full Disk Access open (no Later)") {
            data.setup.needsDiskAccess = true
            model.flow.showForTour(.diskAccess)
        }
        try await setupStep(main, "store-button", "Add to Firefox button open") {
            model.flow.showForTour(.firefoxStoreButton)
        }
        try await setupStep(main, "license", "Activate a license open, key field focused") {
            data.button = ButtonStatus(state: .on, arrivalNote: nil)
            model.flow.showForTour(.license)
        }
        try await setupStep(main, "welcome", "Welcome screen") {
            data.button = ButtonStatus(state: .on, arrivalNote: nil)
            model.flow.showForTour(nil)
        }
        try await setupStep(main, "disk-access-again", "Came back: Full Disk Access went missing later", installed: true) {
            // The recheck finds it missing and brings setup back by itself.
            data.setup.needsDiskAccess = true
        }
    }

    /// Setup over the main window in one state. A fresh install unless `installed`.
    private static func setupStep(_ main: NSWindow, _ state: String, _ title: String, installed: Bool = false,
                                  _ configure: () -> Void) async throws {
        await baseline()
        if installed {
            data.reset(license: .free(1))
        } else {
            data.reset(installed: [], license: .free(2))
        }
        configure()
        model.reload()
        guard await waitUntil({ model.flow.isActive }) else { throw TourError("Setup/\(state) never showed up") }
        await pause(800)
        try await shoot("Setup", state, title, [main])
    }

    // MARK: - Sheets

    private static func paywall(_ main: NSWindow) async throws {
        try await over(main, "Paywall", "free-left", "Paywall opened with a free conversion left",
                       present: { data.reset(license: .free(1)); model.paywall = true },
                       dismiss: { model.paywall = false })
        try await over(main, "Paywall", "none-left", "Paywall after the free conversions are spent",
                       present: { data.reset(license: .free(0)); model.paywall = true },
                       dismiss: { model.paywall = false })
        try await over(main, "Paywall", "key-refused", "Paywall, a key the server doesn't know",
                       present: { data.reset(license: .free(0)); model.paywall = true },
                       cue: "paywall.tryKey",
                       dismiss: { model.paywall = false })
    }

    private static func storeLink(_ main: NSWindow) async throws {
        try await over(main, "Alerts", "store-link", "Install link from outside the store page",
                       present: {
                           model.linkQuestion = .init(request: .install(id: "eimadpbcbfnmbkopoojfekhnkhdbieeh", name: "Dark Reader"),
                                                      name: "Dark Reader")
                       },
                       dismiss: { model.linkQuestion = nil })
    }

    private static func addonSheet(_ main: NSWindow) async throws {
        let free = Fixtures.installed(freePlan: true)
        try await over(main, "Add-on sheet", "free-plan", "An add-on on the free plan",
                       present: { data.reset(installed: free, license: .free(0)); model.openAddon = free[0].id },
                       dismiss: { model.openAddon = nil })
        let kept = Fixtures.installed(freePlan: false)
        try await over(main, "Add-on sheet", "licensed", "An add-on kept by a license",
                       present: { data.reset(installed: kept, license: .firefox); model.openAddon = kept[2].id },
                       dismiss: { model.openAddon = nil })
        try await over(main, "Add-on sheet", "remove-needs-restart", "Remove refused: Firefox has to restart",
                       present: { data.reset(installed: kept, license: .firefox); model.openAddon = kept[2].id },
                       cue: "addon.remove", nested: true,
                       dismiss: { model.openAddon = nil })
        try await over(main, "Add-on sheet", "update-failed", "Update failed",
                       present: {
                           data.reset(installed: kept, license: .firefox)
                           data.updateError = CoreText.storeUnreachable
                           model.openAddon = kept[2].id
                       },
                       cue: "addon.update", nested: true,
                       dismiss: { model.openAddon = nil })
    }

    private static func reportSheet(_ main: NSWindow) async throws {
        let failed: () -> Void = {
            data.reset(license: .free(1))
            data.log = Fixtures.failureLog
            model.showForTour(ConversionState(phase: .failed, source: Sample.picked.fileSource, stage: .converting,
                                              fraction: 3.0 / 7, error: CoreText.stoppedPartway), icon: Sample.picked.icon)
        }
        try await report("conversion-failure", "Convert window → Report this issue, details open",
                         open: "convert.report", cues: ["report.details"]) { failed(); return main }
        let kept = Fixtures.installed(freePlan: false)
        try await report("converted-but-broken", "Add-on sheet → Report a Problem, filled in",
                         open: "addon.report", over: 1, cues: ["report.fill"]) {
            data.reset(installed: kept, license: .firefox)
            model.openAddon = kept[2].id
            return main
        }
        let outcomes: [(String, String, TourBackend.ReportOutcome)] = [
            ("sending", "Sending", .hang),
            ("sent", "Sent, with an email", .sent),
            ("rejected", "The relay turned it away and said why", .rejected("Too many reports. Try again in a minute.")),
            ("unreachable", "No answer: Open on GitHub Instead", .unreachable),
        ]
        for (state, title, outcome) in outcomes {
            try await report(state, title, open: "convert.report", cues: ["report.fill", "report.send"],
                             outcome: outcome) { failed(); return main }
        }
        try await report("bug", "Settings → Support → Report a Bug, details open",
                         open: "support.report", cues: ["report.details"]) {
            data.reset(license: .free(1))
            data.log = Fixtures.failureLog
            data.agent = AgentStatus(installed: true, running: false, lastError: Agent.notInstalled)
            let window = try await settingsWindow(.general)
            model.reload()
            model.refreshSettings()
            return window
        }
    }

    /// The report sheet over `window` (on top of `over` sheets already there),
    /// opened by the `open` cue, then put in a state by `cues`.
    private static func report(_ state: String, _ title: String, open: String, over depth: Int = 0,
                               cues: [String], outcome: TourBackend.ReportOutcome = .sent,
                               present: () async throws -> NSWindow) async throws {
        await baseline()
        let window = try await present()
        data.reportOutcome = outcome
        model.reload()
        guard await waitUntil({ sheetDepth(window) == depth }) else { throw TourError("Report sheet/\(state): no \(depth) sheet under it") }
        await pause(700)
        cue(open)
        guard await waitUntil({ sheetDepth(window) == depth + 1 }) else { throw TourError("Report sheet/\(state) never showed up") }
        await pause(500)
        for name in cues {
            cue(name)
            await pause(400)
        }
        await pause(400)
        try await shoot("Report sheet", state, title, [window])
        cue("report.close")
        await waitUntil(timeout: 2000) { sheetDepth(window) == depth }
        model.openAddon = nil
        await waitUntil(timeout: 2000) { window.attachedSheet == nil }
        closeSheets(of: window)
        await pause(300)
    }

    private static func sheetDepth(_ window: NSWindow) -> Int {
        var depth = 0
        var sheet = window.attachedSheet
        while let next = sheet {
            depth += 1
            sheet = next.attachedSheet
        }
        return depth
    }

    // MARK: - Settings

    private static func settingsGeneral() async throws {
        try await settings(.general, "update-available", "App and engine updates available, agent running") {
            data.reset(license: .free(1))
            Updater.shared.showForTour(available: Fixtures.appUpdate)
        }
        try await settings(.general, "checking-up-to-date", "Checked: up to date") {
            data.reset(license: .free(1))
            data.engine = Fixtures.engine(latest: true)
            Updater.shared.showForTour(available: nil)
        } cue: { cue("appUpdate.check") }
        try await settings(.general, "downloading", "Update Now: downloading") {
            data.reset(license: .free(1))
            Updater.shared.showForTour(available: Fixtures.appUpdate)
        } cue: { cue("appUpdate.install") }
        try await settings(.general, "agent-not-running", "Agent not running") {
            data.reset(license: .free(1))
            data.engine = Fixtures.engine(latest: true)
            data.agent = AgentStatus(installed: true, running: false, lastError: nil)
        }
        try await settings(.general, "agent-not-installed", "Agent not installed, Viaduct still running it") {
            data.reset(license: .free(1))
            data.engine = Fixtures.engine(latest: true)
            data.agent = AgentStatus(installed: false, running: false, lastError: Agent.viaductKeepsAddons)
        }
        try await settings(.general, "agent-restart-failed", "Restart Agent failed", alert: true) {
            data.reset(license: .free(1))
            data.engine = Fixtures.engine(latest: true)
            data.agent = AgentStatus(installed: false, running: false, lastError: nil)
            data.agentError = Agent.notInstalled
        } cue: { cue("agent.restart") }
        try await settings(.general, "nothing-installed", "Nothing converted yet: no agent card") {
            data.reset(installed: [], license: .free(2))
            data.engine = EngineStatus(installed: nil, latest: "0.1.8", usable: false)
            data.agent = AgentStatus(installed: false, running: false, lastError: nil)
        }
    }

    private static func settingsLicense() async throws {
        try await settings(.license, "free", "Free plan: key field and Buy a License") {
            data.reset(license: .free(1))
        }
        try await settings(.license, "firefox-active", "Firefox license active") {
            data.reset(installed: Fixtures.installed(freePlan: false), license: .firefox)
        }
        try await settings(.license, "problem", "The launch check dropped a key") {
            data.reset(license: .problem)
        }
        try await settings(.license, "activation-not-freed", "Removed offline: Manage Activations") {
            data.reset(license: .notFreed)
        }
        try await settings(.license, "key-refused", "A key the server doesn't know") {
            data.reset(license: .free(1))
        } cue: { cue("license.tryKey") }
        try await settings(.license, "remove-confirm", "Remove the license?", alert: true) {
            data.reset(installed: Fixtures.installed(freePlan: false), license: .firefox)
        } cue: { cue("license.confirmRemove") }
    }

    private static func settingsExtensions() async throws {
        try await settings(.extensions, "unlicensed", "Button off, weekly updates locked, two Firefoxes") {
            data.reset(license: .free(1))
            data.button = ButtonStatus(state: .off, arrivalNote: nil)
        }
        try await settings(.extensions, "licensed", "Button on, arriving later; weekly updates on") {
            data.reset(installed: Fixtures.installed(freePlan: false), license: .firefox)
            data.button = ButtonStatus(state: .on, arrivalNote: arrivalNote(waitingFor: "work"))
            data.setup.autoUpdate = true
        }
        try await settings(.extensions, "no-firefox", "Firefox not installed") {
            data.reset(installed: [], license: .free(2))
            data.setup = Fixtures.setup(installs: [])
            data.button = ButtonStatus(state: .noFirefox, arrivalNote: nil)
        }
        try await settings(.extensions, "one-firefox", "One Firefox, one profile, button on") {
            data.reset(license: .firefox)
            data.setup = Fixtures.setup(installs: [Fixtures.release], profiles: [Fixtures.defaultProfile])
            data.button = ButtonStatus(state: .on, arrivalNote: nil)
        }
        try await settings(.extensions, "button-remove-restart", "Removing the button needs a Firefox restart", alert: true) {
            data.reset(license: .firefox)
            data.button = ButtonStatus(state: .on, arrivalNote: nil)
        } cue: { cue("button.remove") }
        try await settings(.extensions, "remove-needs-restart", "Removing an add-on needs a Firefox restart", alert: true) {
            data.reset(license: .free(1))
        } cue: { cue("installed.remove") }
    }

    // MARK: - Steps

    /// One state of the Convert window, nothing over it.
    private static func showMain(_ main: NSWindow, _ state: String, _ title: String, settle: Int = 600,
                             _ configure: () -> Void) async throws {
        await baseline()
        configure()
        model.reload()
        await pause(settle)
        try await shoot("Convert window", state, title, [main])
    }

    /// A sheet on the main window, and, `nested`, the alert a cue puts over it.
    private static func over(_ main: NSWindow, _ group: String, _ state: String, _ title: String,
                             present: () -> Void, cue name: String? = nil, nested: Bool = false,
                             dismiss: () -> Void) async throws {
        await baseline()
        present()
        model.reload()
        guard await waitUntil({ main.attachedSheet != nil }) else { throw TourError("\(group)/\(state) never showed up") }
        await pause(500)
        if let name {
            cue(name)
            if nested {
                guard await waitUntil({ main.attachedSheet?.attachedSheet != nil }) else {
                    throw TourError("\(group)/\(state): the alert never showed up")
                }
            }
            await pause(600)
        }
        try await shoot(group, state, title, [main])
        // The alert first, then the sheet the way the app closes it.
        if nested, let alert = main.attachedSheet?.attachedSheet { alert.sheetParent?.endSheet(alert) }
        dismiss()
        await waitUntil(timeout: 2000) { main.attachedSheet == nil }
        closeSheets(of: main)
        await pause(300)
    }

    /// A Settings page in one state, and the alert a cue brings up over it.
    private static func settings(_ tab: SettingsTab, _ state: String, _ title: String, alert: Bool = false,
                                 _ configure: () -> Void, cue: (() -> Void)? = nil) async throws {
        await baseline()
        configure()
        let window = try await settingsWindow(tab)
        model.reload()
        model.refreshSettings()
        await pause(700)
        if let cue {
            cue()
            if alert {
                guard await waitUntil({ window.attachedSheet != nil }) else { throw TourError("settings/\(state): the alert never showed up") }
            }
            await pause(700)
        }
        try await shoot("Settings · \(tab.title)", state, title, [window])
        closeSheets(of: window)
        await pause(200)
    }

    private static func cue(_ name: String) {
        NotificationCenter.default.post(name: .tourCue, object: name)
    }

    /// Back to an empty Convert window with nothing over it.
    private static func baseline() async {
        // Each state is built in light, the theme shot first, so controls made
        // under the last step's dark don't keep it.
        setAppearance(.aqua)
        model.paywall = false
        model.openAddon = nil
        model.dragging = false
        model.warning = nil
        model.showForTour(ConversionState())
        model.flow.endForTour()
        for window in NSApp.windows { closeSheets(of: window) }
    }

    private static func closeSheets(of window: NSWindow) {
        while let sheet = deepestSheet(of: window) {
            sheet.sheetParent?.endSheet(sheet)
        }
    }

    private static func deepestSheet(of window: NSWindow) -> NSWindow? {
        var sheet = window.attachedSheet
        while let next = sheet?.attachedSheet { sheet = next }
        return sheet
    }

    /// Shows the current state in light and then dark, handing each to the
    /// shooter and waiting until it has its screenshots.
    private static func shoot(_ group: String, _ state: String, _ title: String, _ windows: [NSWindow]) async throws {
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            setAppearance(appearance)
            await pause(400)
            stepCount += 1
            let step: [String: Any] = [
                "id": "\(group)/\(state)/\(theme)",
                "group": group,
                "title": title,
                "state": state,
                "theme": theme,
                "windowNumbers": windows.map(\.windowNumber),
                "scale": windows.first?.backingScaleFactor ?? 2,
            ]
            let file = stepsDir.appendingPathComponent("\(stepCount).json")
            let partial = stepsDir.appendingPathComponent(".\(stepCount).json.partial")
            try JSONSerialization.data(withJSONObject: step, options: [.prettyPrinted, .sortedKeys]).write(to: partial)
            guard rename(partial.path, file.path) == 0 else { throw TourError("couldn't write \(file.path)") }
            let done = stepsDir.appendingPathComponent("\(stepCount).done").path
            guard await waitUntil(timeout: 120_000, { FileManager.default.fileExists(atPath: done) }) else {
                throw TourError("no screenshots came for step \(stepCount) (\(group)/\(state)/\(theme))")
            }
        }
    }

    /// The app and every window, spinners and other system-drawn controls included.
    private static func setAppearance(_ name: NSAppearance.Name) {
        NSApp.appearance = NSAppearance(named: name)
        for window in NSApp.windows { window.appearance = NSAppearance(named: name) }
    }

    private static func mainWindow() async throws -> NSWindow {
        func find() -> NSWindow? {
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
        }
        if !(await waitUntil(timeout: 3000) { find() != nil }) {
            MainWindow.openAction?(id: "main")
            await waitUntil { find() != nil }
        }
        guard let main = find() else { throw TourError("the main window never opened") }
        main.isRestorable = false
        // Tall enough for the recent list under the card.
        main.setContentSize(NSSize(width: 540, height: 760))
        return main
    }

    private static func settingsWindow(_ tab: SettingsTab) async throws -> NSWindow {
        SettingsWindowController.show(tab)
        func find() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == "settings" && $0.isVisible } }
        guard await waitUntil({ find() != nil }), let window = find() else { throw TourError("Settings never opened") }
        window.isRestorable = false
        window.setContentSize(NSSize(width: 720, height: 580))
        return window
    }

    private static func pause(_ milliseconds: Int) async {
        try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
    }

    @discardableResult
    private static func waitUntil(timeout milliseconds: Int = 5000, _ condition: () -> Bool) async -> Bool {
        var waited = 0
        while !condition() {
            guard waited < milliseconds else { return false }
            await pause(50)
            waited += 50
        }
        return true
    }
}

// MARK: - Made-up backend

/// The answers the windows get during the tour. Every call stays in memory.
@MainActor
final class TourBackend: AppBackend {
    var license: LicenseStatus = .free(2) { didSet { licenseChanged?(license) } }
    var installedList: [InstalledAddon] = []
    var setup = Fixtures.setup()
    var agent = AgentStatus(installed: true, running: true, lastError: nil)
    var engine = Fixtures.engine(latest: false)
    var button = ButtonStatus(state: .off, arrivalNote: nil)
    var log: [String] = []
    var updateError: String?
    var agentError: String?
    var reportOutcome = ReportOutcome.sent
    private var licenseChanged: ((LicenseStatus) -> Void)?

    /// Every fixture back to its default, then the ones a step names.
    func reset(installed: [InstalledAddon] = Fixtures.installed(freePlan: true), license: LicenseStatus) {
        installedList = installed
        self.license = license
        setup = Fixtures.setup()
        agent = AgentStatus(installed: true, running: true, lastError: nil)
        engine = Fixtures.engine(latest: false)
        button = ButtonStatus(state: .off, arrivalNote: nil)
        log = []
        updateError = nil
        agentError = nil
        reportOutcome = .sent
        Updater.shared.showForTour(available: nil)
    }

    func observeLicense(_ changed: @escaping (LicenseStatus) -> Void) { licenseChanged = changed }
    func launch(_ model: AppModel) {}
    var setupDone = true

    func acceptStoreInstall(id: String, name: String?) {}
    func takeStoreRequest() -> InstallRequest? { nil }
    func removeFromStore(id: String, restart: Bool) {}
    func storeRemovalName(id: String) -> String? { nil }

    func convert(source: String) async throws -> ConvertResult { throw UserError(CoreText.cancelled) }
    func cancel() {}
    func logLines() -> [String] { log }
    func sourceIcon(path: String) async -> Data? { Sample.picked.icon.png }
    func storeIcon(id: String) async -> Data? { Sample.picked.icon.png }

    func installed() async throws -> [InstalledAddon] { installedList }
    func removeAddon(_ id: String, restart: Bool) async throws { throw UserError(restartNotice) }
    func updateAddon(_ id: String) async throws { throw UserError(updateError ?? CoreText.storeUnreachable) }

    func firefoxSetup() async throws -> FirefoxSetup { setup }
    func needsDiskAccess() async -> Bool { setup.needsDiskAccess }
    func setSettings(firefox: String??, profile: String??, autoUpdate: Bool?) throws {
        if let autoUpdate { setup.autoUpdate = autoUpdate }
        if case .some(let profile) = profile { setup.selectedProfile = profile }
        if case .some(let firefox) = firefox { setup.selected = firefox }
    }

    func agentStatus() async -> AgentStatus { agent }
    func agentRestart() async throws { if let agentError { throw UserError(agentError) } }
    func engineStatus() async -> EngineStatus { engine }
    func engineUpdate() async throws {}
    func engineVersion() -> String? { engine.installed }

    func activate(_ key: String) async throws { throw LicenseError.unknownKey }
    func deactivate() async {}
    func checkoutURL(tier: LicenseTier, source: CheckoutSource, installed: Int) -> URL? { nil }

    func buttonStatus() async throws -> ButtonStatus { button }
    func installButton() async throws -> ButtonStatus { button }
    func removeButton(restart: Bool) async throws -> ButtonStatus { throw UserError(restartNotice) }
    func openStore() async throws {}

    enum ReportOutcome {
        case sent, unreachable, hang
        case rejected(String)
    }

    func sendReport(_ payload: ProblemReport.Payload) async throws {
        switch reportOutcome {
        case .sent: return
        case .unreachable: throw ReportError.unreachable
        case let .rejected(message): throw ReportError.rejected(message)
        // Stays on Sending until the tour moves on.
        case .hang: try await Task.sleep(nanoseconds: 600 * 1_000_000_000)
        }
    }
}

// MARK: - Fixtures

// The license module's wording, under names the LicenseStatus fields don't shadow.
private func badgeText(_ left: Int) -> String { freeBadge(left) }
private func paywallText(_ left: Int) -> String { paywallTitle(freeLeft: left, quota: 2) }
private func summaryText(unlimited: Bool, left: Int) -> String { summary(firefoxUnlimited: unlimited, freeLeft: left, quota: 2) }

extension LicenseStatus {
    static func free(_ left: Int) -> LicenseStatus {
        LicenseStatus(tier: nil, keyHint: nil, firefoxUnlimited: false, problem: nil, portalURL: nil,
                      freeLeft: left, freeQuota: 2, freeBadge: badgeText(left),
                      paywallTitle: paywallText(left), summary: summaryText(unlimited: false, left: left))
    }

    static func licensed(_ tier: LicenseTier) -> LicenseStatus {
        LicenseStatus(tier: tier, keyHint: "7Q2XKA", firefoxUnlimited: true, problem: nil, portalURL: nil,
                      freeLeft: 2, freeQuota: 2, freeBadge: nil,
                      paywallTitle: paywallText(2), summary: summaryText(unlimited: true, left: 2))
    }

    static var firefox: LicenseStatus { licensed(.firefox) }

    static var problem: LicenseStatus {
        var status = free(0)
        status.problem = "Your Firefox license key no longer works on this computer. The license key was revoked."
        return status
    }

    static var notFreed: LicenseStatus {
        var status = free(1)
        status.problem = activationNotFreed
        status.portalURL = URL(string: "https://polar.sh/magicelklabs/portal")
        return status
    }
}

/// A made-up extension: its name, version and an icon in its colors.
struct Sample {
    let name: String
    let version: String
    let chromeId: String
    let symbol: String
    let colors: (NSColor, NSColor)

    static let picked = Sample(name: "Return YouTube Dislike", version: "3.0.0.18", chromeId: "gebbhagfogifgggkldgodflihgfeippi",
                               symbol: "hand.thumbsdown.fill",
                               colors: (NSColor(red: 0.95, green: 0.27, blue: 0.27, alpha: 1), NSColor(red: 0.74, green: 0.07, blue: 0.13, alpha: 1)))
    static let raindrop = Sample(name: "Raindrop.io", version: "6.6.43", chromeId: "ldgfbffkinooeloadekpmfoklnobpien",
                                 symbol: "drop.fill",
                                 colors: (NSColor(red: 0.20, green: 0.62, blue: 0.98, alpha: 1), NSColor(red: 0.10, green: 0.36, blue: 0.85, alpha: 1)))
    static let momentum = Sample(name: "Momentum", version: "2.32.1", chromeId: "laookkfknpbbblfpciffpaejjkokdgca",
                                 symbol: "sun.max.fill",
                                 colors: (NSColor(red: 0.99, green: 0.66, blue: 0.24, alpha: 1), NSColor(red: 0.93, green: 0.40, blue: 0.16, alpha: 1)))
    static let darkReader = Sample(name: "Dark Reader", version: "4.9.99", chromeId: "eimadpbcbfnmbkopoojfekhnkhdbieeh",
                                   symbol: "moon.fill",
                                   colors: (NSColor(red: 0.29, green: 0.33, blue: 0.40, alpha: 1), NSColor(red: 0.13, green: 0.15, blue: 0.19, alpha: 1)))
    static let json = Sample(name: "JSON Formatter", version: "0.7.1", chromeId: "bcjindcccaagfpapjjmafapmmgkkhgoa",
                             symbol: "curlybraces",
                             colors: (NSColor(red: 0.58, green: 0.38, blue: 0.96, alpha: 1), NSColor(red: 0.38, green: 0.19, blue: 0.78, alpha: 1)))

    var fileSource: ConvertSource {
        ConvertSource(value: "/Users/you/Downloads/\(name).crx", name: name, fromStore: false)
    }

    var storeSource: ConvertSource {
        let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
        return ConvertSource(value: "https://chromewebstore.google.com/detail/\(slug)/\(chromeId)", name: name, fromStore: true)
    }

    func result(pending: Bool) -> ConvertResult {
        ConvertResult(id: "\(chromeId)@lavaduct", name: name, version: version, pending: pending,
                      arrivalNote: pending ? arrivalNote(waitingFor: "work") : nil, icon: icon.png)
    }

    /// A stand-in for the extension's own icon: its color, its glyph.
    var icon: NSImage {
        let (top, bottom) = colors
        let symbol = symbol
        return NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 6, dy: 6), xRadius: 28, yRadius: 28)
            NSGradient(starting: top, ending: bottom)?.draw(in: tile, angle: -90)
            let config = NSImage.SymbolConfiguration(pointSize: 58, weight: .semibold).applying(.init(paletteColors: [.white]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let size = glyph.size
                glyph.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            }
            return true
        }
    }
}

extension NSImage {
    var png: Data? {
        guard let tiff = tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

enum Fixtures {
    static let profilesDir = "/Users/you/Library/Application Support/Firefox/Profiles"
    static let defaultProfile = FirefoxProfile(name: "default-release", path: "\(profilesDir)/x8k2p1qe.default-release",
                                               isDefault: true, inUse: true)
    static let workProfile = FirefoxProfile(name: "work", path: "\(profilesDir)/a91bc7d2.work", isDefault: false, inUse: false)
    static let release = FirefoxInstall(channel: "release", version: "146.0.1", path: "/Applications/Firefox.app/Contents/MacOS/firefox")
    static let nightly = FirefoxInstall(channel: "nightly", version: "148.0a1",
                                        path: "/Applications/Firefox Nightly.app/Contents/MacOS/firefox")

    static func setup(installs: [FirefoxInstall] = [release, nightly],
                      profiles: [FirefoxProfile] = [defaultProfile, workProfile]) -> FirefoxSetup {
        FirefoxSetup(installs: installs, selected: installs.first?.path, profiles: installs.isEmpty ? [] : profiles,
                     selectedProfile: installs.isEmpty ? nil : profiles.first?.path, autoUpdate: false, needsDiskAccess: false)
    }

    static func engine(latest: Bool) -> EngineStatus {
        EngineStatus(installed: latest ? "0.1.8" : "0.1.6", latest: "0.1.8", usable: true)
    }

    static let appUpdate = AppUpdate(version: "0.2.0", currentVersion: Updater.currentVersion,
                                     notes: "Faster store installs and a fix for Firefox Nightly profiles.", date: nil)

    /// The add-ons persist keeps. On the free plan they carry removal dates;
    /// `soon` puts the first one three days out, for the banner.
    static func installed(freePlan: Bool, soon: Bool = false) -> [InstalledAddon] {
        let now = Date()
        func addon(_ sample: Sample, profile: FirefoxProfile, loaded hoursAgo: Double?, removesIn days: Double?) -> InstalledAddon {
            InstalledAddon(id: "\(sample.chromeId)@lavaduct", name: sample.name, version: sample.version,
                           profilePath: profile.path, lastLoad: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) },
                           removesAt: freePlan ? days.map { now.addingTimeInterval($0 * 86_400) } : nil,
                           icon: sample.icon.png)
        }
        return [
            addon(.raindrop, profile: defaultProfile, loaded: 4, removesIn: soon ? 2.4 : 5.6),
            addon(.momentum, profile: defaultProfile, loaded: 4, removesIn: 6.5),
            addon(.darkReader, profile: workProfile, loaded: 50, removesIn: nil),
            addon(.json, profile: defaultProfile, loaded: nil, removesIn: nil),
        ]
    }

    static var failureLog: [String] {
        let sample = Sample.picked
        return [
            "$ lavaduct \(NSHomeDirectory())/Downloads/\(sample.name).crx",
            "→ Extracting \(sample.name).crx",
            "✓ Loaded \"\(sample.name)\" \(sample.version) (Manifest V3)",
            "→ Staging clean copy",
            "✗ background.service_worker \"js/background.js\" is not in the package",
        ]
    }
}
#endif
