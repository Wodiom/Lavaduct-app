@testable import Lavaduct
import XCTest

final class LicenseStoreTests: XCTestCase {
    private let stamp = Date(timeIntervalSince1970: 1_790_000_000)
    private let broken = #"{"tier":"firefox","activ"#

    private func key(_ name: String, _ tier: LicenseTier) -> StoredKey {
        StoredKey(key: name, activationId: "act-\(name)", tier: tier, lastValidated: stamp)
    }

    private func store(_ dir: URL, _ secrets: MemorySecret) -> LicenseStore {
        LicenseStore(file: dir.appendingPathComponent("license.json"), secrets: secrets)
    }

    private func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    func testKeysRoundTripWithTheKeyInTheKeychain() throws {
        let dir = TempDir.make()
        let secrets = MemorySecret()
        let saved = key("S", .firefox)
        store(dir, secrets).save(saved)
        XCTAssertEqual(store(dir, secrets).load(), saved)
        XCTAssertEqual(secrets.key, "S")
        let file = try XCTUnwrap(read(dir.appendingPathComponent("license.json")))
        XCTAssertFalse(file.contains("\"key\""), "the key stays out of the file: \(file)")
    }

    func testAFractionalCheckTimeSurvivesTheRoundTrip() {
        let dir = TempDir.make()
        let secrets = MemorySecret()
        var saved = key("S", .firefox)
        saved.lastValidated = Date(timeIntervalSince1970: 1_790_000_000.25)
        store(dir, secrets).save(saved)
        XCTAssertEqual(store(dir, secrets).load(), saved)
    }

    func testWithoutAKeychainTheKeyGoesInTheFile() {
        let dir = TempDir.make()
        let secrets = MemorySecret(refuse: true)
        let saved = key("F", .mixed)
        store(dir, secrets).save(saved)
        XCTAssertEqual(store(dir, secrets).load(), saved)
    }

    func testRemovedKeysStayRemoved() {
        let dir = TempDir.make()
        let secrets = MemorySecret()
        store(dir, secrets).save(key("S", .firefox))
        store(dir, secrets).save(nil)
        XCTAssertNil(store(dir, secrets).load())
        XCTAssertNil(secrets.key)
    }

    func testAFileWithoutItsKeychainEntryIsNoKey() {
        let dir = TempDir.make()
        let secrets = MemorySecret()
        store(dir, secrets).save(key("S", .firefox))
        secrets.key = nil
        XCTAssertNil(store(dir, secrets).load())
    }

    func testUnreadableLicenseFileIsLeftAlone() throws {
        let dir = TempDir.make()
        let file = dir.appendingPathComponent("license.json")
        try broken.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(store(dir, MemorySecret()).load())
        XCTAssertEqual(read(file), broken)
    }

    func testSavingOverAnUnreadableFileMovesItAsideFirst() throws {
        let dir = TempDir.make()
        let secrets = MemorySecret()
        try broken.write(to: dir.appendingPathComponent("license.json"), atomically: true, encoding: .utf8)
        let saved = key("S", .firefox)
        store(dir, secrets).save(saved)
        XCTAssertEqual(store(dir, secrets).load(), saved)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("license.json.unreadable-") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(read(dir.appendingPathComponent(aside[0])), broken)
    }

    func testUnreadableFileStaysWhenItCantBeMovedAside() throws {
        let dir = TempDir.make()
        let file = dir.appendingPathComponent("license.json")
        try broken.write(to: file, atomically: true, encoding: .utf8)
        // Every name the move could pick over the next minute is taken.
        let second = Int(Date().timeIntervalSince1970)
        for t in second...(second + 60) {
            try Data().write(to: dir.appendingPathComponent("license.json.unreadable-\(t)"))
        }
        store(dir, MemorySecret()).save(key("S", .firefox))
        XCTAssertEqual(read(file), broken)
    }

    func testBenefitIdPicksTheTier() {
        let ids: [(LicenseTier, String)] = [(.firefox, "b-ff"), (.safari, "b-sa"), (.mixed, "b-mx")]
        XCTAssertEqual(LicenseTier.fromBenefit("b-sa", in: ids), .safari)
        XCTAssertEqual(LicenseTier.fromBenefit("b-mx", in: ids), .mixed)
        XCTAssertNil(LicenseTier.fromBenefit("another-apps-benefit", in: ids))
    }

    func testFirefoxAndMixedUnlockFirefox() {
        XCTAssertTrue(LicenseTier.firefox.unlocksFirefox)
        XCTAssertTrue(LicenseTier.mixed.unlocksFirefox)
        XCTAssertFalse(LicenseTier.safari.unlocksFirefox)
    }

    func testOfflineGraceEndsAtFourteenDays() {
        let checked = Date(timeIntervalSince1970: 1_793_664_000)
        var stored = key("K", .safari)
        stored.lastValidated = checked
        XCTAssertTrue(stored.isUsable(at: checked + 14 * 86_400 - 60))
        XCTAssertFalse(stored.isUsable(at: checked + 14 * 86_400))
    }

    func testMaskedKeyShowsTheLastSix() {
        XCTAssertEqual(key("ABCD-1234-EFGH", .firefox).maskedKey, "••••4-EFGH")
        XCTAssertEqual(key("K", .firefox).maskedKey, "••••K")
    }

    func testTierNamesAreStable() throws {
        for tier in LicenseTier.allCases {
            XCTAssertEqual(LicenseTier(rawValue: tier.rawValue), tier)
            let json = try JSONEncoder().encode([tier])
            XCTAssertEqual(String(decoding: json, as: UTF8.self), "[\"\(tier.rawValue)\"]")
        }
        XCTAssertEqual(LicenseTier.allCases.map(\.rawValue), ["firefox", "safari", "mixed"])
        XCTAssertNil(LicenseTier(rawValue: "pro"))
    }

    // MARK: - Free quota

    func testSpentConversionsSurviveARelaunch() {
        let file = TempDir.make().appendingPathComponent("free-conversions.json")
        let quota = FreeQuota(file: file)
        XCTAssertEqual(quota.used(), 0)
        XCTAssertEqual(quota.remaining(), 2)
        quota.spend()
        XCTAssertEqual(FreeQuota(file: file).remaining(), 1)
        quota.spend()
        quota.spend()
        let again = FreeQuota(file: file)
        XCTAssertEqual(again.used(), 3)
        XCTAssertEqual(again.remaining(), 0)
    }

    func testAnUnreadableCountStartsOver() throws {
        let file = TempDir.make().appendingPathComponent("free-conversions.json")
        try "{".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(FreeQuota(file: file).remaining(), 2)
    }
}
