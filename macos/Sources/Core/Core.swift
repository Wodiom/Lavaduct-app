import Foundation

/// Why a conversion's engine run or install didn't finish.
enum RunError: Error, Equatable {
    case start(String)
    case cli(Int32)
    case cancelled
    case timedOut
    case nothingStaged
    case persist(PersistError)
}

/// The error as the Tauri app shows it: its own text.
private func userError(_ error: Error) -> UserError {
    error as? UserError ?? UserError(error.localizedDescription)
}

private func persistError(_ error: Error) -> PersistError {
    error as? PersistError ?? .failed(error.localizedDescription)
}

/// Converting, removing and updating add-ons, the history and the settings.
final class Core: @unchecked Sendable {
    let paths: Paths
    let persist: Persist
    private let converter: Converter
    private let host: CoreHost
    /// What the Chrome Web Store page's Add to Firefox button reads back.
    let storeStatus: StoreBoard

    private let lock = NSLock()
    private let history: History
    private var currentSettings: Settings
    /// A conversion the user started is running.
    private var userRun = false
    private var cancelToken: CancellationToken?
    private var log: [String] = []
    private var currentStoreRun: (id: String, startedAt: Int64)?
    private var currentButtonArrival: ButtonArrival?
    /// One engine run at a time: a background update and the user's
    /// conversion would race into the same output folder and persist.
    private let slot = AsyncSlot()

    init(paths: Paths, persist: Persist, converter: Converter, host: CoreHost) {
        self.paths = paths
        self.persist = persist
        self.converter = converter
        self.host = host
        storeStatus = StoreBoard(config: paths.config)
        history = History(url: paths.config.appendingPathComponent("history.json"))
        currentSettings = Settings.load(from: paths.config.appendingPathComponent("settings.json"))
    }

    /// The store extension the running conversion is for, and when it started (ms).
    var storeRun: (id: String, startedAt: Int64)? {
        get { lock.withLock { currentStoreRun } }
        set { lock.withLock { currentStoreRun = newValue } }
    }

    /// The button's last install, while it waits for Firefox to open the profile.
    var buttonArrival: ButtonArrival? {
        get { lock.withLock { currentButtonArrival } }
        set { lock.withLock { currentButtonArrival = newValue } }
    }

    /// The engine updater, when the converter is the bundled engine.
    var engineUpdater: EngineUpdater? {
        (converter as? NodeConverter)?.updater
    }

    private func withHistory<T>(_ body: (History) -> T) -> T {
        lock.withLock { body(history) }
    }

    func records() -> [ConversionRecord] {
        withHistory { $0.records }
    }

    func settings() -> Settings {
        lock.withLock { currentSettings }
    }

    /// Outer nil leaves a setting as it is; a value (nil included) sets it.
    func setSettings(firefox: String??, profile: String??, autoUpdate: Bool?) throws {
        try lock.withLock {
            if case .some(let firefox) = firefox {
                // Another Firefox has profiles of its own.
                if currentSettings.firefox != firefox { currentSettings.profile = nil }
                currentSettings.firefox = firefox
            }
            if case .some(let profile) = profile {
                currentSettings.profile = profile
            }
            if let autoUpdate {
                currentSettings.autoUpdate = autoUpdate
            }
            try currentSettings.save(to: paths.config.appendingPathComponent("settings.json"))
        }
    }

    func logLines() -> [String] {
        lock.withLock { log }
    }

    func pushLog(_ line: String) {
        lock.withLock {
            log.append(line)
            if log.count > 5000 { log.removeFirst() }
        }
    }

    // MARK: Firefox

    /// The Firefox binary: the chosen one while persist still finds it, else
    /// persist's pick, release first.
    static func chooseFirefox(stored: String?, found: [FirefoxInstall]) -> String? {
        (found.first { $0.path == stored } ?? found.first { $0.channel == "release" } ?? found.first)?.path
    }

