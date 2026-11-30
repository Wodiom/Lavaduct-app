@testable import Lavaduct
import XCTest

final class LicenseManagerTests: XCTestCase {
    private let now = LicenseFixtures.now
    private let day = LicenseFixtures.day

    private func key(_ tier: LicenseTier, validated: Date? = nil) -> StoredKey {
        LicenseFixtures.key(tier, validated: validated ?? now)
    }

    func testFirefoxAndMixedKeysUnlockFirefoxAndSafariDoesnt() async {
        for (tier, unlimited) in [(LicenseTier.firefox, true), (.mixed, true), (.safari, false)] {
            let f = await LicenseFixture.checked(key(tier))
            XCTAssertEqual(f.license.firefoxUnlimited(), unlimited, "\(tier)")
            XCTAssertEqual(f.license.status().tier, tier)
        }
        let f = await LicenseFixture.checked(nil)
        XCTAssertFalse(f.license.firefoxUnlimited())
        XCTAssertTrue(f.license.hasLaunchAnswer())
    }

    func testTheSavedKeyCountsBeforeTheLaunchCheckAnswers() {
        let f = LicenseFixture(key(.firefox))
        XCTAssertFalse(f.license.hasLaunchAnswer())
        XCTAssertTrue(f.license.firefoxUnlimited())
    }

    func testOfflineLaunchKeepsAKeyForFourteenDays() async {
        let fresh = key(.firefox, validated: now - day * 13)
        var f = await LicenseFixture.checked(fresh)
        XCTAssertTrue(f.license.firefoxUnlimited())
        XCTAssertNil(f.license.status().problem)

        let stale = key(.firefox, validated: now - day * 15)
        f = await LicenseFixture.checked(stale)
        XCTAssertFalse(f.license.firefoxUnlimited())
        XCTAssertEqual(f.store().load(), stale, "nothing is deleted while offline")
        XCTAssertEqual(f.license.status().problem, uncheckedTooLong)
    }

    func testRejectedKeyIsDroppedWithPolarsWords() async {
        let stored = key(.mixed)
        let polar = FakePolar()
        polar.validates(stored.key, .failure(.rejected("License key is no longer active.")))
        let f = await LicenseFixture.checked(stored, polar: polar)
        let status = f.license.status()
        XCTAssertNil(status.tier)
        XCTAssertFalse(status.firefoxUnlimited)
        XCTAssertEqual(status.problem,
                       "Your Mixed license key no longer works on this computer. License key is no longer active.")
        XCTAssertNil(f.store().load())
        XCTAssertNil(f.secrets.key)
    }

    func testUnknownKeyOnLaunchIsDropped() async {
        let stored = key(.firefox)
        let polar = FakePolar()
        polar.validates(stored.key, .failure(.unknownKey))
        let f = await LicenseFixture.checked(stored, polar: polar)
        XCTAssertEqual(f.license.status().problem, "Your Firefox license key no longer works on this computer.")
    }

    func testGoodCheckRestartsTheGraceAndIsSaved() async throws {
        let stored = key(.firefox, validated: now - day * 10)
        let polar = FakePolar()
        polar.validates(stored.key, .success(LicenseFixtures.benefit(.mixed)))
        let f = await LicenseFixture.checked(stored, polar: polar)
        let saved = try XCTUnwrap(f.store().load())
        XCTAssertEqual(saved.lastValidated, now)
        XCTAssertEqual(saved.tier, .mixed)
    }

    func testUnknownBenefitOnLaunchKeepsTheKeyAsItWas() async {
        let stored = key(.firefox, validated: now - day * 10)
        let polar = FakePolar()
        polar.validates(stored.key, .success("benefit-nobody-configured"))
        let f = await LicenseFixture.checked(stored, polar: polar)
        XCTAssertEqual(f.store().load(), stored, "kept, with its last good check unchanged")
        XCTAssertTrue(f.license.firefoxUnlimited())
        XCTAssertNil(f.license.status().problem)
    }

    func testKeyAddedDuringTheLaunchCheckIsKept() async throws {
        let slow = key(.firefox)
        let polar = FakePolar()
        polar.slow(slow.key)
        polar.validates(slow.key, .failure(.rejected("Revoked.")))
        polar.activates(.success(PolarActivation(activationId: "act-new", benefitId: LicenseFixtures.benefit(.mixed))))
        let f = LicenseFixture(slow, polar: polar)

        let license = f.license
        let check = Task { await license.validateStoredKey() }
        // Wait for the check to be under way with Polar.
        while polar.validated.isEmpty { await Task.yield() }
        try await f.license.activate("NEW-KEY")
        XCTAssertFalse(f.license.hasLaunchAnswer(), "the key went in while the launch check was still running")
        await check.value

        XCTAssertEqual(f.store().load()?.key, "NEW-KEY")
        XCTAssertEqual(f.license.status().tier, .mixed)
        XCTAssertNil(f.license.status().problem)
    }

