import XCTest
@testable import Lavaduct

/// Any web page or app can open a lavaduct:// link, so only the Add to
/// Firefox button's links run without asking.
@MainActor
final class StoreLinkTests: XCTestCase {
    private let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"

    func test_aLinkFromOutsideTheButtonAsksBeforeInstalling() {
        let model = AppModel(backend: TourBackend())
        model.handle(NativeMessaging.installURL(id: id, name: "Dark Reader"), fromButton: false)
        XCTAssertEqual(model.linkQuestion, .init(request: .install(id: id, name: "Dark Reader"), name: "Dark Reader"))
    }

    func test_theButtonsOwnLinksDontAsk() {
        let model = AppModel(backend: TourBackend())
        model.handle(NativeMessaging.installURL(id: id, name: nil), fromButton: true)
        model.handle(NativeMessaging.removeURL(id: id, restart: false), fromButton: true)
        XCTAssertNil(model.linkQuestion)
    }

    func test_aRemovalWithNothingToRemoveAsksNothing() {
        let model = AppModel(backend: TourBackend())
        model.handle(NativeMessaging.removeURL(id: id, restart: false), fromButton: false)
        XCTAssertNil(model.linkQuestion)
    }
}