    /// The Firefox installs, the chosen one, and its profiles.
    func firefoxSetup() async throws -> (installs: [FirefoxInstall], selected: String?, profiles: [FirefoxProfile]) {
        let stored = settings().firefox
        let found: PersistProfiles
        do { found = try await persist.profiles(firefox: nil) } catch { throw userError(error) }
        guard let chosen = Core.chooseFirefox(stored: stored, found: found.firefoxes) else {
            return (found.firefoxes, nil, [])
        }
        if Core.chooseFirefox(stored: nil, found: found.firefoxes) == chosen {
            return (found.firefoxes, chosen, found.profiles)
        }
        do {
            return (found.firefoxes, chosen, try await persist.profiles(firefox: chosen).profiles)
        } catch {
            throw userError(error)
        }
    }

    /// Where the next install goes.
    func target() async throws -> Target {
        let (_, chosen, profiles) = try await firefoxSetup()
        guard let firefox = chosen else { throw UserError(CoreText.noFirefox) }
        let stored = settings().profile
        // A profile folder Firefox doesn't list, which persist takes by path.
        var profile: FirefoxProfile?
        if let path = stored, !profiles.contains(where: { $0.path == path }), CoreFiles.isDirectory(URL(fileURLWithPath: path)) {
            profile = FirefoxProfile(name: URL(fileURLWithPath: path).lastPathComponent, path: path, isDefault: false, inUse: false)
        } else {
            profile = resolveProfile(stored: stored, in: profiles)
        }
        guard let profile else { throw UserError(noProfile) }
        let othersOpen = profiles.contains { $0.inUse && $0.path != profile.path }
        return Target(firefox: firefox,
                      profilePath: profile.path,
                      waitsForProfile: wouldStartSecondFirefox(targetInUse: profile.inUse, otherProfileInUse: othersOpen)
                          ? profile.name : nil)
    }

    // MARK: Converting

    /// Convert `input` and hand the add-on to persist. Throws `RunError`.
    func convertFirefox(input: URL, appName: String, firefox: String, profile: String?, restart: Bool, launch: Bool,
                        cancel: CancellationToken, onLine: @escaping @Sendable (String) -> Void,
                        log: (@Sendable (String) -> Void)?) async throws -> PersistResult {
        let out = outputDir(appName: appName, root: paths.cache)
        clearOutput(out)
        let ending: Ending
        do {
            ending = try await converter.run(args: convertArgs(input: input, outputDir: out), cancel: cancel, onLine: onLine)
        } catch {
            throw RunError.start(userError(error).message)
        }
        switch ending {
        case .exited(0): break
        case .exited(let code): throw RunError.cli(code)
        case .cancelled: throw RunError.cancelled
        case .timedOut: throw RunError.timedOut
        }
        guard let staged = stagedExtension(outputDir: out) else { throw RunError.nothingStaged }
        report(.installing)
        do {
            return try await persist.install(staged: staged, profile: profile, firefox: firefox,
                                             restart: restart, launch: launch, log: log)
        } catch {
            throw RunError.persist(persistError(error))
        }
    }

    /// A conversion the user started, from a store link or ID or a file.
    /// One from the Chrome Web Store also reports to the store page.
    func convert(source: String) async throws -> ConvertResult {
        let store = storeId(source).map { (id: $0, startedAt: nowMs()) }
        guard host.canConvert() else {
            if let store {
                storeStatus.set(id: store.id, status: installOutcome(.failure(UserError(CoreText.freeLimit)), startedAt: store.startedAt))
            }
            throw UserError(CoreText.freeLimit)
        }
        let started: Bool = lock.withLock {
            if userRun { return false }
            userRun = true
            return true
        }
        guard started else { throw UserError(CoreText.alreadyRunning) }
        defer { lock.withLock { userRun = false } }
        let cancel = CancellationToken()
        lock.withLock {
            cancelToken = cancel
            currentStoreRun = store
            log.removeAll()
        }
        let result: Result<ConvertResult, Error>
        do {
            result = .success(try await convertInner(source, cancel: cancel))
        } catch {
            result = .failure(userError(error))
        }
        lock.withLock {
            cancelToken = nil
            currentStoreRun = nil
        }
        if case .failure(let error) = result {
            pushLog("✗ \(error.localizedDescription)")
        }
        if let store {
            storeStatus.set(id: store.id, status: installOutcome(result, startedAt: store.startedAt))
        }
        return try result.get()
    }

