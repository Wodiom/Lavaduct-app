import Foundation

// The converter engine: `@wodiom/lavaduct` installed and kept current with
// the bundled npm in the app's data folder. Nothing ships inside the app, so
// a fresh install never runs an engine older than the day it was fetched.
//
// `LAVADUCT_APP_ENGINE_PACK=<path to .tgz>` installs that local pack instead
// of the registry's latest, for development before a release is on npm.

enum EngineText {
    static let package = "@wodiom/lavaduct"

    /// The first engine release that converts into Ubuntu's snap Firefox.
    static let minimumEngine = "0.1.6"

    static let engineMissing =
        "The converter engine isn't installed yet. Check your internet connection and try again."
    static let installFailed = "The converter engine could not be installed."
    /// An update went through and npm still has nothing new enough, which no
    /// connection fixes.
    static let newerEngineUnavailable =
        "Firefox needs a newer converter than Lavaduct can get right now. Try again later."
    static let newerEngineOffline =
        "Firefox needs a newer converter, and Lavaduct couldn't download it. Check your internet connection and try again."
}

/// npm answers a version query in seconds; an install of a few MB in minutes.
private let viewTimeout: TimeInterval = 60
private let installTimeout: TimeInterval = 10 * 60

/// True when `a` is an older version than `b`. Prerelease tags are dropped
/// and missing parts count as 0.
func semverLess(_ a: String, _ b: String) -> Bool {
    func parts(_ v: String) -> [UInt64] {
        let core = v.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return core.split(separator: ".", omittingEmptySubsequences: false).map { UInt64($0) ?? 0 }
    }
    let (pa, pb) = (parts(a), parts(b))
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0
        let y = i < pb.count ? pb[i] : 0
        if x != y { return x < y }
    }
    return false
}

/// What the engine needs before a Firefox run, and the message when it
/// can't get there. `updated` says whether an update went through.
func engineGate(installed: String?, updated: Bool) throws {
    guard let installed else { throw UserError(EngineText.engineMissing) }
    if semverLess(installed, EngineText.minimumEngine) {
        throw UserError(updated ? EngineText.newerEngineUnavailable : EngineText.newerEngineOffline)
    }
}

enum EngineOutcome: Equatable, Sendable {
    case installed(String)
    case updated(String)
    case current(String)
}

/// The installed engine and the npm that updates it. Runs read-lock the
/// engine; an update write-locks it, so a swap never pulls the files out
/// from under a conversion.
final class EngineUpdater: @unchecked Sendable {
    let dir: URL
    private let runtime: Runtime
    /// The local pack to install instead of npm's latest.
    var pack: URL?
    private let lock = AsyncRWLock()

    init(dir: URL, runtime: Runtime) {
        self.dir = dir
        self.runtime = runtime
        pack = ProcessInfo.processInfo.environment["LAVADUCT_APP_ENGINE_PACK"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// The version `update` wrote next to the installed copy.
    func installedVersion() -> String? {
        Self.installedVersion(in: dir)
    }

    static func installedVersion(in dir: URL) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("version.txt"), encoding: .utf8) else {
            return nil
        }
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    /// dist/cli.js, or nil while the engine isn't installed.
    func script() -> URL? {
        let script = dir.appendingPathComponent("dist/cli.js")
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: script.path, isDirectory: &directory), !directory.boolValue else {
            return nil
        }
        return script
    }

    /// Holds off swaps while `body` runs.
    func withRead<T>(_ body: () async throws -> T) async rethrows -> T {
        try await lock.withRead(body)
    }

    /// The newest version there is to install: the local pack's under
    /// LAVADUCT_APP_ENGINE_PACK, else npm's `latest`.
    func latestVersion() async throws -> String {
        if let pack { return try await Self.packVersion(pack) }
        let out = try await npm(["view", EngineText.package, "dist-tags.latest"], timeout: viewTimeout, log: { _ in })
        let version = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { throw UserError("Registry error: no latest version of \(EngineText.package)") }
        return version
    }

    /// Install the newest engine, which is both the first install and every
    /// later update. Does nothing when the installed copy is current.
    func update(log: @escaping @Sendable (String) -> Void) async throws -> EngineOutcome {
        try await lock.withWrite {
            let latest = try await latestVersion()
            log("Latest published: \(latest)")
            let have = script() == nil ? nil : installedVersion()
            if let have, !semverLess(have, latest) {
                log("Already up to date (\(have)).")
                return .current(have)
            }

            let files = FileManager.default
            let parent = dir.deletingLastPathComponent()
            do {
                try files.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw UserError("Install failed: \(error.localizedDescription)")
            }
            let work = parent.appendingPathComponent("cli.work", isDirectory: true)
            try? files.removeItem(at: work)
            do {
                try files.createDirectory(at: work, withIntermediateDirectories: true)
            } catch {
                throw UserError("Install failed: \(error.localizedDescription)")
            }
            defer { try? files.removeItem(at: work) }
            try await installInto(work, latest: latest, log: log)
            log(have == nil ? "Installed \(latest)." : "Updated to \(latest).")
            return have == nil ? .installed(latest) : .updated(latest)
        }
    }

