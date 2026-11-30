import XCTest
@testable import Lavaduct

// MARK: - Fakes

private func addon(_ id: String, _ profilePath: String) -> PersistAddon {
    PersistFixtures.addon(id, profilePath)
}

private func result(_ id: String, _ profilePath: String, _ pending: Bool) -> PersistResult {
    PersistFixtures.result(id, profilePath, pending: pending)
}

private func profile(_ name: String, _ path: String, _ isDefault: Bool, _ inUse: Bool) -> FirefoxProfile {
    PersistFixtures.profile(name, path, isDefault: isDefault, inUse: inUse)
}

private typealias Uninstall = FakePersist.Uninstall

/// The engine as a closure over its arguments, returning the exit code.
private final class FakeConverter: Converter, @unchecked Sendable {
    private let lock = NSLock()
    private let exit: @Sendable ([String]) -> Int32
    private var allRuns: [[String]] = []

    init(_ exit: @escaping @Sendable ([String]) -> Int32) {
        self.exit = exit
    }

    var runs: [[String]] { lock.withLock { allRuns } }

    func engineCurrent() -> Bool { true }
    func ensureEngine(log: @escaping @Sendable (String) -> Void) async throws {}
    func updateEngine(log: @escaping @Sendable (String) -> Void) async throws {}

    func run(args: [String], cancel: CancellationToken, onLine: @escaping @Sendable (String) -> Void) async throws -> Ending {
        lock.withLock { allRuns.append(args) }
        onLine("› Extracting Dark Reader.crx …")
        return .exited(exit(args))
    }
}

private final class FakeHost: CoreHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _limitReached = false
    private var _unlimited = false
    private var _spent = 0
    private var _changed = 0
    private var _failed: [String] = []
    private var _progress: [ConvertProgress] = []

    var limitReached: Bool {
        get { lock.withLock { _limitReached } }
        set { lock.withLock { _limitReached = newValue } }
    }
    var unlimited: Bool {
        get { lock.withLock { _unlimited } }
        set { lock.withLock { _unlimited = newValue } }
    }
    var spent: Int { lock.withLock { _spent } }
    var progressSeen: [ConvertProgress] { lock.withLock { _progress } }

    func progress(_ progress: ConvertProgress) { lock.withLock { _progress.append(progress) } }
    func installedChanged() { lock.withLock { _changed += 1 } }
    func updateFailed(name: String) { lock.withLock { _failed.append(name) } }
    func canConvert() -> Bool { !limitReached }
    func firefoxUnlimited() -> Bool { unlimited }
    func spendFreeConversion() { lock.withLock { _spent += 1 } }
    func freePlanChanged() {}
}