    /// A conversion the user started is running.
    func converting() -> Bool {
        lock.withLock { userRun }
    }

    /// A step of the user's conversion, for the window and, for a store
    /// extension, its store page.
    private func report(_ progress: ConvertProgress) {
        host.progress(progress)
        if let run = storeRun {
            storeStatus.set(id: run.id, status: progressStatus(progress, startedAt: run.startedAt))
        }
    }

    func cancel() {
        lock.withLock { cancelToken }?.cancel()
    }

    private func convertInner(_ source: String, cancel: CancellationToken) async throws -> ConvertResult {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw UserError(CoreText.pickFirst) }
        let store = storeId(source)
        let input: URL
        if let id = store {
            report(.downloading("Downloading from the Chrome Web Store"))
            pushLog("→ Downloading \(id) from the Chrome Web Store…")
            let downloads = paths.cache.appendingPathComponent("downloads", isDirectory: true)
            input = try await untilCancelled(cancel) { try await downloadCrx(id: id, dir: downloads) }
        } else {
            let path = URL(fileURLWithPath: source)
            guard FileManager.default.fileExists(atPath: path.path) else {
                throw UserError(source.contains("://") ? CoreText.notASource : CoreText.pickFirst)
            }
            input = path
        }
        let manifest = inspect(input)
        let stem = input.deletingPathExtension().lastPathComponent
        let appName = manifest?.name ?? (stem.isEmpty || input.path == "/" ? "extension" : stem)

        if !converter.engineCurrent() {
            report(.downloading("Installing the converter"))
            pushLog("→ Installing the lavaduct engine from npm…")
        }
        let converter = self.converter
        try await untilCancelled(cancel) { [self] in
            try await converter.ensureEngine { self.pushLog($0) }
        }

        let target = try await self.target()
        // A background store update may hold the engine; wait for it.
        if !slot.tryAcquire() {
            pushLog("→ Waiting for a background update to finish…")
            guard await slot.acquire(cancel: cancel) else { throw UserError(CoreText.cancelled) }
        }
        defer { slot.release() }

        report(.unpacking)
        let args = convertArgs(input: input, outputDir: outputDir(appName: appName, root: paths.cache))
        pushLog("$ lavaduct \(args.joined(separator: " "))")
        let run = RunState()
        let onLine: @Sendable (String) -> Void = { [self] line in
            pushLog(line)
            if let reason = errorReason(line) { run.setLastError(reason) }
            if let next = CLIPhase.detect(line), run.advance(to: next) {
                report(next == .staging ? .staging : .unpacking)
            }
        }
        let persistLog: @Sendable (String) -> Void = { [self] in pushLog($0) }
        // Firefox never restarts for a conversion: one that has the profile
        // open takes the add-on at its next start.
        let result: PersistResult
        do {
            result = try await convertFirefox(input: input, appName: appName, firefox: target.firefox,
                                              profile: target.profilePath, restart: false,
                                              launch: target.waitsForProfile == nil, cancel: cancel,
                                              onLine: onLine, log: persistLog)
        } catch let error as RunError {
            let lastError = run.lastError
            switch error {
            case .start(let message): throw UserError(message)
            case .cli(let code):
                pushLog("✗ Exit \(code).")
                throw UserError(lastError ?? CoreText.stoppedPartway)
            case .cancelled: throw UserError(CoreText.cancelled)
            case .timedOut: throw UserError(lastError ?? CoreText.stoppedPartway)
            case .nothingStaged: throw UserError(lastError ?? CoreText.nothingStaged)
            case .persist(let error): throw UserError(error.localizedDescription)
            }
        }
        pushLog("✓ Done.")

