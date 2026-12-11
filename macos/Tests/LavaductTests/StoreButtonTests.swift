import XCTest
@testable import Lavaduct

final class StoreButtonTests: XCTestCase {
    private let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"

    func test_theHostManifestLetsOnlyTheButtonIn() throws {
        let text = hostManifest(host: URL(fileURLWithPath: "/Apps/Lavaduct"))
        XCTAssertTrue(text.hasSuffix("\n"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(manifest["name"] as? String, StoreButtonText.hostName)
        XCTAssertEqual(manifest["path"] as? String, "/Apps/Lavaduct")
        XCTAssertEqual(manifest["type"] as? String, "stdio")
        XCTAssertEqual(manifest["allowed_extensions"] as? [String], [StoreButtonText.buttonId])
    }

    func test_theInstalledCopyCarriesAFirefoxVersion() throws {
        XCTAssertEqual(addonVersion("1.4.0"), "1.4.0")
        XCTAssertEqual(addonVersion("1.4.0-beta.2"), "1.4.0")
        XCTAssertEqual(addonVersion("1.4.0+build.7"), "1.4.0")
        let stamped = try XCTUnwrap(stampVersion(#"{"name":"Lavaduct","version":"0.0.0"}"#, version: "1.4.0"))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stamped.utf8)) as? [String: Any])
        XCTAssertEqual(value["version"] as? String, "1.4.0")
        XCTAssertEqual(value["name"] as? String, "Lavaduct")
        XCTAssertNil(stampVersion("not json", version: "1.4.0"))
    }

    func test_storeRequestsRoundTripThroughTheirLinks() {
        for request in [
            StoreRequest.install(id: id, name: "Dark Reader"),
            .install(id: id, name: "Tabs & Co + more?"),
            .install(id: id, name: nil),
            .remove(id: id, restart: false),
            .remove(id: id, restart: true),
        ] {
            XCTAssertEqual(request.url.scheme, "lavaduct")
            XCTAssertEqual(StoreRequest(url: request.url), request)
        }
        XCTAssertEqual(StoreRequest.install(id: id, name: nil).url.absoluteString, "lavaduct://store/install?id=\(id)")
        XCTAssertEqual(StoreRequest.remove(id: id, restart: true).url.absoluteString,
                       "lavaduct://store/remove?id=\(id)&restart=1")
        XCTAssertEqual(StoreRequest(url: URL(string: "lavaduct://store/install?id=\(id)&name=%20%20")!),
                       .install(id: id, name: nil))
        XCTAssertNil(StoreRequest(url: URL(string: "lavaduct://store/install")!))
        XCTAssertNil(StoreRequest(url: URL(string: "lavaduct://store/install?id=..%2F..%2Fetc")!))
        XCTAssertNil(StoreRequest(url: URL(string: "lavaduct://store/open?id=\(id)")!))
        XCTAssertNil(StoreRequest(url: URL(string: "viaduct://store/install?id=\(id)")!))
        XCTAssertNil(StoreRequest(url: URL(string: "lavaduct://other/install?id=\(id)")!))
    }

    func test_theInboxKeepsOneRequestPerExtensionInOrder() throws {
        let inbox = StoreInbox()
        inbox.push(InstallRequest(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: nil))
        inbox.push(InstallRequest(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", name: nil))
        inbox.push(InstallRequest(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Again"))
        let first = try XCTUnwrap(inbox.take())
        XCTAssertEqual(first.id, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(first.source, "https://chromewebstore.google.com/detail/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(inbox.take()?.name, "Again")
        XCTAssertNil(inbox.take())
    }

    func test_aPollOnlySeesRequestsFromAfterItsClick() {
        let config = TempDir.make()
        let board = StoreBoard(config: config)
        let click = nowMs()
        board.set(id: id, status: StoreStatus(action: .install, state: .done, title: "Installed", startedAt: click - 60_000))
        let statuses = readStatuses(statusPath(config: config))
        XCTAssertEqual(progressReply(statuses: statuses, id: id, since: click) as NSDictionary, ["state": "waiting"])

        board.set(id: id, status: progressStatus(ConvertProgress(stage: .converting, fraction: 3.0 / 7.0,
                                                          message: "Converting for Firefox"), startedAt: click + 10))
        let reply = progressReply(statuses: readStatuses(statusPath(config: config)), id: id, since: click)
        XCTAssertEqual(reply["state"] as? String, "active")
        XCTAssertEqual(reply["action"] as? String, "install")
        XCTAssertEqual(reply["title"] as? String, "Converting for Firefox")
        XCTAssertEqual(progressReply(statuses: statuses, id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", since: click)["state"]
                       as? String, "waiting")
    }

    func test_aRequestStampedJustBeforeTheClickStillCounts() {
        let click = nowMs()
        let statuses = ["x": StoreStatus(action: .install, state: .active, title: "Opening", startedAt: click - 4_000)]
        XCTAssertEqual(progressReply(statuses: statuses, id: "x", since: click)["state"] as? String, "active")
        XCTAssertEqual(progressReply(statuses: statuses, id: "x", since: click + 2_000)["state"] as? String, "waiting")
    }

    func test_theBoardPrunesHourOldStatusesAndStampsUpdates() throws {
        let config = TempDir.make()
        let old = nowMs() - StoreBoard.keptMs - 1
        let stale = StoreStatus(action: .install, state: .done, title: "Installed", startedAt: old)
        let data = try JSONEncoder().encode(["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa": stale])
        try data.write(to: statusPath(config: config))

        let board = StoreBoard(config: config)
        let before = nowMs()
        board.set(id: id, status: StoreStatus(action: .remove, state: .active, title: "Removing…", startedAt: 42))
        XCTAssertNil(board.get(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        let kept = try XCTUnwrap(board.get(id: id))
        XCTAssertEqual(kept.startedAt, 42)
        XCTAssertGreaterThanOrEqual(kept.updatedAt, before)
    }

    func test_statusesMissingOptionalFieldsStillRead() throws {
        let config = TempDir.make()
        try Data(#"{"x":{"action":"install","state":"active","title":"T","startedAt":1,"updatedAt":2}}"#.utf8)
            .write(to: statusPath(config: config))
        XCTAssertEqual(readStatuses(statusPath(config: config))["x"],
                       StoreStatus(action: .install, state: .active, title: "T", startedAt: 1, updatedAt: 2))
        try Data("garbage".utf8).write(to: statusPath(config: config))
        XCTAssertTrue(readStatuses(statusPath(config: config)).isEmpty)
    }

    func test_progressReadsAsTheWindowWordsIt() {
        XCTAssertEqual(progressStatus(.downloading("Downloading the converter"), startedAt: 1).title, "Getting Lavaduct ready")
        let download = progressStatus(.downloading("Downloading Dark Reader"), startedAt: 1)
        XCTAssertEqual(download.title, "Downloading from Chrome Web Store")
        XCTAssertEqual(download.fraction, 0.04)
        XCTAssertEqual(progressStatus(.installing, startedAt: 1).fraction, ConvertProgress.installing.fraction)
    }

    func test_outcomesReadAsThePageShowsThem() {
        let pending = ConvertResult(id: "dr@lavaduct", name: "Dark Reader", version: "4.9.99", pending: true,
                                    arrivalNote: "Arrives the next time you open Firefox.", icon: nil)
        let done = installOutcome(.success(pending), startedAt: 1)
        XCTAssertEqual(done.state, .done)
        XCTAssertEqual(done.subtitle, "Arrives the next time you open Firefox.")
        XCTAssertTrue(done.pending)
        var arrived = pending
        arrived.pending = false
        XCTAssertEqual(installOutcome(.success(arrived), startedAt: 1).subtitle, "Ready to use in Firefox")
        let spent = installOutcome(.failure(UserError(CoreText.freeLimit)), startedAt: 1)
        XCTAssertEqual(spent.state, .failed)
        XCTAssertEqual(spent.title, "Free conversions used up")
        XCTAssertEqual(installOutcome(.failure(UserError(CoreText.cancelled)), startedAt: 1).title, "Cancelled")
        let restart = removeOutcome(.failure(UserError(restartNotice)), startedAt: 1)
        XCTAssertTrue(restart.restart)
        XCTAssertEqual(restart.message, firefoxMustRestart)
        XCTAssertFalse(removeOutcome(.failure(UserError("Firefox support stopped answering. Try again.")), startedAt: 1).restart)
    }

    func test_stagingCopiesTheAddOnWithTheAppsVersion() throws {
        let tmp = TempDir.make()
        let addon = tmp.appendingPathComponent("store-button", isDirectory: true)
        try FileManager.default.createDirectory(at: addon, withIntermediateDirectories: true)
        try Data(#"{"version":"0.0.0","name":"Lavaduct"}"#.utf8).write(to: addon.appendingPathComponent("manifest.json"))
        try Data("// page".utf8).write(to: addon.appendingPathComponent("content.js"))
        let files = ButtonFiles(addon: addon, host: nil, manifest: nil, version: "2.1.0")
        let staged = try stage(files, dir: tmp.appendingPathComponent("staged", isDirectory: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.appendingPathComponent("content.js").path))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: staged.appendingPathComponent("manifest.json"))) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? String, "2.1.0")
    }

    func test_registeringWritesTheManifestAndUnregisteringTakesItAway() throws {
        let tmp = TempDir.make()
        let path = tmp.appendingPathComponent("NativeMessagingHosts/com.wodiom.lavaduct.json")
        let files = ButtonFiles(addon: nil, host: URL(fileURLWithPath: "/Apps/Lavaduct.app/Contents/Helpers/LavaductHelper"),
                                manifest: path, version: "1.0.0")
        try registerHost(files)
        XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), hostManifest(host: files.host!))
        unregisterHost(files)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertThrowsError(try registerHost(ButtonFiles(addon: nil, host: nil, manifest: path, version: "1.0.0"))) {
            XCTAssertEqual($0 as? UserError, UserError(StoreButtonText.buttonMissing))
        }
    }

    func test_theButtonIsOnInTheChosenProfileAndStaleCopiesAreFound() {
        func button(_ profile: String, _ version: String) -> PersistAddon {
            PersistAddon(id: StoreButtonText.buttonId, name: "Lavaduct", version: version, profilePath: profile,
                         dir: "/d", firefox: "/f")
        }
        let other = PersistAddon(id: "dr@lavaduct", name: "Dark Reader", version: "1", profilePath: "/p2", dir: "/d",
                                 firefox: "/f")
        let kept = [button("/p1", "1.0.0"), other, button("/p3", "0.9.0")]
        XCTAssertTrue(buttonOn(kept: kept, profilePath: "/p1"))
        XCTAssertFalse(buttonOn(kept: kept, profilePath: "/p2"))
        XCTAssertTrue(buttonOn(kept: kept, profilePath: nil))
        XCTAssertFalse(buttonOn(kept: [other], profilePath: nil))
        XCTAssertEqual(staleButtons(kept: kept, version: "1.0.0").map(\.profilePath), ["/p3"])
    }

    func test_storeInstalledReadsFirefoxRecordsOnly() {
        var firefox = ConversionRecord.firefox(name: "Dark Reader", sourcePath: "/s.crx", appName: "Dark Reader")
        firefox.storeId = id
        var safari = ConversionRecord(name: "Other", sourcePath: "/o.crx", date: Date())
        safari.storeId = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        XCTAssertTrue(storeInstalled(history: [firefox, safari], id: id))
        XCTAssertFalse(storeInstalled(history: [firefox, safari], id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
    }
}