    private func installInto(_ work: URL, latest: String, log: @escaping @Sendable (String) -> Void) async throws {
        let spec = pack?.path ?? "\(EngineText.package)@\(latest)"
        log("Downloading \(spec)…")
        // npm checks the tarball against the registry's integrity hash itself.
        _ = try await npm(["install", "--prefix", work.path, "--no-save", "--no-package-lock", "--omit=dev",
                           "--ignore-scripts", "--no-audit", "--no-fund", "--no-update-notifier", spec],
                          timeout: installTimeout, log: log)

        let files = FileManager.default
        let package = work.appendingPathComponent("node_modules/@wodiom/lavaduct", isDirectory: true)
        guard files.fileExists(atPath: package.appendingPathComponent("dist/cli.js").path) else {
            throw UserError("Extract failed: package/dist/cli.js missing in tarball")
        }
        let version = Self.packageVersion(package.appendingPathComponent("package.json")) ?? latest
        func failed(_ error: Error) -> UserError { UserError("Install failed: \(error.localizedDescription)") }
        do {
            try Data(version.utf8).write(to: package.appendingPathComponent("version.txt"))
        } catch {
            throw failed(error)
        }

        let exists = files.fileExists(atPath: dir.path)
        log(exists ? "Installing update…" : "Installing…")
        let staging = dir.deletingLastPathComponent().appendingPathComponent("cli.new", isDirectory: true)
        try? files.removeItem(at: staging)
        do {
            try files.moveItem(at: package, to: staging)
            if exists { try files.removeItem(at: dir) }
            try files.moveItem(at: staging, to: dir)
        } catch {
            throw failed(error)
        }
    }

    /// Run the bundled npm, returning its stdout. Its stderr goes to `log`.
    func npm(_ args: [String], timeout: TimeInterval, log: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let node = runtime.node, let npm = runtime.npm else { throw UserError(EngineText.installFailed) }
        let cwd = dir.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        } catch {
            throw UserError("Couldn't start npm: \(error.localizedDescription)")
        }
        var spec = ProcessSpec.node(node, script: npm, args: args)
        spec.cwd = cwd
        spec.env = ["npm_config_update_notifier": "false", "npm_config_loglevel": "error"]

        let output = NpmOutput()
        let finished: Finished
        do {
            finished = try await runProcess(spec, watch: Watch(timeout: timeout)) { stream, line in
                switch stream {
                case .stdout:
                    output.append(line)
                case .stderr:
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    log(line)
                    output.setLastError(trimmed)
                }
            }
        } catch {
            throw UserError("Couldn't start npm: \(error.localizedDescription)")
        }
        switch finished.ending {
        case .exited(0):
            return output.stdout
        case .exited(let code):
            throw UserError("Registry error: \(output.lastError ?? "npm exited \(code)")")
        case .timedOut:
            throw UserError("Download failed: npm took too long")
        case .cancelled:
            throw UserError("Download failed: stopped")
        }
    }

    private static func packageVersion(_ packageJSON: URL) -> String? {
        guard let data = try? Data(contentsOf: packageJSON),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["version"] as? String
    }

    /// The version inside an npm pack, read from its package/package.json.
    static func packVersion(_ pack: URL) async throws -> String {
        let spec = ProcessSpec(executable: URL(fileURLWithPath: "/usr/bin/tar"),
                               args: ["-xOzf", pack.path, "package/package.json"], cwd: nil)
        let errors = NpmOutput()
        let finished: Finished
        do {
            finished = try await runProcess(spec, watch: Watch(captureStdout: true)) { _, line in errors.append(line) }
        } catch {
            throw UserError("Couldn't read \(pack.path): \(error.localizedDescription)")
        }
        guard finished.ending == .exited(0) else {
            throw UserError("Couldn't read \(pack.path): \(errors.stdout.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: finished.stdout)
        } catch {
            throw UserError("Couldn't read \(pack.path): \(error.localizedDescription)")
        }
        guard let version = (json as? [String: Any])?["version"] as? String else {
            throw UserError("\(pack.path) has no version")
        }
        return version
    }
}

/// What npm printed, gathered from the reader threads.
private final class NpmOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var error: String?

    func append(_ line: String) { lock.withLock { text += line + "\n" } }
    func setLastError(_ line: String) { lock.withLock { error = line } }
    var stdout: String { lock.withLock { text } }
    var lastError: String? { lock.withLock { error } }
}

/// The engine `EngineUpdater` keeps in the data folder, on the bundled Node.
final class NodeConverter: Converter {
    /// A conversion that runs longer than this is stuck.
    static let convertTimeout: TimeInterval = 30 * 60

    let updater: EngineUpdater
    let node: URL?

    init(updater: EngineUpdater, node: URL?) {
        self.updater = updater
        self.node = node
    }

    func engineCurrent() -> Bool {
        (try? engineGate(installed: updater.installedVersion(), updated: true)) != nil && updater.script() != nil
    }

    func ensureEngine(log: @escaping @Sendable (String) -> Void) async throws {
        if engineCurrent() { return }
        let missing = updater.script() == nil
        let updated: Bool
        do {
            _ = try await updater.update(log: log)
            updated = true
        } catch {
            log("✗ \(error.localizedDescription)")
            if missing { throw UserError(EngineText.installFailed) }
            updated = false
        }
        try engineGate(installed: updater.installedVersion(), updated: updated)
    }

    func updateEngine(log: @escaping @Sendable (String) -> Void) async throws {
        _ = try await updater.update(log: log)
    }

    func run(args: [String], cancel: CancellationToken, onLine: @escaping @Sendable (String) -> Void) async throws -> Ending {
        // No update swaps the engine while it runs.
        try await updater.withRead {
            guard let node else {
                throw UserError("Node.js isn't bundled with this copy of Lavaduct. Download Lavaduct again.")
            }
            guard let script = updater.script() else { throw UserError(EngineText.engineMissing) }
            // Run from the CLI folder so relative template paths resolve.
            var spec = ProcessSpec.node(node, script: script, args: args)
            spec.cwd = updater.dir
            do {
                return try await runProcess(spec, watch: Watch(timeout: Self.convertTimeout, cancel: cancel)) { _, line in
                    onLine(line)
                }.ending
            } catch {
                throw UserError("Couldn't start the converter: \(error.localizedDescription)")
            }
        }
    }
}