        // The add-on is in Firefox now, so it's recorded even if the run was
        // cancelled meanwhile.
        let archived = archiveSource(input, appName: appName, root: paths.sources)
        var record = ConversionRecord.firefox(name: result.name, sourcePath: (archived ?? input).path, appName: appName)
        record.chromeId = store ?? chromeIdForSource(input, manifest: manifest)
        record.storeId = store
        record.version = manifest?.version ?? result.version
        record.iconData = manifest?.icon
        record.freeRemovesAt = removalDate(unlimited: host.firefoxUnlimited(), now: Date())
        record.addonId = result.id
        record.profilePath = result.profilePath
        withHistory { $0.add(record) }
        host.spendFreeConversion()
        host.freePlanChanged()
        host.installedChanged()
        report(.done)

        return ConvertResult(id: result.id,
                             name: result.name,
                             version: result.version,
                             pending: result.pending,
                             arrivalNote: result.pending ? arrivalNote(waitingFor: target.waitsForProfile) : nil,
                             icon: imageIcon(manifest?.icon))
    }

    // MARK: Installed add-ons

    /// The add-ons persist keeps, with the history's removal dates and each
    /// profile's last load. Records whose add-on persist dropped go.
    func installed() async throws -> [InstalledAddon] {
        let asked = Date()
        let kept: [PersistAddon]
        do {
            // The Add to Firefox buttons are Lavaduct's own, not something it converted.
            kept = try await persist.list().filter {
                $0.id != StoreButtonText.buttonId && $0.id != CoreText.viaductStoreButton
            }
        } catch {
            throw userError(error)
        }
        prune(kept: kept, asked: asked)
        let loads = (try? await persist.status())?.profiles ?? []
        let records = self.records()
        return kept.map { addon in
            let record = records.first { $0.addonId == addon.id && $0.profilePath == addon.profilePath }
            return InstalledAddon(id: addon.id,
                                  name: addon.name,
                                  version: addon.version,
                                  profilePath: addon.profilePath,
                                  lastLoad: loads.first { $0.profilePath == addon.profilePath }?.lastLoad,
                                  removesAt: record?.freeRemovesAt,
                                  icon: imageIcon(record?.iconData))
        }
    }

    /// Drop Firefox records persist no longer keeps. A record added while
    /// persist answered can be newer than its list, so only older ones count.
    private func prune(kept: [PersistAddon], asked: Date) {
        withHistory { history in
            let gone = history.records.filter { record in
                record.browser == .firefox && record.date < asked
                    && !kept.contains { $0.id == record.addonId && $0.profilePath == record.profilePath }
            }.map(\.id)
            history.dropRecords(gone)
        }
    }

    func pruneDeleted() async {
        let asked = Date()
        if let kept = try? await persist.list() {
            prune(kept: kept, asked: asked)
        }
    }

    /// Remove a record's add-on for good, then the record and its archived
    /// source. When persist can't uninstall, this fails and keeps the record.
    func removeRecord(_ id: UUID, restart: Bool) async throws {
        guard let record = withHistory({ $0.get(id) }) else { return }
        if record.browser == .firefox, let addon = record.addonId {
            try await persist.uninstall(id: addon, profile: record.profilePath, restart: restart)
        }
        if let path = record.installedPath {
            CoreFiles.remove(URL(fileURLWithPath: path))
        }
        withHistory { $0.dropRecords([id]) }
    }

    /// Remove an add-on from every profile persist keeps it in. Firefox
    /// restarts for it only with `restart`, which the UI passes after the
    /// user saw the restart notice.
    func removeAddon(id: String, restart: Bool) async throws {
        func restartError(_ error: Error) -> UserError {
            persistError(error).needsFirefoxRestart ? UserError(restartNotice) : userError(error)
        }
        let records = self.records().filter { $0.addonId == id }
        let kept: [PersistAddon]
        do { kept = try await persist.list() } catch { throw userError(error) }
        var failure: UserError?
        do {
            for record in records {
                do { try await removeRecord(record.id, restart: restart) } catch { throw restartError(error) }
            }
            // Kept without a record: not every kept add-on has one.
            let orphans = kept.filter { addon in
                addon.id == id && !records.contains { $0.profilePath == addon.profilePath }
            }
            for addon in orphans {
                do {
                    try await persist.uninstall(id: id, profile: addon.profilePath, restart: restart)
                } catch {
                    throw restartError(error)
                }
            }
        } catch {
            failure = userError(error)
        }
        host.freePlanChanged()
        host.installedChanged()
        if let failure { throw failure }
    }

    // MARK: Updates

    /// Rebuild an add-on from its store page or archived source.
    func updateAddon(id: String) async throws -> InstalledAddon {
        guard let record = records().first(where: { $0.addonId == id }) else {
            throw UserError(CoreText.notConvertedHere)
        }
        do {
            try await converter.ensureEngine { [self] in pushLog($0) }
        } catch {
            throw userError(error)
        }
        _ = await slot.acquire(cancel: nil)
        defer { slot.release() }
        try await rebuild(record, manual: true)
        host.installedChanged()
        guard let addon = try await installed().first(where: { $0.id == id && $0.profilePath == record.profilePath }) else {
            throw UserError(CoreText.nothingStaged)
        }
        return addon
    }

    /// The weekly update for one record: fetch the store's latest and rebuild
    /// when its version changed. `manual` also rebuilds a local source.
    private func rebuild(_ record: ConversionRecord, manual: Bool) async throws {
        let firefox: String
        do {
            firefox = try await target().firefox
        } catch {
            // Without Firefox, the weekly pass tries again next week.
            withHistory { $0.stampUpdateCheck(record.id) }
            throw userError(error)
        }
        let input: URL
        let latest: String
        let icon: Data?
        if let store = record.storeId {
            let crx: URL
            do {
                crx = try await downloadCrx(id: store, dir: paths.cache.appendingPathComponent("downloads", isDirectory: true))
            } catch {
                // A store hiccup waits for next week rather than spin.
                withHistory { $0.stampUpdateCheck(record.id) }
                throw userError(error)
            }
            let manifest = inspect(crx) ?? ManifestInfo()
            guard let version = manifest.version, versionChanged(stored: record.version, latest: version) else {
                withHistory { $0.stampUpdateCheck(record.id) }
                return
            }
            let archived = archiveSource(crx, appName: record.resolvedAppName, root: paths.sources) ?? crx
            withHistory { $0.updateSource(record.id, path: archived.path) }
            (input, latest, icon) = (archived, version, manifest.icon)
        } else if manual {
            let path = URL(fileURLWithPath: record.sourcePath)
            let manifest = inspect(path) ?? ManifestInfo()
            (input, latest, icon) = (path, manifest.version ?? record.version ?? "", manifest.icon)
        } else {
            return
        }
        // Never started or restarted: a profile that's open takes it at its
        // next start, and persist replaces the copy Firefox runs in place.
        do {
            _ = try await convertFirefox(input: input, appName: record.resolvedAppName, firefox: firefox,
                                         profile: record.profilePath, restart: false, launch: false,
                                         cancel: CancellationToken(), onLine: { _ in }, log: nil)
            withHistory { $0.markUpdated(record.id, version: latest, icon: icon) }
        } catch {
            withHistory {
                $0.stampUpdateCheck(record.id)
                $0.markUpdateFailed(record.id)
            }
            switch error as? RunError {
            case .persist(let e): throw UserError(e.localizedDescription)
            case .start(let message): throw UserError(message)
            case .nothingStaged: throw UserError(CoreText.nothingStaged)
            default: throw UserError(CoreText.stoppedPartway)
            }
        }
    }

    /// Poll the store for the covered records due this week and rebuild the
    /// ones that changed. Silent; a failure posts a notification.
    func autoUpdatePass() async {
        guard settings().autoUpdate, !converting(), converter.engineCurrent() else { return }
        // A conversion the user starts meanwhile waits for this.
        guard slot.tryAcquire() else { return }
        defer { slot.release() }
        await pruneDeleted()
        let now = Date()
        let unlimited = host.firefoxUnlimited()
        let due = records().filter { covers($0, firefoxUnlimited: unlimited) && dueForUpdateCheck(lastCheck: $0.lastUpdateCheck, now: now) }
        var changed = false
        for record in due {
            let before = withHistory { $0.get(record.id)?.version }
            do {
                try await rebuild(record, manual: false)
                if withHistory({ $0.get(record.id)?.version }) != before { changed = true }
            } catch {
                if withHistory({ $0.get(record.id)?.lastUpdateFailed }) == true {
                    host.updateFailed(name: record.resolvedAppName)
                }
            }
        }
        if changed { host.installedChanged() }
    }

    /// At launch: bring the engine up to date, then run the weekly store
    /// update now and once a day. The per-record weekly gate makes most
    /// days a no-op. Ends when its task is cancelled.
    func runBackground() async {
        try? await converter.updateEngine { [self] in pushLog($0) }
        while !Task.isCancelled {
            await autoUpdatePass()
            try? await Task.sleep(nanoseconds: 24 * 3600 * 1_000_000_000)
        }
    }

    // MARK: Viaduct handoff

    /// What taking over from Viaduct left: how many add-ons persist still
    /// keeps, and the Viaduct buttons it removed, which Lavaduct's own replace.
    struct TakeOver {
        var kept: Int
        var viaductButtons: [PersistAddon]
    }

    /// Take over what Viaduct for Mac left in the shared state folder: drop
    /// its Add to Firefox button, which reaches nothing once Viaduct 1.6
    /// deletes its native host, then bring over its records once (`viaduct`
    /// reads them; nil skips this). A button persist can't remove now stays
    /// for the next launch.
    func takeOverFromViaduct(viaduct: (() -> [ConversionRecord])?) async throws -> TakeOver {
        var kept = try await persist.list()
        let buttons = kept.filter { $0.id == CoreText.viaductStoreButton }
        var removed: [PersistAddon] = []
        for button in buttons {
            do {
                try await persist.uninstall(id: button.id, profile: button.profilePath, restart: false)
                kept.removeAll { $0.id == button.id && $0.profilePath == button.profilePath }
                removed.append(button)
            } catch {
                pushLog("Couldn't remove Viaduct's Add to Firefox button yet: \(error.localizedDescription)")
            }
        }
        let marker = paths.config.appendingPathComponent("viaduct-history-imported")
        if let read = viaduct, !FileManager.default.fileExists(atPath: marker.path) {
            let incoming = read()
            let stillKept = kept
            _ = withHistory { $0.importRecords(incoming, kept: stillKept, sources: paths.sources) }
            try? FileManager.default.createDirectory(at: paths.config, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: marker.path, contents: Data())
        }
        return TakeOver(kept: kept.count, viaductButtons: removed)
    }

    /// Take over the add-ons Viaduct 1.5 kept in the shared state folder once
    /// its agent is gone, and set up Lavaduct's agent to load them. Viaduct's
    /// Add to Firefox button gives way to Lavaduct's. Runs at every launch;
    /// each step only does what's still missing. A test's state folder
    /// (`LAVADUCT_STATE_DIR`) never held Viaduct's add-ons, so it skips the
    /// history.
    func takeOver(button: ButtonFiles) async {
        guard !Agent.viaductRunning() else { return }
        let history: (() -> [ConversionRecord])? = Agent.overridden() ? nil : { viaductHistory() }
        guard let took = try? await takeOverFromViaduct(viaduct: history) else { return }
        if took.kept > 0, !Agent.installed(),
           let client = persist.client as? NodePersist, client.node != nil, client.script != nil {
            do { try Agent.install() } catch { pushLog(error.localizedDescription) }
        }
        await replaceViaductButtons(button, removed: took.viaductButtons)
    }

    // MARK: Free plan

    func pendingFreeRemovals() -> [ConversionRecord] {
        withHistory { $0.pendingFreeRemovals() }
    }

    func keepFreeExtensions(covered: (ConversionRecord) -> Bool) {
        withHistory { $0.keepFreeExtensions(covered: covered) }
    }

    /// Remove the free-plan add-ons whose time is up and return them. One
    /// that doesn't go keeps its record and date for the next sweep.
    func removeExpiredFreeExtensions(now: Date) async -> [ConversionRecord] {
        let due = records().filter { ($0.freeRemovesAt).map { $0 <= now } ?? false }.map(\.id)
        var removed: [ConversionRecord] = []
        for id in due {
            // Each removal can wait on Firefox; meanwhile a license can keep
            // the rest, so go by the record as it is now.
            guard let record = withHistory({ $0.get(id) }),
                  let at = record.freeRemovesAt, at <= now else { continue }
            if (try? await removeRecord(id, restart: false)) != nil {
                removed.append(record)
            }
        }
        if !removed.isEmpty { host.installedChanged() }
        return removed
    }
}

