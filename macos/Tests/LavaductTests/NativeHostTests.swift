import XCTest
@testable import Lavaduct

/// The native host's protocol, which lives in StoreStatus.swift so the app's
/// tests reach the same code LavaductHelper runs.
final class NativeHostTests: XCTestCase {
    private let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"

    private struct Refused: Error {}

    /// A message as the host receives it: framed, then read back, so its
    /// values are the types JSON parsing makes.
    private func received(_ message: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(NativeMessaging.readMessage(NativeMessaging.frame(message)))
    }

    private func reply(_ message: [String: Any], config: URL,
                       launch: (URL) throws -> Void = { _ in XCTFail("nothing should start") }) throws -> NSDictionary {
        NativeMessaging.handle(try received(message), config: config, launch: launch) as NSDictionary
    }

    func test_knowsWhenFirefoxStartedIt() {
        let manifest = "/Users/sam/Library/Application Support/Mozilla/NativeMessagingHosts/com.wodiom.lavaduct.json"
        XCTAssertTrue(NativeMessaging.launchedByFirefox(["LavaductHelper", manifest, StoreButtonText.buttonId]))
        XCTAssertFalse(NativeMessaging.launchedByFirefox(["LavaductHelper", manifest, "someone@else"]))
        XCTAssertFalse(NativeMessaging.launchedByFirefox(["LavaductHelper", "/tmp/other.json", StoreButtonText.buttonId]))
        XCTAssertFalse(NativeMessaging.launchedByFirefox(["LavaductHelper", "agent"]))
    }

    func test_framesRoundTripAndBadInputIsTurnedAway() throws {
        let message: [String: Any] = ["type": "installed", "id": id]
        let framed = NativeMessaging.frame(message)
        let length = framed.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(Int(length), framed.count - 4)
        XCTAssertEqual(NativeMessaging.readMessage(framed) as NSDictionary?, message as NSDictionary)

        XCTAssertNil(NativeMessaging.readMessage(Data([5, 0, 0])))
        let array = try JSONSerialization.data(withJSONObject: [1, 2])
        XCTAssertNil(NativeMessaging.readMessage(withUnsafeBytes(of: UInt32(array.count)) { Data($0) } + array))
        XCTAssertNil(NativeMessaging.readMessage(NativeMessaging.frame(["type": "x"]).dropLast()))
        XCTAssertNil(NativeMessaging.readMessage(Data([0, 0, 0, 0])))
        let huge = withUnsafeBytes(of: UInt32(NativeMessaging.maxMessage + 1)) { Data($0) } + Data("{}".utf8)
        XCTAssertNil(NativeMessaging.readMessage(huge))
    }

    func test_installsAndRemovalsHandTheAppALink() throws {
        let config = TempDir.make()
        var launched: [URL] = []
        let launch: (URL) throws -> Void = { launched.append($0) }
        XCTAssertEqual(try reply(["type": "install", "id": id, "name": " Dark Reader "], config: config, launch: launch),
                       ["ok": true])
        XCTAssertEqual(try reply(["type": "remove", "id": id, "restart": true], config: config, launch: launch),
                       ["ok": true])
        XCTAssertEqual(try reply(["type": "remove", "id": id, "restart": 1], config: config, launch: launch),
                       ["ok": true])
        XCTAssertEqual(launched.map { StoreRequest(url: $0) }, [
            .install(id: id, name: "Dark Reader"),
            .remove(id: id, restart: true),
            .remove(id: id, restart: false),
        ])

        let failing = try reply(["type": "install", "id": id], config: config) { _ in
            throw UserError("Couldn't open Lavaduct: gone")
        }
        XCTAssertEqual(failing["ok"] as? Bool, false)
        XCTAssertEqual(failing["error"] as? String, "Couldn't open Lavaduct: gone")
    }

    func test_answersInstalledFromTheHistoryAndRefusesStrangers() throws {
        let config = TempDir.make()
        XCTAssertEqual(try reply(["type": "installed", "id": id], config: config), ["installed": false])

        let history = History(url: config.appendingPathComponent("history.json"))
        var record = ConversionRecord.firefox(name: "Dark Reader", sourcePath: "/sources/Dark Reader.crx",
                                              appName: "Dark Reader")
        record.storeId = id
        history.add(record)
        XCTAssertEqual(try reply(["type": "installed", "id": id], config: config), ["installed": true])

        XCTAssertEqual(try reply(["type": "install", "id": "../../x"], config: config)["state"] as? String, "unknown")
        XCTAssertEqual(try reply(["type": "install"], config: config)["state"] as? String, "unknown")
        XCTAssertEqual(try reply(["type": "open", "id": id], config: config),
                       ["state": "unknown", "error": "Unknown request type: open"])
        XCTAssertEqual(try reply(["id": id], config: config)["error"] as? String, "Unknown request type: none")
        XCTAssertEqual(try reply(["type": "progress", "id": id, "since": 0], config: config), ["state": "waiting"])
    }

    func test_progressAnswersFromTheStatusFileForThisClick() throws {
        let config = TempDir.make()
        let click = nowMs()
        StoreBoard(config: config).set(id: id, status: progressStatus(.staging, startedAt: click + 5))
        let current = try reply(["type": "progress", "id": id, "since": click], config: config)
        XCTAssertEqual(current["state"] as? String, "active")
        XCTAssertEqual(current["title"] as? String, "Converting for Firefox")
        XCTAssertEqual(try reply(["type": "progress", "id": id, "since": click + 60_000], config: config),
                       ["state": "waiting"])
    }
}
