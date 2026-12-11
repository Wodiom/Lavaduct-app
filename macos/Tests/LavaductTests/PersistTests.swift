import XCTest
@testable import Lavaduct

final class PersistTests: XCTestCase {
    func testOnlyARefusedFirefoxFolderIsBlocked() throws {
        let dir = TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let firefox = dir.appendingPathComponent("Firefox")
        XCTAssertFalse(dataBlocked(folder: firefox), "a Firefox that never ran")
        try FileManager.default.createDirectory(at: firefox, withIntermediateDirectories: false)
        try "[Profile0]\n".write(to: firefox.appendingPathComponent("profiles.ini"), atomically: true, encoding: .utf8)
        XCTAssertFalse(dataBlocked(folder: firefox))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: firefox.path)
        let blocked = dataBlocked(folder: firefox)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: firefox.path)
        XCTAssertTrue(blocked)
    }

    private let lineOK = #"{"ok":true,"id":"darkreader@viaduct","name":"Dark Reader","version":"4.9.99","profilePath":"/profiles/a","pending":true}"#

    func testInstallOutcomeDecodesTheResult() throws {
        XCTAssertEqual(try decodeOutcome(Data(lineOK.utf8)),
                       PersistResult(id: "darkreader@viaduct", name: "Dark Reader", version: "4.9.99",
                                     profilePath: "/profiles/a", pending: true))
    }

    func testOutcomeIsReadFromTheLastLine() throws {
        XCTAssertEqual(try decodeOutcome(Data("noise before\n\(lineOK)\n\n".utf8)).id, "darkreader@viaduct")
    }

    func testFailedOutcomeThrowsPersistsOwnError() {
        let line = #"{"ok":false,"error":"Firefox 160.0 refused the add-on: background.js is missing"}"#
        XCTAssertThrowsError(try decodeOutcome(Data(line.utf8))) { error in
            XCTAssertEqual(error as? PersistError, .failed("Firefox 160.0 refused the add-on: background.js is missing"))
        }
    }

    func testEmptyOutputIsNeverTakenAsSuccess() {
        for output in ["", #"{"ok":false}"#, #"{"ok":true}"#] {
            XCTAssertThrowsError(try decodeOutcome(Data(output.utf8)), output) { error in
                guard case .unreadableOutput = error as? PersistError else {
                    return XCTFail("\(output): \(error)")
                }
            }
        }
    }

    func testStatusReadsDatesWithMilliseconds() throws {
        let json = #"{"agent":{"running":true,"pid":4242},"profiles":[{"profilePath":"/profiles/a","lastLoad":"2026-11-03T10:15:30.123Z","lastError":null},{"profilePath":"/profiles/b","lastLoad":null,"lastError":"connection refused"}]}"#
        let status = try decodePersistJSON(PersistStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.agent, PersistStatus.Agent(running: true, pid: 4242))
        let lastLoad = try XCTUnwrap(status.profiles[0].lastLoad)
        XCTAssertEqual((lastLoad.timeIntervalSince1970 * 1000).rounded(), 1_793_700_930_123)
        XCTAssertNil(status.profiles[1].lastLoad)
        XCTAssertEqual(status.profiles[1].lastError, "connection refused")
    }

    func testProfilesMarkTheDefaultAndOpenOnes() throws {
        let json = #"{"firefoxes":[{"channel":"release","version":"160.0","path":"/Applications/Firefox.app/Contents/MacOS/firefox"}],"profiles":[{"name":"default-release","path":"/profiles/a","isDefault":true,"inUse":true},{"name":"work","path":"/profiles/b","isDefault":false,"inUse":false}]}"#
        let found = try decodePersistJSON(PersistProfiles.self, from: Data(json.utf8))
        XCTAssertEqual(found.firefoxes.map(\.version), ["160.0"])
        XCTAssertEqual(found.profiles.map(\.isDefault), [true, false])
        XCTAssertEqual(found.profiles.map(\.inUse), [true, false])
    }

    func testListUnwrapsTheKeptAddons() throws {
        let json = #"{"addons":[{"id":"darkreader@viaduct","name":"Dark Reader","version":"4.9.99","profilePath":"/profiles/a","dir":"/state/persistent/abc/darkreader@viaduct","firefox":"/Applications/Firefox.app/Contents/MacOS/firefox"}]}"#
        XCTAssertEqual(try decodeList(Data(json.utf8))[0].id, "darkreader@viaduct")
    }

    func testInstallArgumentsFollowTheSpec() {
        let staged = URL(fileURLWithPath: "/cache/Dark Reader/staged_extension")
        XCTAssertEqual(installArguments(staged: staged, profile: "/profiles/a", firefox: "/usr/bin/firefox",
                                        restart: true, launch: true),
                       ["install", "/cache/Dark Reader/staged_extension", "--profile", "/profiles/a",
                        "--firefox", "/usr/bin/firefox", "--json"])
        XCTAssertEqual(installArguments(staged: staged, profile: nil, firefox: "/usr/bin/firefox",
                                        restart: false, launch: false),
                       ["install", "/cache/Dark Reader/staged_extension", "--firefox", "/usr/bin/firefox", "--json",
                        "--no-firefox-restart", "--no-launch"])
    }

    func testUninstallCanBeToldNeverToRestartFirefox() {
        XCTAssertEqual(uninstallArguments(id: "darkreader@viaduct", profile: "/profiles/a", restart: false),
                       ["uninstall", "darkreader@viaduct", "--profile", "/profiles/a", "--json", "--no-firefox-restart"])
    }

    func testRestartRefusalsAreToldApart() {
        let restart = PersistError.failed(
            "Firefox has /profiles/a open and has to restart before the add-on's data can be removed. Quit it first, or drop --no-firefox-restart.")
        XCTAssertTrue(restart.needsFirefoxRestart)
        XCTAssertFalse(PersistError.failed("Firefox is busy").needsFirefoxRestart)
        XCTAssertFalse(PersistError.runtimeMissing.needsFirefoxRestart)
    }

    func testProfileChoiceFallsBackToTheDefault() {
        let a = PersistFixtures.profile("default-release", "/profiles/a", isDefault: true, inUse: false)
        let b = PersistFixtures.profile("work", "/profiles/b", isDefault: false, inUse: false)
        XCTAssertEqual(resolveProfile(stored: "/profiles/b", in: [a, b]), b)
        XCTAssertEqual(resolveProfile(stored: "/profiles/deleted", in: [a, b]), a)
        XCTAssertEqual(resolveProfile(stored: nil, in: [b, a]), a)
        XCTAssertEqual(resolveProfile(stored: nil, in: [b]), b)
        XCTAssertNil(resolveProfile(stored: nil, in: []))
    }

    func testSecondFirefox() {
        XCTAssertTrue(wouldStartSecondFirefox(targetInUse: false, otherProfileInUse: true))
        XCTAssertFalse(wouldStartSecondFirefox(targetInUse: false, otherProfileInUse: false))
        XCTAssertFalse(wouldStartSecondFirefox(targetInUse: true, otherProfileInUse: false))
        XCTAssertFalse(wouldStartSecondFirefox(targetInUse: true, otherProfileInUse: true))
    }

    func testTheArrivalNoteNamesTheProfileItWaitsFor() {
        XCTAssertEqual(arrivalNote(waitingFor: nil), "Arrives the next time you open Firefox.")
        XCTAssertEqual(arrivalNote(waitingFor: "default"),
                       "Arrives the next time you open Firefox with the default profile.")
    }

    func testAFailedUninstallOfAnAddonPersistNoLongerKeepsCountsAsDone() async throws {
        let fake = FakePersist()
        fake.update {
            $0.uninstallError = .failed(#"No add-on named "darkreader@viaduct" or with that ID is kept for /profiles/a. Run list to see the kept add-ons."#)
        }
        try await Persist(client: fake).uninstall(id: "darkreader@viaduct", profile: "/profiles/a", restart: true)
    }

    func testAFailedUninstallOfAKeptAddonThrows() async {
        let fake = FakePersist()
        fake.update {
            $0.kept = [PersistFixtures.addon("darkreader@viaduct", "/profiles/a")]
            $0.uninstallError = .failed("Firefox is busy")
        }
        await XCTAssertThrowsErrorAsync(
            try await Persist(client: fake).uninstall(id: "darkreader@viaduct", profile: "/profiles/a", restart: true)
        ) { error in
            XCTAssertEqual(error as? PersistError, .failed("Firefox is busy"))
        }
    }

    /// Persist saves its list without a lock, so a second call waits for the
    /// first: two installs at once could lose one's record.
    func testPersistCallsRunOneAtATime() async throws {
        let hold = TestNotify()
        let fake = FakePersist(hold: hold)
        fake.update { $0.kept = [PersistFixtures.addon("store-button@viaduct.magicelklabs.com", "/profiles/a")] }
        let persist = Persist(client: fake)
        let staged = URL(fileURLWithPath: "/cache/Dark Reader/staged_extension")

        let first = Task {
            try await persist.install(staged: staged, profile: "/profiles/a", firefox: "/usr/bin/firefox",
                                      restart: true, launch: true, log: nil)
        }
        await fake.reached.notified()
        let second = Task {
            try await persist.install(staged: staged, profile: "/profiles/a", firefox: "/usr/bin/firefox",
                                      restart: true, launch: true, log: nil)
        }
        let removing = Task {
            try await persist.uninstall(id: "store-button@viaduct.magicelklabs.com", profile: nil, restart: false)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fake.state.installs.count, 1)
        XCTAssertTrue(fake.state.uninstalls.isEmpty)

        // Let each held install go in turn.
        hold.notifyOne()
        _ = try await first.value
        await fake.reached.notified()
        hold.notifyOne()
        _ = try await second.value
        try await removing.value
        let s = fake.state
        XCTAssertEqual(s.installs.count, 2)
        XCTAssertEqual(s.uninstalls.count, 1)
        XCTAssertEqual(s.mostAtOnce, 1)
    }

    func testViaductAgentCountsOnlyWhileItRuns() {
        let running = "gui/501/com.magicelk235.viaduct.firefox-agent = {\n\tactive count = 1\n\tstate = running\n\tpid = 1234\n}"
        let stopped = "gui/501/com.magicelk235.viaduct.firefox-agent = {\n\tactive count = 0\n\tstate = spawn scheduled\n}"
        XCTAssertTrue(Agent.jobRunning(running))
        XCTAssertFalse(Agent.jobRunning(stopped))
    }
}
