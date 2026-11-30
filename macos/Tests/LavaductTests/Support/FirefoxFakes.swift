import Foundation
@testable import Lavaduct

/// Dark Reader in /profiles/a of /usr/bin/firefox, unless a test says otherwise.
enum PersistFixtures {
    static func profile(_ name: String, _ path: String, isDefault: Bool, inUse: Bool) -> FirefoxProfile {
        FirefoxProfile(name: name, path: path, isDefault: isDefault, inUse: inUse)
    }

    static func addon(_ id: String, _ profilePath: String) -> PersistAddon {
        PersistAddon(id: id, name: "Dark Reader", version: "4.9.99", profilePath: profilePath,
                     dir: "/state/\(id)", firefox: "/usr/bin/firefox")
    }

    static func result(_ id: String, _ profilePath: String, pending: Bool) -> PersistResult {
        PersistResult(id: id, name: "Dark Reader", version: "4.9.99", profilePath: profilePath, pending: pending)
    }
}

/// tokio's Notify: `notifyOne` wakes one waiter, or leaves a permit for the
/// next `notified()` when nobody waits yet.
final class TestNotify: @unchecked Sendable {
    private let lock = NSLock()
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func notifyOne() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiters.isEmpty { permits += 1; return nil }
            return waiters.removeFirst()
        }
        waiter?.resume()
    }

    func notified() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if permits > 0 { permits -= 1; return true }
                waiters.append(waiter)
                return false
            }
            if now { waiter.resume() }
        }
    }
}

/// Persist in memory.
final class FakePersist: PersistClient, @unchecked Sendable {
    struct Install: Equatable {
        var staged: URL
        var profile: String?
        var firefox: String
        var restart: Bool
        var launch: Bool
    }

    struct Uninstall: Equatable {
        var id: String
        var profile: String?
        var restart: Bool
    }

    struct State {
        var kept: [PersistAddon] = []
        var profiles: [FirefoxProfile] = []
        var installResult: Result<PersistResult, PersistError>?
        var uninstallError: PersistError?
        var listError: PersistError?
        var installs: [Install] = []
        var uninstalls: [Uninstall] = []
        /// Calls running right now, and the most that ever ran at once.
        var running = 0
        var mostAtOnce = 0
    }

    private let lock = NSLock()
    private var _state = State()
    /// When set, an install waits here once it has started.
    let hold: TestNotify?
    /// Notified when a held install reaches `hold`.
    let reached = TestNotify()

    init(hold: TestNotify? = nil) {
        self.hold = hold
    }

    var state: State { lock.withLock { _state } }

    func update<T>(_ body: (inout State) -> T) -> T {
        lock.withLock { body(&_state) }
    }

    private func enter() {
        update { s in
            s.running += 1
            s.mostAtOnce = max(s.mostAtOnce, s.running)
        }
    }

    private func leave() {
        update { $0.running -= 1 }
    }

    func install(staged: URL, profile: String?, firefox: String, restart: Bool, launch: Bool,
                 log: (@Sendable (String) -> Void)?) async throws -> PersistResult {
        enter()
        let result: Result<PersistResult, PersistError> = update { s in
            s.installs.append(Install(staged: staged, profile: profile, firefox: firefox, restart: restart, launch: launch))
            let result = s.installResult
                ?? .success(PersistFixtures.result("darkreader@viaduct", profile ?? "/profiles/a", pending: false))
            if case .success(let r) = result {
                s.kept.removeAll { $0.id == r.id && $0.profilePath == r.profilePath }
                s.kept.append(PersistFixtures.addon(r.id, r.profilePath))
            }
            return result
        }
        if let hold {
            reached.notifyOne()
            await hold.notified()
        }
        leave()
        return try result.get()
    }

    func uninstall(id: String, profile: String?, restart: Bool) async throws -> PersistResult {
        enter()
        defer { leave() }
        return try update { s -> Result<PersistResult, PersistError> in
            s.uninstalls.append(Uninstall(id: id, profile: profile, restart: restart))
            if let error = s.uninstallError { return .failure(error) }
            s.kept.removeAll { $0.id == id && (profile == nil || $0.profilePath == profile) }
            return .success(PersistFixtures.result(id, profile ?? "/profiles/a", pending: false))
        }.get()
    }

    func list() async throws -> [PersistAddon] {
        let s = state
        if let error = s.listError { throw error }
        return s.kept
    }

    func status() async throws -> PersistStatus {
        PersistStatus(agent: .init(running: true, pid: 1), profiles: [])
    }

    func profiles(firefox: String?) async throws -> PersistProfiles {
        PersistProfiles(firefoxes: [FirefoxInstall(channel: "release", version: "160.0", path: "/usr/bin/firefox")],
                        profiles: state.profiles)
    }
}
