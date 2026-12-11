import Foundation

// Client for persist.mjs: install, uninstall, list, status and profiles.
//
// Like Viaduct for Mac, Lavaduct runs persist's agent from its own login item
// (SMAppService, see Agent), so persist runs with
// `LAVADUCT_PERSIST_AGENT=external` and leaves its own agent files alone.
// TCC credits an agent registered that way to the app, so one Full Disk
// Access grant covers both.
//
// Lavaduct shares persist's state folder with Viaduct 1.5, so the add-ons
// Viaduct kept carry over. Viaduct's agent loads them from the same list, and
// two agents would load every add-on twice, so nothing here installs while
// Viaduct's runs (see `Agent.viaductRunning`).

func installArguments(staged: URL, profile: String?, firefox: String, restart: Bool, launch: Bool) -> [String] {
    var args = ["install", staged.path]
    if let profile { args += ["--profile", profile] }
    args += ["--firefox", firefox, "--json"]
    if !restart { args.append("--no-firefox-restart") }
    if !launch { args.append("--no-launch") }
    return args
}

func uninstallArguments(id: String, profile: String?, restart: Bool) -> [String] {
    var args = ["uninstall", id]
    if let profile { args += ["--profile", profile] }
    args.append("--json")
    if !restart { args.append("--no-firefox-restart") }
    return args
}

private struct Outcome: Decodable {
    let ok: Bool
    let error: String?
}

private struct AddonList: Decodable {
    let addons: [PersistAddon]
}

/// Persist writes dates with `toISOString()`, which has milliseconds the
/// stock `.iso8601` strategy rejects.
private let persistDecoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = withFraction.date(from: text) ?? plain.date(from: text) { return date }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
    }
    return decoder
}()

/// Reads install/uninstall's answer from the last line of stdout. Only an
/// explicit `"ok":true` counts as success.
func decodeOutcome(_ stdout: Data) throws -> PersistResult {
    let text = String(decoding: stdout, as: UTF8.self)
    let raw = PersistError.unreadableOutput(text.trimmingCharacters(in: .whitespacesAndNewlines))
    guard let line = text.split(separator: "\n", omittingEmptySubsequences: false)
        .last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    else { throw raw }
    let data = Data(line.utf8)
    guard let outcome = try? persistDecoder.decode(Outcome.self, from: data) else { throw raw }
    guard outcome.ok else {
        guard let message = outcome.error else { throw raw }
        throw PersistError.failed(message)
    }
    guard let result = try? persistDecoder.decode(PersistResult.self, from: data) else { throw raw }
    return result
}

func decodeList(_ stdout: Data) throws -> [PersistAddon] {
    try decodePersistJSON(AddonList.self, from: stdout).addons
}

