import XCTest
@testable import Lavaduct

/// HelperAgent is compiled into LavaductHelper, not the app, so this checks
/// the layout it relies on: what the helper looks for two levels up from
/// `Contents/Helpers/LavaductHelper` is where `Runtime.locate` finds it.
final class HelperAgentTests: XCTestCase {
    func testTheHelpersRuntimeIsTheAppsBundledOne() throws {
        let contents = TempDir.make().appendingPathComponent("Lavaduct.app/Contents")
        for file in ["Helpers/LavaductHelper", "Resources/node/node", "Resources/firefox/persist.mjs"] {
            let url = contents.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        let runtime = Runtime.locate(resources: contents.appendingPathComponent("Resources"))
        let helper = contents.appendingPathComponent("Helpers/LavaductHelper")
        let fromHelper = helper.deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(runtime.node?.path, fromHelper.appendingPathComponent("Resources/node/node").path)
        XCTAssertEqual(runtime.persist?.path, fromHelper.appendingPathComponent("Resources/firefox/persist.mjs").path)
    }
}
