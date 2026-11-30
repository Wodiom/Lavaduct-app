@testable import Lavaduct
import XCTest

private final class FakeConversions: FreeConversions, @unchecked Sendable {
    private let lock = NSLock()
    private var _addons: [FreeAddon]
    /// Ids Firefox won't release.
    private var _stuck: Set<UUID> = []
    private var _removals = 0
    /// The first removal pass waits this long, so a sync can land mid-sweep.
    let firstPassDelay: UInt64

    init(_ addons: [FreeAddon], firstPassDelayMs: UInt64 = 0) {
        _addons = addons
        firstPassDelay = firstPassDelayMs * 1_000_000
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var addons: [FreeAddon] { locked { _addons } }
    var removals: Int { locked { _removals } }
    func add(_ addon: FreeAddon) { locked { _addons.append(addon) } }
    func stick(_ id: UUID) { locked { _ = _stuck.insert(id) } }

    func pendingRemovals() async -> [FreeAddon] { addons }

    func keepAll() async { locked { _addons.removeAll() } }

    func removeExpired(now: Date) async -> [FreeAddon] {
        let first = locked { () -> Bool in
            _removals += 1
            return _removals == 1
        }
        if first && firstPassDelay > 0 { try? await Task.sleep(nanoseconds: firstPassDelay) }
        return locked {
            let gone = _addons.filter { ($0.removesAt.map { $0 <= now } ?? false) && !_stuck.contains($0.id) }
            _addons.removeAll { addon in gone.contains { $0.id == addon.id } }
            return gone
        }
    }
}

private final class FakeLicense: Entitlement, @unchecked Sendable {
    var answered = true
    var unlimited = false
    func hasLaunchAnswer() -> Bool { answered }
    func firefoxUnlimited() -> Bool { unlimited }
}

private final class RecordingNotifier: FreePlanNotifier, @unchecked Sendable {
    private let lock = NSLock()
    private var _warnings: [Warning] = []
    private var _removed: [String] = []
    private var _changed = 0

    func warn(_ warning: Warning) { lock.lock(); _warnings.append(warning); lock.unlock() }
    func removed(name: String) { lock.lock(); _removed.append(name); lock.unlock() }
    func changed() { lock.lock(); _changed += 1; lock.unlock() }

    /// The warnings so far, emptied.
    func takeWarnings() -> [Warning] {
        lock.lock()
        defer { lock.unlock() }
        let warnings = _warnings
        _warnings = []
        return warnings
    }

    var removedNames: [String] { lock.lock(); defer { lock.unlock() }; return _removed }
    var changedCount: Int { lock.lock(); defer { lock.unlock() }; return _changed }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ time: Date) { self.time = time }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return time }
        set { lock.lock(); time = newValue; lock.unlock() }
    }
}

private struct Harness {
    let plan: FreePlan
    let conversions: FakeConversions
    let license = FakeLicense()
    let notifier = RecordingNotifier()
    let clock = TestClock(LicenseFixtures.now)

    init(_ conversions: FakeConversions, stateURL: URL = TempDir.make().appendingPathComponent("free-plan.json")) {
        self.conversions = conversions
        let clock = self.clock
        plan = FreePlan(conversions: conversions, entitlement: license, notifier: notifier, stateURL: stateURL,
                        clock: { clock.now })
    }
}

final class FreePlanTests: XCTestCase {
    private let now = LicenseFixtures.now
    private let day = LicenseFixtures.day
    private let hour: TimeInterval = 3_600

    /// Stable ids per test name, so warnings can be told apart.
    private let a = UUID()
    private let b = UUID()

    private func addon(_ id: UUID, _ name: String, _ removesAt: Date) -> FreeAddon {
        FreeAddon(id: id, name: name, removesAt: removesAt)
    }

    func testALicensedConversionIsKeptAndAFreeOneGoesInAWeek() {
        XCTAssertNil(removalDate(unlimited: true, now: now))
        XCTAssertEqual(removalDate(unlimited: false, now: now), now + 7 * day)
    }

    func testNextSweepDateCases() {
        let at = { (s: TimeInterval) in self.now + s }
        XCTAssertEqual(nextSweepDate([at(-60)], now: now), at(3_600))
        XCTAssertEqual(nextSweepDate([at(7_200), at(60)], now: now), at(60))
        XCTAssertEqual(nextSweepDate([at(-1), at(120)], now: now), at(120))
        XCTAssertNil(nextSweepDate([], now: now))
    }

    func testAnExpiredFreeAddonIsRemoved() async {
        let h = Harness(FakeConversions([addon(a, "Dark Reader", now - 60)]))
        let removed = await h.plan.runSync()
        XCTAssertEqual(removed.map(\.name), ["Dark Reader"])
        XCTAssertEqual(h.notifier.removedNames, ["Dark Reader"])
        XCTAssertTrue(h.conversions.addons.isEmpty)
        XCTAssertNil(h.plan.nextWake)
    }

    func testAnAddonFirefoxWontReleaseIsKeptAndRetriedInAnHour() async {
        let conversions = FakeConversions([addon(a, "Dark Reader", now - 60)])
        conversions.stick(a)
        let h = Harness(conversions)
        let removed = await h.plan.runSync()
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(h.conversions.addons.count, 1)
        XCTAssertTrue(h.notifier.removedNames.isEmpty)
        XCTAssertEqual(h.plan.nextWake, now + hour)
    }