    func testAddingAKeyActivatesThisComputer() async throws {
        let polar = FakePolar()
        polar.activates(.success(PolarActivation(activationId: "act-9", benefitId: LicenseFixtures.benefit(.firefox))))
        let f = await LicenseFixture.checked(nil, polar: polar)
        try await f.license.activate("  NEW-KEY\n")
        XCTAssertEqual(polar.activatedLabels, ["Test PC"])
        XCTAssertEqual(f.store().load(),
                       StoredKey(key: "NEW-KEY", activationId: "act-9", tier: .firefox, lastValidated: now))
        let status = f.license.status()
        XCTAssertTrue(status.firefoxUnlimited)
        XCTAssertEqual(status.keyHint, "••••EW-KEY")
    }

    func testKeyForAnotherProductGivesItsActivationBack() async {
        let polar = FakePolar()
        polar.activates(.success(PolarActivation(activationId: "act-x", benefitId: "another-apps-benefit")))
        let f = await LicenseFixture.checked(nil, polar: polar)
        await assertThrows(.notForThisApp) { try await f.license.activate("OTHER-APP-KEY") }
        XCTAssertEqual(polar.deactivated, ["act-x"])
        XCTAssertNil(f.license.status().tier)
    }

    func testSafariKeyGivesItsActivationBack() async {
        let polar = FakePolar()
        polar.activates(.success(PolarActivation(activationId: "act-sa", benefitId: LicenseFixtures.benefit(.safari))))
        let f = await LicenseFixture.checked(nil, polar: polar)
        await assertThrows(.notForFirefox) { try await f.license.activate("SAFARI-KEY") }
        XCTAssertEqual(polar.deactivated, ["act-sa"])
        XCTAssertNil(f.store().load())
    }

    func testActivationLimitStopsWithPolarsMessage() async {
        let polar = FakePolar()
        polar.activates(.failure(.activationLimitReached("License key activation limit already reached")))
        let f = await LicenseFixture.checked(nil, polar: polar)
        do {
            try await f.license.activate("FULL-KEY")
            XCTFail("activated past the limit")
        } catch {
            XCTAssertEqual(error.localizedDescription, "License key activation limit already reached")
        }
        XCTAssertNil(f.license.status().tier)
    }

    func testKeyNobodyKnowsIsReportedAsNotFound() async {
        let polar = FakePolar()
        polar.activates(.failure(.unknownKey))
        let f = await LicenseFixture.checked(nil, polar: polar)
        await assertThrows(.unknownKey) { try await f.license.activate("TYPO") }
        await assertThrows(.unknownKey) { try await f.license.activate("   ") }
    }

    func testSameKeyTwiceUsesNoSecondActivation() async {
        let stored = key(.firefox)
        let f = await LicenseFixture.checked(stored)
        await assertThrows(.alreadyAdded) { try await f.license.activate(stored.key) }
        XCTAssertTrue(f.polar.activatedLabels.isEmpty)
    }

    func testANewKeyReplacesTheOldOneAndFreesItsActivation() async throws {
        let old = key(.firefox)
        let polar = FakePolar()
        polar.activates(.success(PolarActivation(activationId: "act-mx", benefitId: LicenseFixtures.benefit(.mixed))))
        let f = await LicenseFixture.checked(old, polar: polar)
        try await f.license.activate("MIXED-KEY")
        XCTAssertEqual(polar.deactivated, [old.activationId])
        XCTAssertEqual(f.store().load()?.key, "MIXED-KEY")
        XCTAssertNil(f.license.status().problem)
    }

    func testPastedKeyPastItsGraceIsCheckedAgain() async throws {
        let stale = key(.firefox, validated: now - day * 15)
        let f = await LicenseFixture.checked(stale)
        XCTAssertFalse(f.license.firefoxUnlimited())
        f.polar.validates(stale.key, .success(LicenseFixtures.benefit(.firefox)))
        try await f.license.activate(stale.key)
        XCTAssertEqual(f.store().load()?.lastValidated, now)
        XCTAssertTrue(f.license.firefoxUnlimited())
        XCTAssertNil(f.license.status().problem)
        XCTAssertTrue(f.polar.activatedLabels.isEmpty, "a check, not a second activation")
    }

    func testPastedKeyPastItsGraceIsDroppedWhenPolarSaysNo() async {
        let stale = key(.firefox, validated: now - day * 15)
        let f = await LicenseFixture.checked(stale)
        f.polar.validates(stale.key, .failure(.rejected("License key is no longer active.")))
        await assertThrows(.rejected("License key is no longer active.")) { try await f.license.activate(stale.key) }
        XCTAssertNil(f.store().load())
        XCTAssertNil(f.license.status().tier)
    }

    func testPastedKeyPastItsGraceStaysWhenStillOffline() async {
        let stale = key(.firefox, validated: now - day * 15)
        let f = await LicenseFixture.checked(stale)
        await assertThrows(.unreachable) { try await f.license.activate(stale.key) }
        XCTAssertEqual(f.store().load(), stale)
    }

    func testRemovingTheKeyOfflineDropsItAndSaysTheActivationWasntFreed() async {
        let stored = key(.firefox)
        let polar = FakePolar()
        polar.deactivates(.failure(.unreachable))
        let f = await LicenseFixture.checked(stored, polar: polar)
        await f.license.deactivate()
        XCTAssertEqual(polar.deactivated, [stored.activationId])
        let status = f.license.status()
        XCTAssertNil(status.tier)
        XCTAssertFalse(status.firefoxUnlimited)
        XCTAssertEqual(status.problem, activationNotFreed)
        XCTAssertNil(f.store().load())
    }