private func writeStagedManifest(_ out: URL) {
    let staged = out.appendingPathComponent("staged_extension")
    try! FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
    try! Data(#"{"manifest_version": 2, "browser_specific_settings": {"gecko": {"id": "dr@lavaduct"}}}"#.utf8)
        .write(to: staged.appendingPathComponent("manifest.json"))
}

/// An engine that stages an add-on in its -o folder and exits `code`.
private func stagingCLI(_ code: Int32) -> FakeConverter {
    FakeConverter { args in
        writeStagedManifest(URL(fileURLWithPath: args[2]))
        return code
    }
}

private struct Fixture {
    let paths: Paths
    let fake = FakePersist()
    let host = FakeHost()

    init() {
        let tmp = TempDir.make()
        paths = Paths(config: tmp.appendingPathComponent("config"),
                      cache: tmp.appendingPathComponent("cache"),
                      data: tmp.appendingPathComponent("data"))
        fake.update { $0.profiles = [profile("default-release", "/profiles/a", true, false)] }
    }

    func core(_ cli: FakeConverter) -> Core {
        Core(paths: paths, persist: Persist(client: fake), converter: cli, host: host)
    }

    func crxDir(_ name: String, _ version: String) -> URL {
        let dir = paths.data.appendingPathComponent("input").appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! Data(#"{"name":"\#(name)","version":"\#(version)"}"#.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        return dir
    }
}

private func firefoxRecord(_ name: String, source: String = "/s", addonId: String? = nil, profilePath: String? = nil) -> ConversionRecord {
    var r = ConversionRecord.firefox(name: name, sourcePath: source, appName: name)
    r.addonId = addonId
    r.profilePath = profilePath
    return r
}

/// The text a thrown error shows.
private func message(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch {
        return error.localizedDescription
    }
}

// MARK: - Conversion steps

final class CoreConversionStepTests: XCTestCase {
    func testConvertArgumentsFollowTheSpec() {
        XCTAssertEqual(convertArgs(input: URL(fileURLWithPath: "/downloads/Dark Reader.crx"),
                                   outputDir: URL(fileURLWithPath: "/cache/Dark Reader")),
                       ["/downloads/Dark Reader.crx", "-o", "/cache/Dark Reader", "--native-hosts", "--force"])
    }

    func testOutputDirIsOneSafeFolderPerName() {
        let root = URL(fileURLWithPath: "/root")
        XCTAssertEqual(outputDir(appName: "Dark Reader", root: root).path, "/root/Dark Reader")
        XCTAssertEqual(outputDir(appName: "Save/Share: Pro", root: root).lastPathComponent, "Save-Share- Pro")
        XCTAssertEqual(outputDir(appName: "a\\b*c?d", root: root).lastPathComponent, "a-b-c-d")
        XCTAssertEqual(outputDir(appName: "..", root: root).lastPathComponent, "extension")
        XCTAssertEqual(outputDir(appName: "  ", root: root).lastPathComponent, "extension")
        XCTAssertEqual(outputDir(appName: "Trailing. ", root: root).lastPathComponent, "Trailing")
    }

    func testOnlyAFreshManifestCountsAsStagedOutput() {
        let out = TempDir.make().appendingPathComponent("out")
        XCTAssertNil(stagedExtension(outputDir: out))
        writeStagedManifest(out)
        XCTAssertEqual(stagedExtension(outputDir: out)?.lastPathComponent, "staged_extension")
        clearOutput(out)
        XCTAssertNil(stagedExtension(outputDir: out))
    }
}

// MARK: - Weekly store update

final class CoreAutoUpdateTests: XCTestCase {
    func testAFirefoxRebuildNeverStartsOrRestartsFirefox() async throws {
        let f = Fixture()
        f.fake.update { $0.installResult = .success(result("dr@lavaduct", "/p/default-release", false)) }
        let cli = stagingCLI(0)
        let core = f.core(cli)
        let out = outputDir(appName: "Dark Reader", root: f.paths.cache)
        let input = URL(fileURLWithPath: "/tmp/x.crx")
        let done = try await core.convertFirefox(input: input, appName: "Dark Reader", firefox: "/usr/bin/firefox",
                                                 profile: "/p/default-release", restart: false, launch: false,
                                                 cancel: CancellationToken(), onLine: { _ in }, log: nil)
        XCTAssertEqual(done.id, "dr@lavaduct")
        XCTAssertEqual(cli.runs, [convertArgs(input: input, outputDir: out)])
        let installs = f.fake.state.installs
        XCTAssertEqual(installs.count, 1)
        XCTAssertEqual(installs[0].staged.path, out.appendingPathComponent("staged_extension").path)
        XCTAssertEqual(installs[0].profile, "/p/default-release")
        XCTAssertEqual(installs[0].firefox, "/usr/bin/firefox")
        XCTAssertFalse(installs[0].restart)
        XCTAssertFalse(installs[0].launch)
    }

    func testAFirefoxRebuildNeedsAStagedManifest() async {
        let f = Fixture()
        let out = outputDir(appName: "Dark Reader", root: f.paths.cache)
        writeStagedManifest(out) // left over from an earlier run
        let core = f.core(FakeConverter { _ in 0 })
        do {
            _ = try await core.convertFirefox(input: URL(fileURLWithPath: "/tmp/x.crx"), appName: "Dark Reader",
                                              firefox: "/usr/bin/firefox", profile: nil, restart: false, launch: false,
                                              cancel: CancellationToken(), onLine: { _ in }, log: nil)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? RunError, .nothingStaged)
        }
        XCTAssertTrue(f.fake.state.installs.isEmpty)
        XCTAssertNil(stagedExtension(outputDir: out))
    }

    func testAFirefoxRebuildStopsOnACLIError() async {
        let f = Fixture()
        let core = f.core(stagingCLI(1))
        do {
            _ = try await core.convertFirefox(input: URL(fileURLWithPath: "/tmp/x.crx"), appName: "Dark Reader",
                                              firefox: "/usr/bin/firefox", profile: nil, restart: false, launch: false,
                                              cancel: CancellationToken(), onLine: { _ in }, log: nil)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? RunError, .cli(1))
        }
        XCTAssertTrue(f.fake.state.installs.isEmpty)
    }

    func testCoversFollowsTheLicenseAndTheStore() {
        var store = firefoxRecord("Dark Reader")
        store.storeId = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
        let local = firefoxRecord("Local")
        XCTAssertTrue(covers(store, firefoxUnlimited: true))
        XCTAssertFalse(covers(store, firefoxUnlimited: false))
        XCTAssertFalse(covers(local, firefoxUnlimited: true))
    }

    func testVersionChangedIsPlainInequality() {
        XCTAssertTrue(versionChanged(stored: "1.2.0", latest: "1.3.0"))
        XCTAssertFalse(versionChanged(stored: "1.2.0", latest: "1.2.0"))
        XCTAssertTrue(versionChanged(stored: nil, latest: "1.0.0"), "nil stored → unknown → treat as changed")
    }

    func testTheWeeklyGate() {
        let now = Date()
        XCTAssertTrue(dueForUpdateCheck(lastCheck: nil, now: now))
        XCTAssertFalse(dueForUpdateCheck(lastCheck: now.addingTimeInterval(-3 * 86400), now: now))
        XCTAssertTrue(dueForUpdateCheck(lastCheck: now.addingTimeInterval(-8 * 86400), now: now))
    }
}