    func testAFirefoxLicenseKeepsEveryAddon() async {
        let h = Harness(FakeConversions([addon(a, "Dark Reader", now - 60)]))
        h.license.unlimited = true
        let removed = await h.plan.runSync()
        XCTAssertTrue(removed.isEmpty)
        XCTAssertTrue(h.notifier.removedNames.isEmpty)
        XCTAssertEqual(h.notifier.changedCount, 1)
        XCTAssertEqual(h.conversions.removals, 1)
        XCTAssertNil(h.plan.nextWake)
    }

    func testNothingIsSweptBeforeTheLicenseCheckAnswers() async {
        let h = Harness(FakeConversions([addon(a, "Dark Reader", now - 60)]))
        h.license.answered = false
        let removed = await h.plan.runSync()
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(h.conversions.removals, 0)
        XCTAssertEqual(h.conversions.addons.count, 1)
    }

    func testASyncDuringASweepMakesItGoAgain() async throws {
        let h = Harness(FakeConversions([], firstPassDelayMs: 150))
        let plan = h.plan
        let first = Task { await plan.runSync() }
        try await Task.sleep(nanoseconds: 30_000_000)
        let late = UUID()
        h.conversions.add(addon(late, "Late", now - 1))
        let second = await h.plan.runSync()
        XCTAssertTrue(second.isEmpty, "the second call doesn't sweep itself")
        let removed = await first.value
        XCTAssertEqual(removed.map(\.id), [late])
        XCTAssertEqual(h.conversions.removals, 2)
    }

    func testWarningsComeAtThreeDaysAndOneDayLeftOnceEach() async {
        let removesAt = now + 7 * day
        let h = Harness(FakeConversions([addon(a, "Dark Reader", removesAt)]))

        await h.plan.runSync()
        XCTAssertTrue(h.notifier.takeWarnings().isEmpty)
        XCTAssertEqual(h.plan.nextWake, removesAt - 3 * day)

        h.clock.now = removesAt - 3 * day
        await h.plan.runSync()
        var warnings = h.notifier.takeWarnings()
        XCTAssertEqual(warnings, [Warning(name: "Dark Reader", daysLeft: 3)])
        XCTAssertEqual(warnings.first?.title, "Dark Reader will be removed in 3 days")
        XCTAssertEqual(h.plan.nextWake, removesAt - day)

        h.clock.now = removesAt - 2 * day
        await h.plan.runSync()
        XCTAssertTrue(h.notifier.takeWarnings().isEmpty, "sent once")

        h.clock.now = removesAt - day + 5 * 60
        await h.plan.runSync()
        warnings = h.notifier.takeWarnings()
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.title, "Dark Reader will be removed tomorrow")
        XCTAssertEqual(h.plan.nextWake, removesAt)
    }

    func testWarningsSentStaySentAcrossLaunches() async {
        let removesAt = now + 2 * day
        let file = TempDir.make().appendingPathComponent("free-plan.json")
        let first = Harness(FakeConversions([addon(a, "Dark Reader", removesAt)]), stateURL: file)
        await first.plan.runSync()
        XCTAssertEqual(first.notifier.takeWarnings().count, 1)
        let again = Harness(FakeConversions([addon(a, "Dark Reader", removesAt)]), stateURL: file)
        await again.plan.runSync()
        XCTAssertTrue(again.notifier.takeWarnings().isEmpty)
    }

    func testALateLaunchSendsOneWarningWithTheDaysActuallyLeft() async {
        let h = Harness(FakeConversions([
            addon(a, "Dark Reader", now + 20 * hour),
            addon(b, "uBlock", now + 50 * hour),
        ]))
        await h.plan.runSync()
        let warnings = h.notifier.takeWarnings()
        XCTAssertEqual(warnings.map(\.name), ["Dark Reader", "uBlock"])
        XCTAssertEqual(warnings.map(\.daysLeft), [1, 3])
    }

    func testNoWarningForARemovalAlreadyDue() {
        let (due, _) = dueWarnings([addon(a, "Dark Reader", now - 60)], now: now, warned: [])
        XCTAssertTrue(due.isEmpty)
    }

    func testWarningsForAddonsGoneAreForgotten() {
        let gone = UUID()
        let warned: Set<String> = ["\(gone.uuidString)-3", "\(a.uuidString)-3"]
        let (_, sent) = dueWarnings([addon(a, "Dark Reader", now + 2 * day)], now: now, warned: warned)
        XCTAssertEqual(sent, ["\(a.uuidString)-3"])
    }

    func testAnAddonWithoutADateIsNeverWarnedAbout() {
        let (due, sent) = dueWarnings([FreeAddon(id: a, name: "Kept", removesAt: nil)], now: now, warned: [])
        XCTAssertTrue(due.isEmpty)
        XCTAssertTrue(sent.isEmpty)
    }

    func testDaysLeftRoundUp() {
        XCTAssertEqual(freeDaysLeft(now + 30 * hour, now: now), 2)
        XCTAssertEqual(freeDaysLeft(now + 3 * day, now: now), 3)
        XCTAssertEqual(freeDaysLeft(now + 60, now: now), 1)
    }
}