    func testRemovingTheStaleKeyClearsItsProblem() async {
        let f = await LicenseFixture.checked(key(.firefox, validated: now - day * 15))
        XCTAssertNotNil(f.license.status().problem)
        await f.license.deactivate()
        XCTAssertNil(f.license.status().problem)
    }

    func testCheckoutCarriesTheUsageCounts() throws {
        let link = URL(string: "https://buy.polar.sh/polar_cl_test")!
        let usage = CheckoutUsage(freeUsed: 2, installed: 5, days: 9)
        var url = trackedCheckoutURL(link: link, source: .paywall, usage: usage, appVersion: "1.0.0").absoluteString
        XCTAssertTrue(url.hasPrefix(link.absoluteString))
        XCTAssertTrue(url.contains("utm_source=app"))
        XCTAssertTrue(url.contains("utm_medium=paywall"))
        XCTAssertTrue(url.contains("utm_content=conversions-2_installed-5_days-9"))
        XCTAssertTrue(url.contains("utm_term=app-1.0.0_macOS"))
        var clockSkew = usage
        clockSkew.days = -1
        url = trackedCheckoutURL(link: link, source: .settings, usage: clockSkew, appVersion: "1.0.0").absoluteString
        XCTAssertTrue(url.contains("utm_medium=settings"))
        XCTAssertTrue(url.contains("days-0"))
    }

    func testTheManagersCheckoutCountsItsFreeConversions() async throws {
        let f = await LicenseFixture.checked(nil)
        f.license.spendFreeConversion()
        let url = try XCTUnwrap(f.license.checkoutURL(tier: .firefox, source: .paywall, installed: 3)).absoluteString
        XCTAssertTrue(url.contains("utm_content=conversions-1_installed-3_days-0"), url)
    }

    func testFreeQuotaIsTwoConversions() async {
        let f = await LicenseFixture.checked(nil)
        XCTAssertEqual(f.license.status().freeLeft, 2)
        XCTAssertEqual(f.license.status().freeQuota, 2)
        f.license.spendFreeConversion()
        XCTAssertEqual(f.license.status().freeLeft, 1)
        XCTAssertTrue(f.license.canConvert())
        f.license.spendFreeConversion()
        XCTAssertFalse(f.license.canConvert())
        XCTAssertEqual(f.license.status().freeLeft, 0)
    }

    func testAFirefoxKeyConvertsWithoutSpending() async {
        let f = await LicenseFixture.checked(key(.firefox))
        f.license.spendFreeConversion()
        f.license.spendFreeConversion()
        f.license.spendFreeConversion()
        XCTAssertEqual(f.license.freeConversionsUsed(), 0, "an unlimited browser spends nothing")
        XCTAssertTrue(f.license.canConvert())
    }

    func testASafariKeyLeavesFirefoxOnTheFreePlan() async {
        let f = await LicenseFixture.checked(key(.safari))
        f.license.spendFreeConversion()
        f.license.spendFreeConversion()
        XCTAssertFalse(f.license.canConvert())
        XCTAssertEqual(removalDate(unlimited: f.license.firefoxUnlimited(), now: now), now + day * 7)
    }

    func testAStaleKeyPastItsGraceFallsBackToTheQuota() async {
        let f = await LicenseFixture.checked(key(.mixed, validated: now - day * 15))
        f.license.spendFreeConversion()
        f.license.spendFreeConversion()
        XCTAssertFalse(f.license.canConvert())
    }

    func testSummarySaysWhetherFirefoxIsUnlimited() {
        XCTAssertEqual(summary(firefoxUnlimited: true, freeLeft: 2, quota: 2), "Firefox is unlimited on this computer.")
        XCTAssertEqual(summary(firefoxUnlimited: false, freeLeft: 1, quota: 2),
                       "1 of 2 free conversions left. On the free plan, Lavaduct removes what you convert after 7 days.")
    }

    func testBadgeAndPaywallTitleFollowWhatIsLeft() {
        XCTAssertEqual(freeBadge(2), "2 free conversions left")
        XCTAssertEqual(freeBadge(1), "1 free conversion left")
        XCTAssertEqual(freeBadge(0), "No free conversions left. Activate a license to keep going.")
        XCTAssertEqual(paywallTitle(freeLeft: 0, quota: 2), "You've used your 2 free conversions")
        XCTAssertEqual(paywallTitle(freeLeft: 1, quota: 2), "Choose a license")
    }

    func testAFirefoxLicenseHidesTheBadge() async {
        var f = await LicenseFixture.checked(key(.mixed))
        XCTAssertNil(f.license.status().freeBadge)
        f = await LicenseFixture.checked(nil)
        XCTAssertEqual(f.license.status().freeBadge, "2 free conversions left")
    }

    func testComputerNameIsNeverEmpty() {
        XCTAssertFalse(computerName().isEmpty)
    }
}