// MARK: - History

final class CoreHistoryTests: XCTestCase {
    func testRecordsWrittenBeforeFirefoxDecodeAsSafari() throws {
        let json = #"[{"id":"5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10","name":"Dark Reader","sourcePath":"/sources/Dark Reader.crx","appName":"Dark Reader","installedPath":"/Applications/Dark Reader.app","date":783820800,"adHoc":false,"lastUpdateFailed":true,"iconData":"iVBORw0KGgo=","storeId":"eimadpbcbfnmbkopoojfekhnkhdbieeh","chromeId":"eimadpbcbfnmbkopoojfekhnkhdbieeh","version":"4.9.99","lastUpdateCheck":783907200,"freeRemovesAt":784425600}]"#
        let rec = try JSONDecoder().decode([ConversionRecord].self, from: Data(json.utf8))[0]
        XCTAssertEqual(rec.browser, .safari)
        XCTAssertNil(rec.addonId)
        XCTAssertNil(rec.profilePath)
        XCTAssertEqual(rec.id.uuidString, "5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10")
        XCTAssertEqual(rec.installedPath, "/Applications/Dark Reader.app")
        XCTAssertEqual(rec.date.timeIntervalSince1970, 978_307_200 + 783_820_800)
        XCTAssertEqual(rec.adHoc, false)
        XCTAssertEqual(rec.lastUpdateFailed, true)
        XCTAssertEqual(rec.iconData, Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        XCTAssertEqual(rec.chromeId, "eimadpbcbfnmbkopoojfekhnkhdbieeh")
        XCTAssertEqual(rec.version, "4.9.99")
        XCTAssertEqual(rec.lastUpdateCheck?.timeIntervalSince1970, 978_307_200 + 783_907_200)
        XCTAssertEqual(rec.freeRemovesAt?.timeIntervalSince1970, 978_307_200 + 784_425_600)

        // And back the way Swift wrote it.
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rec)) as! [String: Any]
        XCTAssertEqual(again["id"] as? String, "5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10")
        XCTAssertEqual(again["date"] as? Double, 783_820_800)
        XCTAssertEqual(again["iconData"] as? String, "iVBORw0KGgo=")
        XCTAssertEqual(again["browser"] as? String, "safari")
        XCTAssertNil(again["addonId"])
    }

    func testFirefoxFieldsSurviveASaveAndReload() {
        let url = TempDir.make().appendingPathComponent("history.json")
        let rec = firefoxRecord("Dark Reader", source: "/s/Dark Reader.crx", addonId: "darkreader@viaduct", profilePath: "/profiles/a")
        History(url: url).add(rec)
        let loaded = History(url: url).records
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].browser, .firefox)
        XCTAssertEqual(loaded[0].addonId, "darkreader@viaduct")
        XCTAssertEqual(loaded[0].profilePath, "/profiles/a")
        XCTAssertEqual(loaded[0].date.timeIntervalSince1970, rec.date.timeIntervalSince1970, accuracy: 0.001)
    }

    func testConvertAgainReplacesOnlyThatBrowserAndProfile() {
        let history = History(url: nil)
        var safari = firefoxRecord("Dark Reader")
        safari.browser = .safari
        history.add(safari)
        func firefox(_ version: String, _ profile: String) -> ConversionRecord {
            var r = firefoxRecord("Dark Reader", profilePath: profile)
            r.version = version
            return r
        }
        history.add(firefox("4.9.99", "/profiles/a"))
        history.add(firefox("4.9.100", "/profiles/a"))
        XCTAssertEqual(history.records.map(\.browser), [.firefox, .safari])
        XCTAssertEqual(history.records[0].version, "4.9.100")
        history.add(firefox("4.9.100", "/profiles/b"))
        XCTAssertEqual(history.records.count, 3)
    }

    func testArchivingKeepsOneSlotPerNameAndConvertAgainKeepsIt() throws {
        let tmp = TempDir.make()
        let crx = tmp.appendingPathComponent("x.crx")
        try Data("crx".utf8).write(to: crx)
        let root = tmp.appendingPathComponent("sources")
        let first = try XCTUnwrap(archiveSource(crx, appName: "Dark Reader", root: root))
        XCTAssertEqual(first.path, root.appendingPathComponent("firefox").appendingPathComponent("Dark Reader.crx").path)
        XCTAssertEqual(archiveSource(first, appName: "Dark Reader", root: root)?.path, first.path)
        XCTAssertEqual(try Data(contentsOf: first), Data("crx".utf8))
    }

    func testReadsViaductHistoryAsSwiftWroteIt() {
        // JSONEncoder's defaults: dates as seconds since 2001, data as base64.
        let json = #"""
        [{"id":"9F2C1A7E-1B3D-4C5E-8F90-A1B2C3D4E5F6","name":"Claude","sourcePath":"/v/Claude.src","date":786000000.5,"storeId":"fcoeoabgfenejglbffodgkkbkcdhcgfn"},
         {"id":"0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9","name":"Dark Reader","sourcePath":"/v/firefox/Dark Reader.zip","appName":"Dark Reader","date":786000001,"iconData":"iVBORw==","browser":"firefox","addonId":"dr@lavaduct","profilePath":"/profiles/a","version":"4.9.99"},
         {"broken":true}]
        """#
        let records = decodeViaductHistory(Data(json.utf8))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].browser, .safari)
        XCTAssertEqual(records[1].browser, .firefox)
        XCTAssertEqual(records[1].addonId, "dr@lavaduct")
        XCTAssertEqual(records[1].iconData, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertTrue(decodeViaductHistory(Data("not json".utf8)).isEmpty)
    }

    /// Viaduct 1.6 moves 1.5's Firefox records to `firefoxHistory`; a record
    /// in both places comes over once.
    func testReadsTheFirefoxRecordsViaduct16KeptAside() {
        let firefox = #"[{"id":"0E0E0E0E-0000-4000-8000-000000000001","name":"Dark Reader","sourcePath":"/s/dr.crx","date":783820800,"browser":"firefox","addonId":"dr@lavaduct","profilePath":"/profiles/a"}]"#
        let both = #"[{"id":"0E0E0E0E-0000-4000-8000-000000000001","name":"Dark Reader","sourcePath":"/s/dr.crx","date":783820800,"browser":"firefox","addonId":"dr@lavaduct","profilePath":"/profiles/a"},{"id":"0E0E0E0E-0000-4000-8000-000000000002","name":"Raindrop.io","sourcePath":"/s/r.crx","date":783820800}]"#
        let defaults = TestDefaults.make()
        defaults.set(Data(firefox.utf8), forKey: "firefoxHistory")
        defaults.set(Data(both.utf8), forKey: "conversionHistory")
        let records = viaductHistory(defaults: defaults)
        XCTAssertEqual(records.map(\.name), ["Dark Reader", "Raindrop.io"])
        XCTAssertEqual(records.first?.browser, .firefox)
    }

    func testSettingsRoundTripAndANewFirefoxForgetsTheProfile() throws {
        let url = TempDir.make().appendingPathComponent("settings.json")
        XCTAssertEqual(Settings.load(from: url), Settings())
        let settings = Settings(firefox: "/usr/bin/firefox", profile: "/profiles/a", autoUpdate: true)
        try settings.save(to: url)
        XCTAssertEqual(Settings.load(from: url), settings)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        XCTAssertEqual(json["autoUpdate"] as? Bool, true)

        let f = Fixture()
        let core = f.core(stagingCLI(0))
        try core.setSettings(firefox: "/usr/bin/firefox", profile: "/profiles/a", autoUpdate: true)
        try core.setSettings(firefox: "/opt/firefox-esr/firefox", profile: nil, autoUpdate: nil)
        XCTAssertNil(core.settings().profile)
        XCTAssertTrue(core.settings().autoUpdate)
    }
}

// MARK: - Removing

final class CoreRemovalTests: XCTestCase {
    /// Two profiles' records of one add-on, sharing one archived source.
    @discardableResult
    private func withTwoProfiles(_ f: Fixture) -> URL {
        let crx = f.paths.data.appendingPathComponent("x.crx")
        try! FileManager.default.createDirectory(at: f.paths.data, withIntermediateDirectories: true)
        try! Data("crx".utf8).write(to: crx)
        let source = archiveSource(crx, appName: "Dark Reader", root: f.paths.sources)!
        let history = History(url: f.paths.config.appendingPathComponent("history.json"))
        for p in ["/profiles/a", "/profiles/b"] {
            var r = firefoxRecord("Dark Reader", source: source.path, addonId: "darkreader@viaduct", profilePath: p)
            r.date = Date().addingTimeInterval(-5)
            history.add(r)
        }
        return source
    }

    func testRemovingAFirefoxRecordUninstallsItThroughPersist() async throws {
        let f = Fixture()
        f.fake.update { $0.kept = [addon("darkreader@viaduct", "/profiles/a")] }
        seed(f, [firefoxRecord("Dark Reader", addonId: "darkreader@viaduct", profilePath: "/profiles/a")])
        let core = f.core(stagingCLI(0))
        try await core.removeRecord(core.records()[0].id, restart: false)
        // A plain Remove never restarts Firefox.
        XCTAssertEqual(f.fake.state.uninstalls, [Uninstall(id: "darkreader@viaduct", profile: "/profiles/a", restart: false)])
        XCTAssertTrue(core.records().isEmpty)
    }

    func testARecordStaysWhenFirefoxRefusesTheRemovalAndRestartIsOffered() async throws {
        let f = Fixture()
        f.fake.update {
            $0.kept = [addon("darkreader@viaduct", "/profiles/a")]
            $0.uninstallError = .failed("Firefox has /profiles/a open and has to restart before the add-on's data can be removed. Quit it first, or drop --no-firefox-restart.")
        }
        seed(f, [firefoxRecord("Dark Reader", addonId: "darkreader@viaduct", profilePath: "/profiles/a")])
        let core = f.core(stagingCLI(0))
        let refused = await message { try await core.removeAddon(id: "darkreader@viaduct", restart: false) }
        XCTAssertEqual(refused, restartNotice)
        XCTAssertEqual(core.records().count, 1)

        f.fake.update { $0.uninstallError = nil } // what Restart Firefox runs
        try await core.removeAddon(id: "darkreader@viaduct", restart: true)
        XCTAssertEqual(f.fake.state.uninstalls.map(\.restart), [false, true])
        XCTAssertTrue(core.records().isEmpty)
    }

    func testRemovingOneProfilesAddonKeepsTheSourceTheOtherUses() async throws {
        let f = Fixture()
        f.fake.update { $0.kept = [addon("darkreader@viaduct", "/profiles/a"), addon("darkreader@viaduct", "/profiles/b")] }
        let source = withTwoProfiles(f)
        let core = f.core(stagingCLI(0))
        try await core.removeRecord(core.records()[0].id, restart: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        try await core.removeRecord(core.records()[0].id, restart: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testTheInstalledListPrunesWhatPersistNoLongerKeeps() async throws {
        let f = Fixture()
        f.fake.update { $0.kept = [addon("darkreader@viaduct", "/profiles/b")] }
        let source = withTwoProfiles(f)
        let core = f.core(stagingCLI(0))
        let listed = try await core.installed()
        XCTAssertEqual(listed.map(\.profilePath), ["/profiles/b"])
        XCTAssertEqual(core.records().compactMap(\.profilePath), ["/profiles/b"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testPruneKeepsRecordsWhenPersistCantBeAsked() async {
        let f = Fixture()
        withTwoProfiles(f)
        let core = f.core(stagingCLI(0))
        f.fake.update { $0.listError = .failed("node: bad option") }
        await core.pruneDeleted()
        XCTAssertEqual(core.records().count, 2)
    }

    func testExpiredFreeExtensionsGoAndFailuresStayForTheRetry() async {
        let f = Fixture()
        f.fake.update { $0.kept = [addon("a@x", "/profiles/a"), addon("b@x", "/profiles/a")] }
        let now = Date()
        var due = firefoxRecord("Due", source: "/s/Due", addonId: "a@x", profilePath: "/profiles/a")
        due.freeRemovesAt = now.addingTimeInterval(-3600)
        var later = firefoxRecord("Later", source: "/s/Later", addonId: "b@x", profilePath: "/profiles/a")
        later.freeRemovesAt = now.addingTimeInterval(2 * 86400)
        seed(f, [due, later])
        let core = f.core(stagingCLI(0))
        let removed = await core.removeExpiredFreeExtensions(now: now)
        XCTAssertEqual(removed.map(\.name), ["Due"])
        XCTAssertEqual(core.records().map(\.name), ["Later"])
        core.keepFreeExtensions { _ in true }
        XCTAssertTrue(core.pendingFreeRemovals().isEmpty)
    }

    func testTheFreePlanSeesPendingAndRemovedAddons() async {
        let f = Fixture()
        f.fake.update { $0.kept = [addon("a@x", "/profiles/a")] }
        let now = Date()
        var due = firefoxRecord("Due", source: "/s/Due", addonId: "a@x", profilePath: "/profiles/a")
        due.freeRemovesAt = now.addingTimeInterval(-60)
        seed(f, [due, firefoxRecord("Kept", source: "/s/Kept", addonId: "b@x", profilePath: "/profiles/a")])
        let free = CoreFreeConversions(core: f.core(stagingCLI(0)))
        let pending = await free.pendingRemovals()
        XCTAssertEqual(pending.map(\.name), ["Due"])
        let removed = await free.removeExpired(now: now)
        XCTAssertEqual(removed.map(\.name), ["Due"])
        XCTAssertEqual(removed.first?.removesAt, due.freeRemovesAt)
    }
}

/// Writes records into the fixture's history.json before a core loads it.
private func seed(_ f: Fixture, _ records: [ConversionRecord]) {
    let history = History(url: f.paths.config.appendingPathComponent("history.json"))
    for r in records.reversed() { history.add(r) }
}

// MARK: - The conversion itself

final class CoreConvertTests: XCTestCase {
    func testAConversionRecordsSpendsAndNeverRestartsFirefox() async throws {
        let f = Fixture()
        f.fake.update { $0.installResult = .success(result("dr@lavaduct", "/profiles/a", false)) }
        let core = f.core(stagingCLI(0))
        let input = f.crxDir("Dark Reader", "4.9.99")
        let done = try await core.convert(source: input.path)
        XCTAssertEqual(done.id, "dr@lavaduct")
        XCTAssertFalse(done.pending)
        XCTAssertNil(done.arrivalNote)
        let install = f.fake.state.installs[0]
        XCTAssertFalse(install.restart)
        XCTAssertTrue(install.launch)
        let records = core.records()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].addonId, "dr@lavaduct")
        XCTAssertEqual(records[0].version, "4.9.99")
        XCTAssertNotNil(records[0].freeRemovesAt, "the free plan keeps it a week")
        XCTAssertTrue(records[0].sourcePath.hasPrefix(f.paths.sources.path))
        XCTAssertEqual(f.host.spent, 1)
        let stages = f.host.progressSeen.map(\.stage)
        XCTAssertEqual(stages.first, .converting)
        XCTAssertEqual(stages.last, .done)
        XCTAssertTrue(stages.contains(.installing))
    }

    func testALicensedConversionIsKept() async throws {
        let f = Fixture()
        f.host.unlimited = true
        let core = f.core(stagingCLI(0))
        _ = try await core.convert(source: f.crxDir("Dark Reader", "1").path)
        XCTAssertNil(core.records()[0].freeRemovesAt)
    }

    func testTheFreeLimitStopsBeforeAnythingRuns() async {
        let f = Fixture()
        f.host.limitReached = true
        let cli = stagingCLI(0)
        let core = f.core(cli)
        let error = await message { _ = try await core.convert(source: f.crxDir("Dark Reader", "1").path) }
        XCTAssertEqual(error, CoreText.freeLimit)
        XCTAssertTrue(cli.runs.isEmpty)
        XCTAssertEqual(f.host.spent, 0)
    }

    func testAFailedConversionSpendsNothingAndSaysTheCLIsReason() async {
        let f = Fixture()
        let core = f.core(FakeConverter { _ in 1 })
        let error = await message { _ = try await core.convert(source: f.crxDir("Dark Reader", "1").path) }
        XCTAssertEqual(error, CoreText.stoppedPartway)
        XCTAssertEqual(f.host.spent, 0)
        XCTAssertTrue(core.records().isEmpty)
    }

    func testAProfileFirefoxDoesntHaveOpenWaitsWhileAnotherIsOpen() async throws {
        let f = Fixture()
        f.fake.update {
            $0.profiles = [profile("default-release", "/profiles/a", true, true), profile("default", "/profiles/b", false, false)]
        }
        let core = f.core(stagingCLI(0))
        try core.setSettings(firefox: nil, profile: "/profiles/b", autoUpdate: nil)
        let target = try await core.target()
        XCTAssertEqual(target.profilePath, "/profiles/b")
        XCTAssertEqual(target.waitsForProfile, "default")
        f.fake.update { $0.installResult = .success(result("dr@lavaduct", "/profiles/b", true)) }
        let done = try await core.convert(source: f.crxDir("Dark Reader", "1").path)
        XCTAssertFalse(f.fake.state.installs[0].launch)
        XCTAssertEqual(done.arrivalNote, "Arrives the next time you open Firefox with the default profile.")
    }

    func testFirefoxWithoutAProfileStopsBeforeConverting() async {
        let f = Fixture()
        f.fake.update { $0.profiles = [] }
        let cli = stagingCLI(0)
        let core = f.core(cli)
        let error = await message { _ = try await core.convert(source: f.crxDir("Dark Reader", "1").path) }
        XCTAssertEqual(error, noProfile)
        XCTAssertTrue(cli.runs.isEmpty)
    }

    func testAStoreInstallPastTheFreeLimitTellsTheStorePage() async {
        let f = Fixture()
        f.host.limitReached = true
        let core = f.core(stagingCLI(0))
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
        let error = await message { _ = try await core.convert(source: "https://chromewebstore.google.com/detail/dark-reader/\(id)") }
        XCTAssertEqual(error, CoreText.freeLimit)
        let status = core.storeStatus.get(id: id)
        XCTAssertEqual(status?.state, .failed)
        XCTAssertEqual(status?.title, "Free conversions used up")
    }
}

// MARK: - Sources

final class CoreSourcesTests: XCTestCase {
    func testStoreLinksAndIds() {
        let id = "gebbhagfogifgggkldgodflihgfeippi"
        XCTAssertEqual(storeId(id), id)
        XCTAssertEqual(storeId("https://chromewebstore.google.com/detail/return-youtube-dislike/\(id)?hl=en"), id)
        XCTAssertEqual(storeId("https://chrome.google.com/webstore/detail/x/\(id)"), id)
        XCTAssertNil(storeId("https://example.com/gebbhagfogifgggkldgodflihgfeippi"))
        XCTAssertNil(storeId("/Users/me/Downloads/ext.crx"))
        XCTAssertNil(storeId("GEBBHAGFOGIFGGGKLDGODFLIHGFEIPPI"))
    }

    func testChromeIdsComeFromThePathOrTheKey() {
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
        XCTAssertEqual(chromeIdForSource(URL(fileURLWithPath: "/cache/\(id).crx"), manifest: nil), id)
        XCTAssertEqual(chromeIdForSource(URL(fileURLWithPath: "/Chrome/Extensions/\(id)/4.9.99_0"), manifest: nil), id)
        XCTAssertNil(chromeIdForSource(URL(fileURLWithPath: "/Downloads/ext.zip"), manifest: nil))
        // Three zero bytes as the key: SHA-256 starts 709e80c8…, written a–p.
        let derived = chromeIdFromKey("AAAA")
        XCTAssertEqual(derived, "hajoiamiieihkcebbobooenpljpcckig")
        XCTAssertEqual(chromeIdForSource(URL(fileURLWithPath: "/Downloads/ext.zip"), manifest: ManifestInfo(key: "AAAA")), derived)
    }

    /// Zips `folder`'s contents with the system zip.
    private func zip(_ folder: URL, to zipURL: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-q", "-r", "-X", zipURL.path, "."]
        p.currentDirectoryURL = folder
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    func testManifestsAreReadFromCrxZipAndFolderWithLocaleNames() throws {
        let tmp = TempDir.make()
        let folder = tmp.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("_locales/en"), withIntermediateDirectories: true)
        try Data("\u{feff}{\"name\":\"__MSG_appName__\",\"version\":\"6.1.2\",\"default_locale\":\"en\"}".utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        // Long enough that zip deflates it.
        let padding = String(repeating: " ", count: 400)
        try Data(#"{"AppName":{"message":"Return YouTube Dislike"}}\#(padding)"#.utf8)
            .write(to: folder.appendingPathComponent("_locales/en/messages.json"))
        let zipURL = tmp.appendingPathComponent("ext.zip")
        try zip(folder, to: zipURL)
        // CRX3: magic, version 3, a 4-byte header, then the zip.
        var crx = Data("Cr24".utf8)
        crx.append(contentsOf: [3, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0])
        crx.append(try Data(contentsOf: zipURL))
        let crxURL = tmp.appendingPathComponent("ext.crx")
        try crx.write(to: crxURL)
        for source in [zipURL, crxURL, folder] {
            let info = try XCTUnwrap(inspect(source), source.path)
            XCTAssertEqual(info.name, "Return YouTube Dislike", source.path)
            XCTAssertEqual(info.version, "6.1.2")
        }
        XCTAssertNil(inspect(tmp.appendingPathComponent("missing.zip")))
    }

    func testTheLargestIconThatIsAnImageWins() throws {
        let tmp = TempDir.make()
        func png(_ marker: UInt8) -> Data { Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, marker]) }
        func write(_ dir: URL, _ manifest: String, _ files: [(String, Data)]) throws {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("icons"), withIntermediateDirectories: true)
            try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
            for (name, body) in files { try body.write(to: dir.appendingPathComponent(name)) }
        }

        // 128 isn't an image, so 48 beats 16; a leading slash means the extension's root.
        let sized = tmp.appendingPathComponent("sized")
        try write(sized, #"{"name":"A","icons":{"16":"icons/16.png","128":"icons/128.png","48":"/icons/48.png"}}"#,
                  [("icons/16.png", png(16)), ("icons/128.png", Data("not an image".utf8)), ("icons/48.png", png(48))])
        XCTAssertEqual(inspect(sized)?.icon, png(48))

        // A path out of the folder never reads, so the toolbar button's icon wins.
        let button = tmp.appendingPathComponent("button")
        try png(1).write(to: tmp.appendingPathComponent("outside.png"))
        try write(button, #"{"name":"B","icons":{"128":"../outside.png"},"action":{"default_icon":"./icons/b.png"}}"#,
                  [("icons/b.png", png(2))])
        let icon = try XCTUnwrap(inspect(button)?.icon)
        XCTAssertEqual(icon, png(2))
        XCTAssertTrue(iconURL(icon)?.hasPrefix("data:image/png;base64,") == true)

        let bare = tmp.appendingPathComponent("bare")
        try write(bare, #"{"name":"C"}"#, [])
        XCTAssertNil(inspect(bare)?.icon)
    }
}

// MARK: - Viaduct handoff

final class CoreTakeOverTests: XCTestCase {
    /// A Firefox record as Viaduct for Mac wrote it.
    private func viaductRecord(_ addonId: String, _ profilePath: String, _ source: URL) -> ConversionRecord {
        var r = firefoxRecord("Dark Reader", source: source.path, addonId: addonId, profilePath: profilePath)
        r.storeId = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
        return r
    }

    func testTakingOverFromViaductDropsItsButtonAndBringsItsRecords() async throws {
        let f = Fixture()
        f.fake.update {
            $0.kept = [addon(CoreText.viaductStoreButton, "/profiles/a"), addon("dr@lavaduct", "/profiles/a"),
                       addon("ublock@lavaduct", "/profiles/a")]
        }
        let viaductSources = f.paths.data.appendingPathComponent("viaduct-sources")
        try FileManager.default.createDirectory(at: viaductSources, withIntermediateDirectories: true)
        let zip = viaductSources.appendingPathComponent("Dark Reader.zip")
        try Data("zip".utf8).write(to: zip)
        // uBlock already has a record of Lavaduct's own, which stays.
        var own = viaductRecord("ublock@lavaduct", "/profiles/a", URL(fileURLWithPath: "/own/uBlock.zip"))
        own.name = "uBlock Origin"
        seed(f, [own])
        let core = f.core(stagingCLI(0))
        var safari = viaductRecord("dr@lavaduct", "/profiles/a", zip)
        safari.browser = .safari
        let viaduct = [
            viaductRecord("dr@lavaduct", "/profiles/a", zip),
            viaductRecord("ublock@lavaduct", "/profiles/a", zip),
            viaductRecord("gone@lavaduct", "/profiles/a", zip),
            safari,
        ]

        let took = try await core.takeOverFromViaduct(viaduct: { viaduct })
        XCTAssertEqual(took.kept, 2)
        XCTAssertEqual(took.viaductButtons, [addon(CoreText.viaductStoreButton, "/profiles/a")])
        XCTAssertEqual(f.fake.state.uninstalls, [Uninstall(id: CoreText.viaductStoreButton, profile: "/profiles/a", restart: false)])
        let records = core.records()
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.contains { $0.id == own.id })
        let imported = try XCTUnwrap(records.first { $0.addonId == "dr@lavaduct" })
        // Its source is a copy of Lavaduct's own, so dropping it never deletes Viaduct's.
        XCTAssertTrue(imported.sourcePath.hasPrefix(f.paths.sources.path))
        try await core.removeRecord(imported.id, restart: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))

        // The records come over once; the button check runs every time.
        let again = try await core.takeOverFromViaduct(viaduct: { viaduct })
        XCTAssertEqual(again.kept, 1)
        XCTAssertTrue(again.viaductButtons.isEmpty)
        XCTAssertEqual(core.records().count, 1)
    }

    func testAButtonPersistCantRemoveWaitsForTheNextLaunch() async throws {
        let f = Fixture()
        f.fake.update {
            $0.kept = [addon(CoreText.viaductStoreButton, "/profiles/a")]
            $0.uninstallError = .failed("Firefox has /profiles/a open and has to restart")
        }
        let core = f.core(stagingCLI(0))
        let took = try await core.takeOverFromViaduct(viaduct: nil)
        XCTAssertEqual(took.kept, 1)
        XCTAssertTrue(took.viaductButtons.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.paths.config.appendingPathComponent("viaduct-history-imported").path))
        XCTAssertTrue(core.logLines().contains { $0.contains("Add to Firefox button") })
    }
}