/// One of persist's `--json` answers, or `unreadableOutput` with what it printed.
func decodePersistJSON<T: Decodable>(_ type: T.Type, from stdout: Data) throws -> T {
    do {
        return try persistDecoder.decode(type, from: stdout)
    } catch {
        throw PersistError.unreadableOutput(String(decoding: stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Runs the bundled persist.mjs on the bundled node and reads its JSON answers.
struct NodePersist: PersistClient {
    var node: URL?
    var script: URL?

    /// Read-only commands answer at once; one that doesn't is stuck.
    static let queryTimeout: TimeInterval = 60

    private struct Ran {
        let code: Int32
        let stdout: Data
        let lastError: String?
    }

    /// The app runs the agent. A state folder set through the environment (a
    /// test's) can't share the app's one login item, so there persist keeps an
    /// agent of its own, named for that folder, as it does without the app.
    static func environment() -> [String: String] {
        Agent.overridden() ? [:] : ["LAVADUCT_PERSIST_AGENT": "external"]
    }

    private func run(_ args: [String], timeout: TimeInterval?, log: (@Sendable (String) -> Void)?) async throws -> Ran {
        guard let node, let script else { throw PersistError.runtimeMissing }
        var spec = ProcessSpec.node(node, script: script, args: args)
        spec.cwd = script.deletingLastPathComponent()
        spec.env = Self.environment()
        let lastError = LastError()
        let finished: Finished
        do {
            finished = try await runProcess(spec, watch: Watch(timeout: timeout, captureStdout: true)) { stream, line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard stream == .stderr, !trimmed.isEmpty else { return }
                log?(trimmed)
                if let reason = errorReason(line) { lastError.value = reason }
            }
        } catch {
            throw PersistError.runtimeMissing
        }
        switch finished.ending {
        case .exited(let code):
            return Ran(code: code, stdout: finished.stdout, lastError: lastError.value)
        case .timedOut:
            throw PersistError.failed("Firefox support stopped answering. Try again.")
        case .cancelled:
            throw PersistError.failed("Firefox support was stopped.")
        }
    }

    /// Runs a read-only command and returns its stdout, or throws when it failed.
    private func query(_ args: [String]) async throws -> Data {
        let ran = try await run(args, timeout: Self.queryTimeout, log: nil)
        guard ran.code == 0 else {
            throw PersistError.failed(ran.lastError ?? "Firefox support stopped with code \(ran.code).")
        }
        return ran.stdout
    }

    func install(staged: URL, profile: String?, firefox: String, restart: Bool, launch: Bool,
                 log: (@Sendable (String) -> Void)?) async throws -> PersistResult {
        if Agent.viaductRunning() { throw PersistError.failed(Agent.viaductKeepsAddons) }
        // Persist sets up its agent with every install; here that's the app's
        // login item, which persist leaves to the app.
        if !Agent.overridden() {
            do {
                try Agent.install()
            } catch {
                throw PersistError.failed(error.localizedDescription)
            }
        }
        // Exit 1 carries `"ok":false` with persist's own message, so the
        // status code alone says nothing useful.
        let ran = try await run(installArguments(staged: staged, profile: profile, firefox: firefox,
                                                 restart: restart, launch: launch),
                                timeout: nil, log: log)
        return try decodeOutcome(ran.stdout)
    }

    func uninstall(id: String, profile: String?, restart: Bool) async throws -> PersistResult {
        let ran = try await run(uninstallArguments(id: id, profile: profile, restart: restart), timeout: nil, log: nil)
        let result = try decodeOutcome(ran.stdout)
        // Persist removes its agent once nothing is left for it to load; the
        // app's login item goes the same way.
        if !Agent.overridden(), let kept = try? await list(), kept.isEmpty {
            Agent.remove()
        }
        return result
    }

    func list() async throws -> [PersistAddon] {
        try decodeList(try await query(["list", "--json"]))
    }

    func status() async throws -> PersistStatus {
        try decodePersistJSON(PersistStatus.self, from: try await query(["status", "--json"]))
    }

    func profiles(firefox: String?) async throws -> PersistProfiles {
        var args = ["profiles", "--json"]
        if let firefox { args += ["--firefox", firefox] }
        return try decodePersistJSON(PersistProfiles.self, from: try await query(args))
    }
}

/// persist's last `✗` line, written from the stderr reader.
private final class LastError: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?
    var value: String? {
        get { lock.withLock { reason } }
        set { lock.withLock { reason = newValue } }
    }
}

/// Every persist call goes through here, one at a time. Persist saves its
/// list of kept add-ons without a lock, so two calls at once can lose one:
/// a background update and the user's install could drop a record. Each
/// call waits for the one before it, in the order they came.
final class Persist: @unchecked Sendable {
    let client: PersistClient
    private let turn = AsyncRWLock()

    init(client: PersistClient) {
        self.client = client
    }

    func install(staged: URL, profile: String?, firefox: String, restart: Bool, launch: Bool,
                 log: (@Sendable (String) -> Void)?) async throws -> PersistResult {
        try await turn.withWrite {
            try await client.install(staged: staged, profile: profile, firefox: firefox, restart: restart,
                                     launch: launch, log: log)
        }
    }

    /// Remove an add-on. One that fails but that persist no longer keeps
    /// counts as removed; a list that fails says nothing, so the error stands.
    func uninstall(id: String, profile: String?, restart: Bool) async throws {
        let failed: Error
        do {
            _ = try await turn.withWrite { try await client.uninstall(id: id, profile: profile, restart: restart) }
            return
        } catch {
            failed = error
        }
        if let kept = try? await list(),
           !kept.contains(where: { $0.id == id && (profile == nil || $0.profilePath == profile) }) {
            return
        }
        throw failed
    }

    func list() async throws -> [PersistAddon] {
        try await turn.withWrite { try await client.list() }
    }

    func status() async throws -> PersistStatus {
        try await turn.withWrite { try await client.status() }
    }

    func profiles(firefox: String?) async throws -> PersistProfiles {
        try await turn.withWrite { try await client.profiles(firefox: firefox) }
    }
}

/// Firefox's data folder is there but this process may not read it or the
/// profile list in it. That's another app's data, which needs Full Disk
/// Access, and the agent inherits the same answer. A folder that isn't there
/// is a Firefox that has never run, not a block.
func dataBlocked(folder: URL) -> Bool {
    func refused(_ code: Int32) -> Bool { code == EACCES || code == EPERM }
    guard let dir = opendir(folder.path) else { return refused(errno) }
    closedir(dir)
    let fd = open(folder.appendingPathComponent("profiles.ini").path, O_RDONLY)
    guard fd >= 0 else { return refused(errno) }
    close(fd)
    return false
}

/// Where every Firefox keeps its profiles, and profiles.ini, the list of them.
var firefoxDataFolder: URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Firefox", isDirectory: true)
}

/// The stored profile while Firefox still lists it, else Firefox's default
/// profile, else the first one.
func resolveProfile(stored: String?, in profiles: [FirefoxProfile]) -> FirefoxProfile? {
    profiles.first { $0.path == stored } ?? profiles.first(where: \.isDefault) ?? profiles.first
}

/// Persist starts Firefox for an install into a profile no Firefox has
/// open. While Firefox has another profile open, that's a second Firefox,
/// so the add-on waits for its profile to open instead.
func wouldStartSecondFirefox(targetInUse: Bool, otherProfileInUse: Bool) -> Bool {
    !targetInUse && otherProfileInUse
}

/// The line under an install that only arrives later. One waiting for its
/// profile names it: opening Firefox brings back the profile it has open.
func arrivalNote(waitingFor profile: String?) -> String {
    guard let profile else { return "Arrives the next time you open Firefox." }
    return "Arrives the next time you open Firefox with the \(profile) profile."
}

/// Copy for a Firefox with no profile yet.
let noProfile = "Open Firefox once so it can set up your profile, then try again."

/// A removal Firefox only allows by restarting.
let restartNotice = "Firefox will restart once. Your tabs come back."
