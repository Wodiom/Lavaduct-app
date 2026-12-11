import XCTest
@testable import Lavaduct

/// Setup never gets past Full Disk Access while it's missing, and comes back
/// for it alone.
@MainActor
final class SetupFlowTests: XCTestCase {
    private func model(needsDiskAccess: Bool) async -> (AppModel, TourBackend) {
        let backend = TourBackend()
        backend.setupDone = false
        backend.setup.needsDiskAccess = needsDiskAccess
        let model = AppModel(backend: backend)
        await model.loadSetup()
        return (model, backend)
    }

    func test_skippingTheLastStepsLandsOnDiskAccessWhileItsMissing() async {
        let (model, _) = await model(needsDiskAccess: true)
        let flow = model.flow
        flow.showForTour(.firefoxStoreButton)
        flow.next()
        XCTAssertEqual(flow.step, .license)
        flow.next()
        XCTAssertEqual(flow.step, .diskAccess)
        XCTAssertFalse(flow.showingWelcome)
    }

    func test_skippingTheLastStepWithAccessEndsOnWelcome() async {
        let (model, _) = await model(needsDiskAccess: false)
        let flow = model.flow
        flow.showForTour(.license)
        flow.next()
        XCTAssertTrue(flow.showingWelcome)
    }

    func test_missingAccessLaterBringsSetupBackOnThatStepUntilGranted() async {
        let (model, backend) = await model(needsDiskAccess: true)
        let flow = model.flow
        XCTAssertTrue(flow.isActive)
        XCTAssertTrue(flow.returning)
        XCTAssertEqual(flow.step, .diskAccess)

        flow.next()
        XCTAssertTrue(flow.isActive, "no way past it while access is missing")

        backend.setup.needsDiskAccess = false
        await model.loadSetup()
        flow.next()
        XCTAssertFalse(flow.isActive)
        XCTAssertTrue(backend.setupDone)
    }
}