/// The history as the free plan sees it.
final class CoreFreeConversions: FreeConversions {
    private let core: Core

    init(core: Core) {
        self.core = core
    }

    func pendingRemovals() async -> [FreeAddon] {
        core.pendingFreeRemovals().compactMap { record in
            record.freeRemovesAt.map { FreeAddon(id: record.id, name: record.name, removesAt: $0) }
        }
    }

    func keepAll() async {
        core.keepFreeExtensions { $0.browser == .firefox }
    }

    func removeExpired(now: Date) async -> [FreeAddon] {
        // A removed record has no date left to read; it had one that was due.
        await core.removeExpiredFreeExtensions(now: now).map {
            FreeAddon(id: $0.id, name: $0.name, removesAt: $0.freeRemovesAt ?? now)
        }
    }
}

// MARK: - Concurrency helpers

/// The last error line and furthest phase of one engine run, which its
/// output lines update from whatever thread reads them.
private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    private var error: String?
    private var reached = CLIPhase.extracting

    var lastError: String? { lock.withLock { error } }

    func setLastError(_ reason: String) {
        lock.withLock { error = reason }
    }

    /// True when `next` is past the phase reached so far.
    func advance(to next: CLIPhase) -> Bool {
        lock.withLock {
            guard next > reached else { return false }
            reached = next
            return true
        }
    }
}

