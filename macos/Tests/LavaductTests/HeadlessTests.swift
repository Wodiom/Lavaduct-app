import XCTest
@testable import Lavaduct

final class HeadlessTests: XCTestCase {
    private func parse(_ args: [String]) -> Result<Headless.Request, Headless.ParseError>? {
        Headless.request(["Lavaduct"] + args)
    }

    func testWithoutConvertTheAppOpens() {
        XCTAssertNil(parse([]))
        XCTAssertNil(parse(["--profile", "/p"]))
    }

    func testReadsTheSourceAndChoices() {
        let parsed = parse(["--profile", "/p", "--convert", "gebbhagfogifgggkldgodflihgfeippi", "--firefox", "/ff"])
        XCTAssertEqual(parsed, .success(Headless.Request(source: "gebbhagfogifgggkldgodflihgfeippi", profile: "/p", firefox: "/ff")))
    }

    func testRefusesMissingValuesAndStrangers() {
        for args in [["--convert"], ["--convert", ""], ["--convert", "x", "--quiet"]] {
            guard case .failure = parse(args) else { return XCTFail("accepted \(args)") }
        }
    }

    func testPrintsTheResultTheWayTheTauriAppDoes() throws {
        let result = ConvertResult(id: "a@lavaduct", name: "Dark Reader", version: "4.9", pending: true,
                                   arrivalNote: "Arrives the next time you open Firefox.", icon: nil)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Headless.json(result).utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, true)
        XCTAssertEqual(object["id"] as? String, "a@lavaduct")
        XCTAssertEqual(object["pending"] as? Bool, true)
        XCTAssertEqual(object["arrivalNote"] as? String, "Arrives the next time you open Firefox.")
        XCTAssertTrue(object["icon"] is NSNull)
    }
}
