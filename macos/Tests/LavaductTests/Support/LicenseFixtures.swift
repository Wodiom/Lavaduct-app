@testable import Lavaduct
import XCTest

/// Keys, a clock, a keychain and a Polar that never reach the real ones.
enum LicenseFixtures {
    static let now = Date(timeIntervalSince1970: 1_793_664_000)   // 2026-11-03
    static let day: TimeInterval = 86_400
    static let benefitIds: [(LicenseTier, String)] = [
        (.firefox, "benefit-firefox"), (.safari, "benefit-safari"), (.mixed, "benefit-mixed"),
    ]

    static func benefit(_ tier: LicenseTier) -> String { "benefit-\(tier.rawValue)" }

    /// A key nobody else has.
    static func key(_ tier: LicenseTier, validated: Date = now) -> StoredKey {
        let id = UUID().uuidString
        return StoredKey(key: "TEST-\(id)", activationId: "activation-\(id)", tier: tier, lastValidated: validated)
    }
}

/// An in-memory keychain. `refuse` stands in for one that won't take the key.
final class MemorySecret: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    let refuse: Bool

    init(refuse: Bool = false) { self.refuse = refuse }

    var key: String? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    func get() throws -> String? {
        if refuse { throw KeychainError(status: -1) }
        return key
    }

    func set(_ key: String) throws {
        if refuse { throw KeychainError(status: -1) }
        self.key = key
    }

    func delete() throws {
        key = nil
    }
}

/// Polar, answering from the results set on it.
final class FakePolar: PolarLicensing, @unchecked Sendable {
    private let lock = NSLock()
    private var _activateResult: Result<PolarActivation, LicenseError> = .failure(.unreachable)
    private var _validateResults: [String: Result<String, LicenseError>] = [:]
    private var _deactivateResult: Result<Void, LicenseError> = .success(())
    private var _slowKeys: Set<String> = []
    private var _activatedLabels: [String] = []
    private var _deactivated: [String] = []
    private var _validated: [String] = []

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func activates(_ result: Result<PolarActivation, LicenseError>) { locked { _activateResult = result } }
    /// A key without an entry is unreachable.
    func validates(_ key: String, _ result: Result<String, LicenseError>) { locked { _validateResults[key] = result } }
    func deactivates(_ result: Result<Void, LicenseError>) { locked { _deactivateResult = result } }
    /// Keys whose validation answers only after a pause.
    func slow(_ key: String) { locked { _ = _slowKeys.insert(key) } }

    var activatedLabels: [String] { locked { _activatedLabels } }
    var deactivated: [String] { locked { _deactivated } }
    var validated: [String] { locked { _validated } }

    func activate(key: String, label: String) async throws -> PolarActivation {
        try locked {
            _activatedLabels.append(label)
            return _activateResult
        }.get()
    }

    func validate(key: String, activationId: String?) async throws -> String {
        let slow = locked {
            _validated.append(key)
            return _slowKeys.contains(key)
        }
        if slow { try? await Task.sleep(nanoseconds: 200_000_000) }
        return try locked { _validateResults[key] ?? .failure(.unreachable) }.get()
    }

    func deactivate(key: String, activationId: String) async throws {
        try locked {
            _deactivated.append(activationId)
            return _deactivateResult
        }.get()
    }
}

/// A manager over a saved key, a fake Polar and a fixed clock.
struct LicenseFixture {
    let license: LicenseManager
    let polar: FakePolar
    let secrets: MemorySecret
    let dir: URL

    func store() -> LicenseStore {
        LicenseStore(file: dir.appendingPathComponent("license.json"), secrets: secrets)
    }

    /// Before its launch check. With the default fake Polar no check connects.
    init(_ key: StoredKey?, polar: FakePolar = FakePolar(), now: Date = LicenseFixtures.now) {
        dir = TempDir.make()
        secrets = MemorySecret()
        self.polar = polar
        let store = LicenseStore(file: dir.appendingPathComponent("license.json"), secrets: secrets)
        store.save(key)
        license = LicenseManager(store: store, polar: polar, benefitIds: LicenseFixtures.benefitIds,
                                 now: { now }, label: "Test PC",
                                 quota: FreeQuota(file: dir.appendingPathComponent("free-conversions.json")),
                                 portalURL: URL(string: "https://polar.sh/magicelklabs/portal"),
                                 checkoutLink: { _ in URL(string: "https://buy.polar.sh/test")! },
                                 configDir: dir, appVersion: "1.0.0")
    }

    /// After its launch check.
    static func checked(_ key: StoredKey?, polar: FakePolar = FakePolar()) async -> LicenseFixture {
        let fixture = LicenseFixture(key, polar: polar)
        await fixture.license.validateStoredKey()
        return fixture
    }
}

/// Fails unless `body` throws exactly `expected`.
func assertThrows(_ expected: LicenseError, file: StaticString = #filePath, line: UInt = #line,
                  _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("Expected \(expected), nothing was thrown", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? LicenseError, expected, file: file, line: line)
    }
}