/// An async mutex without an owner: `tryAcquire` or `acquire`, then
/// `release`. Waiters take it in the order they came.
private final class AsyncSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    func tryAcquire() -> Bool {
        lock.withLock {
            if held { return false }
            held = true
            return true
        }
    }

    /// Waits for the slot; false when `cancel` fires first, without it.
    func acquire(cancel: CancellationToken?) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let now: Bool = lock.withLock {
                if !held {
                    held = true
                    return true
                }
                waiters.append((id, continuation))
                return false
            }
            if now {
                continuation.resume(returning: true)
                return
            }
            cancel?.onCancel { [self] in
                let waiting: CheckedContinuation<Bool, Never>? = lock.withLock {
                    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                    return waiters.remove(at: index).continuation
                }
                waiting?.resume(returning: false)
            }
        }
    }

    /// Hands the slot to the next waiter, or frees it.
    func release() {
        let next: CheckedContinuation<Bool, Never>? = lock.withLock {
            if waiters.isEmpty {
                held = false
                return nil
            }
            return waiters.removeFirst().continuation
        }
        next?.resume(returning: true)
    }
}

/// Resumes a continuation once, whichever side finishes first.
private final class Race<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func finish(_ result: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}

/// Runs `body` until it finishes or `cancel` fires, which throws
/// "Conversion cancelled." at once and cancels the work.
private func untilCancelled<T: Sendable>(_ cancel: CancellationToken,
                                         _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let work = Task { try await body() }
    return try await withCheckedThrowingContinuation { continuation in
        let race = Race(continuation)
        cancel.onCancel {
            work.cancel()
            race.finish(.failure(UserError(CoreText.cancelled)))
        }
        Task { race.finish(await work.result) }
    }
}
