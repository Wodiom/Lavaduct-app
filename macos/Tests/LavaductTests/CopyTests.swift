import XCTest
@testable import Lavaduct

/// The window's words and the small rules behind them (the Tauri app's copy.test.ts and screen tests).
final class CopyTests: XCTestCase {
    private let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"
    private let day: TimeInterval = 86_400

    private func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: iso)!
    }

    private func addon(_ name: String, removesAt: Date? = nil, version: String = "1.0",
                       profile: String = "/p/default", lastLoad: Date? = nil) -> InstalledAddon {
        InstalledAddon(id: name, name: name, version: version, profilePath: profile, lastLoad: lastLoad, removesAt: removesAt, icon: nil)
    }

    // MARK: Store links

    func test_storeLinkReadsBothStoreHostsAndABareId() {
        XCTAssertEqual(Copy.storeLink("https://chromewebstore.google.com/detail/dark-reader/\(id)"),
                       StoreLink(source: "https://chromewebstore.google.com/detail/dark-reader/\(id)", id: id, name: "Dark Reader"))
        XCTAssertEqual(Copy.storeLink("https://chrome.google.com/webstore/detail/dark-reader/\(id)?hl=en")?.id, id)
        XCTAssertEqual(Copy.storeLink("https://chromewebstore.google.com/detail/\(id)")?.name, id)
        XCTAssertEqual(Copy.storeLink("  \(id)  ")?.source, id)
    }

    func test_storeLinkRefusesAnythingElse() {
        XCTAssertNil(Copy.storeLink("https://example.com/detail/x/\(id)"))
        XCTAssertNil(Copy.storeLink("https://chromewebstore.google.com/detail/x/abc"))
        XCTAssertNil(Copy.storeLink("not a link"))
        XCTAssertNil(Copy.storeLink("chromewebstore.google.com/detail/x/\(id)"))
    }

    // MARK: Converting

    func test_failedHeadlineNamesTheStepARunFailedIn() {
        XCTAssertEqual(Copy.failedHeadline(nil), "Conversion failed")
        XCTAssertEqual(Copy.failedHeadline(.done), "Conversion failed")
        XCTAssertEqual(Copy.failedHeadline(.converting), "Failed while converting for Firefox")
        XCTAssertEqual(Copy.failedHeadline(.installing), "Failed while adding to Firefox")
    }

    func test_sourceNameIsTheFileName() {
        XCTAssertEqual(Copy.sourceName("C:\\Users\\sam\\Downloads\\Dark Reader.crx"), "Dark Reader")
        XCTAssertEqual(Copy.sourceName("/home/sam/ext/unpacked/"), "unpacked")
        XCTAssertEqual(Copy.sourceName("/tmp/Ext.ZIP"), "Ext")
    }

    func test_aManifestStandsForItsFolder() {
        XCTAssertEqual(Copy.sourcePath(URL(fileURLWithPath: "/tmp/ext/manifest.json")), "/tmp/ext")
        XCTAssertEqual(Copy.sourcePath(URL(fileURLWithPath: "/tmp/ext.crx")), "/tmp/ext.crx")
    }

    // MARK: Firefox

    func test_profilesAreLabelledAsThePickerDoes() {
        XCTAssertEqual(Copy.profileLabel(FirefoxProfile(name: "work", path: "/p", isDefault: false, inUse: false)), "work")
        XCTAssertEqual(Copy.profileLabel(FirefoxProfile(name: "default", path: "/p", isDefault: true, inUse: true)),
                       "default — Firefox's default, open now")
    }

    func test_firefoxIsNamedByItsChannel() {
        XCTAssertEqual(Copy.firefoxName(channel: "release"), "Firefox")
        XCTAssertEqual(Copy.firefoxName(channel: ""), "Firefox")
        XCTAssertEqual(Copy.firefoxName(channel: "nightly"), "Firefox Nightly")
    }

    func test_profileNameFallsBackToTheFolder() {
        let profiles = [FirefoxProfile(name: "work", path: "/p/abc.work", isDefault: false, inUse: false)]
        XCTAssertEqual(Copy.profileName("/p/abc.work", profiles: profiles), "work")
        XCTAssertEqual(Copy.profileName("/p/xyz.default-release", profiles: profiles), "xyz.default-release")
    }

    // MARK: Free plan

    func test_freePlanDaysCountAsTheWarningsDo() {
        let now = date("2026-11-11T12:00:00Z")
        XCTAssertEqual(Copy.daysLeft(now.addingTimeInterval(2.2 * day), now: now), 3)
        XCTAssertEqual(Copy.removalLine(now.addingTimeInterval(0.5 * day), now: now), "Removed tomorrow")
        XCTAssertEqual(Copy.removalLine(now.addingTimeInterval(6.5 * day), now: now), "Removed in 7 days")
        XCTAssertEqual(Copy.removalLine(now.addingTimeInterval(-day), now: now), "Removal pending")
        XCTAssertEqual(Copy.removalWarning(name: "Dark Reader", days: 1), "Dark Reader will be removed tomorrow")
        XCTAssertEqual(Copy.removalWarning(name: "Dark Reader", days: 3), "Dark Reader will be removed in 3 days")
    }

    func test_rowsSayTheVersionOrTheRemoval() {
        let now = date("2026-11-11T12:00:00Z")
        XCTAssertEqual(Copy.addonStatus(addon("A", version: "4.9"), now: now), "Version 4.9")
        XCTAssertEqual(Copy.addonStatus(addon("A", removesAt: now.addingTimeInterval(3 * day)), now: now), "Removed in 3 days")
    }

    func test_recentListPutsTheSoonestRemovalFirstAndKeepsTheRestInOrder() {
        let now = date("2026-11-11T12:00:00Z")
        let list = [addon("Kept 1"), addon("Late", removesAt: now.addingTimeInterval(6 * day)),
                    addon("Kept 2"), addon("Soon", removesAt: now.addingTimeInterval(day))]
        XCTAssertEqual(Copy.recentOrder(list).map(\.name), ["Soon", "Late", "Kept 1", "Kept 2"])
    }

    func test_bannerShowsTheNextRemovalOnceItsThreeDaysOut() {
        let now = date("2026-11-11T12:00:00Z")
        let far = [addon("Far", removesAt: now.addingTimeInterval(5 * day))]
        XCTAssertNil(Copy.dueRemoval(installed: far, warning: nil, now: now))
        let near = far + [addon("Near", removesAt: now.addingTimeInterval(2.5 * day))]
        XCTAssertEqual(Copy.dueRemoval(installed: near, warning: nil, now: now)?.name, "Near")
        XCTAssertEqual(Copy.dueRemoval(installed: near, warning: nil, now: now)?.daysLeft, 3)
        // A warning the free plan just sent wins.
        XCTAssertEqual(Copy.dueRemoval(installed: near, warning: ("Sent", 1), now: now)?.name, "Sent")
    }

    // MARK: Settings

    func test_loadedAgoReadsLikeRelativeDateTimeFormatter() {
        let now = date("2026-11-11T12:00:00Z")
        XCTAssertEqual(Copy.loadedAgo(nil, now: now), "Not loaded yet")
        XCTAssertEqual(Copy.loadedAgo(date("2026-11-11T08:00:00Z"), now: now), "Loaded 4 hours ago")
        XCTAssertEqual(Copy.loadedAgo(date("2026-11-09T12:00:00Z"), now: now), "Loaded 2 days ago")
        XCTAssertEqual(Copy.loadedAgo(date("2026-11-11T11:59:30Z"), now: now), "Loaded 30 seconds ago")
        XCTAssertEqual(Copy.loadedAgo(date("2026-11-11T11:59:00Z"), now: now), "Loaded 1 minute ago")
        // A load stamped in the future reads as now.
        XCTAssertEqual(Copy.loadedAgo(date("2026-11-11T13:00:00Z"), now: now), "Loaded in 0 seconds")
    }

    func test_downloadIsWordedWithOrWithoutASize() {
        XCTAssertEqual(Copy.downloadStatus(downloaded: 2_500_000, total: nil), "Downloading… 2.5 MB")
        XCTAssertEqual(Copy.downloadStatus(downloaded: 15, total: 10), "Downloading… 100%")
        XCTAssertEqual(Copy.downloadStatus(downloaded: 40, total: 100), "Downloading… 40%")
    }

    func test_pageHistoryMovesBackAndForwardLikeSystemSettings() {
        var history = PageHistory(SettingsTab.general)
        XCTAssertFalse(history.canBack)
        history.go(.license)
        history.go(.extensions)
        history.step(-1)
        XCTAssertEqual(history.current, .license)
        XCTAssertTrue(history.canForward)
        // A new page drops what was ahead.
        history.go(.general)
        XCTAssertFalse(history.canForward)
        XCTAssertEqual(history.visited, [.general, .license, .general])
        history.go(.general)
        XCTAssertEqual(history.visited.count, 3)
        history.step(-5)
        XCTAssertEqual(history.current, .general)
        XCTAssertEqual(history.index, 2)
    }

    // MARK: Progress

    private func run(from: Double, _ fraction: Double, finishing: Bool, ticks: Int) -> Double {
        (0..<ticks).reduce(from) { value, _ in ProgressModel.next(value, fraction: fraction, finishing: finishing) }
    }

    func test_progressCatchesUpQuicklyWhenTheRealPhaseIsAhead() {
        XCTAssertGreaterThan(run(from: 0, 0.5, finishing: false, ticks: 20), 0.49)
    }

    func test_progressCreepsPastASlowPhaseButStopsAtASoftCeiling() {
        let after = run(from: 0.5, 0.5, finishing: false, ticks: 2000)
        XCTAssertGreaterThan(after, 0.5)
        XCTAssertEqual(after, 0.56, accuracy: 1e-5)
    }

    func test_progressCreepsMoreSlowlyTheHigherItIs() {
        XCTAssertLessThan(ProgressModel.next(0.8, fraction: 0.8, finishing: false) - 0.8,
                          ProgressModel.next(0.2, fraction: 0.2, finishing: false) - 0.2)
    }

    func test_progressNeverPassesItsCeilings() {
        XCTAssertEqual(run(from: 0.96, 0.96, finishing: false, ticks: 5000), 0.985, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(run(from: 0, 1, finishing: false, ticks: 5000), 0.995)
    }

    func test_progressRacesToExactlyFullOnceFinishing() {
        XCTAssertEqual(run(from: 0.3, 0.3, finishing: true, ticks: 40), 1)
    }

    func test_absorbedPartsFollowTheStage() {
        XCTAssertEqual(Copy.absorbed(by: nil), 0)
        XCTAssertEqual(Copy.absorbed(by: .downloading), 0)
        XCTAssertEqual(Copy.absorbed(by: .converting), 2)
        XCTAssertEqual(Copy.absorbed(by: .installing), 5)
    }
}
