import CryptoKit
import Foundation
import ServiceManagement

/// The agent that loads the kept add-ons whenever Firefox starts: launchd runs
/// `Contents/Helpers/LavaductHelper agent` from the plist in
/// `Contents/Library/LaunchAgents`, registered with SMAppService. TCC credits
/// a job registered that way to the app, so Lavaduct's Full Disk Access grant
/// covers it; a plain LaunchAgents plist running node gets EPERM on Firefox's
/// profiles.
enum Agent {
    static let label = "com.wodiom.lavaduct.agent"
    static let viaductLabel = "com.magicelk235.viaduct.firefox-agent"
    static let plistName = "com.wodiom.lavaduct.agent.plist"

    /// Persist's own agent, which a state folder set through the environment gets.
    private static let persistLabel = "io.github.magicelk235.lavaduct-agent"
    /// The app build that last registered or restarted the agent, as `build()` puts it.
    private static let buildKey = "agentBuild"

    /// Copy for an install while Viaduct's agent still runs.
    static let viaductKeepsAddons =
        "Viaduct is still keeping your Firefox add-ons. Update Viaduct and open it once, then try again."

    /// Copy for a restart of an agent that was never set up.
    static let notInstalled =
        "Firefox's add-on helper isn't set up yet. Convert an extension and Lavaduct sets it up."

    /// Copy for an agent the user turned off in Login Items.
    static let loginItemOff =
        "Firefox only keeps your add-ons while Lavaduct can run in the background. Turn Lavaduct on in Login Items, then try again."

    private static var service: SMAppService { SMAppService.agent(plistName: plistName) }

    /// lavaduct's state directory, which persist keeps the agent's files in.
    static func stateDir() -> URL {
        if let dir = stateDirOverride() { return URL(fileURLWithPath: dir, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/lavaduct", isDirectory: true)
    }

    private static func stateDirOverride() -> String? {
        ProcessInfo.processInfo.environment["LAVADUCT_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A state directory set through the environment, a test's.
    static func overridden() -> Bool {
        let env = ProcessInfo.processInfo.environment
        return ["LAVADUCT_STATE_DIR", "LAVADUCT_CACHE_DIR"].contains { !(env[$0] ?? "").isEmpty }
    }

    /// A state directory set through the environment gets persist's agent,
    /// named with a hash of the folder so a test's never replaces the user's.
    private static func persistAgentLabel() -> String {
        let dir = stateDirOverride() ?? stateDir().path
        let hash = SHA256.hash(data: Data(dir.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(persistLabel)-\(hash.prefix(8))"
    }

    private static var persistAgentPlist: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(persistAgentLabel()).plist")
    }

    /// Whether the agent is set up to start at login, on or off in Login Items.
    static func installed() -> Bool {
        if overridden() { return FileManager.default.fileExists(atPath: persistAgentPlist.path) }
        let status = service.status
        return status == .enabled || status == .requiresApproval
    }

    /// Set the agent up to start at login, for add-ons that are kept. An
    /// agent an older build registered goes on running that build's persist,
    /// since launchd keeps it running across an update, so it's restarted.
    static func install() throws {
        // Persist sets up its own agent for a state folder set through the environment.
        guard !overridden() else { return }
        try? FileManager.default.createDirectory(at: stateDir(), withIntermediateDirectories: true)
        let service = service
        switch service.status {
        case .enabled:
            let build = build(of: .main)
            guard UserDefaults.standard.string(forKey: buildKey) != build else { return }
            try reregister()
            UserDefaults.standard.set(build, forKey: buildKey)
        case .requiresApproval:
            throw UserError(loginItemOff)
        default:
            do {
                try service.register()
            } catch {
                throw UserError("Couldn't set up Firefox's add-on helper: \(error.localizedDescription)")
            }
            // Whatever launchd starts from now on is this build's helper.
            UserDefaults.standard.set(build(of: .main), forKey: buildKey)
            if service.status == .requiresApproval { throw UserError(loginItemOff) }
        }
    }

    /// Take the agent out of Login Items once persist keeps nothing for it to load.
    static func remove() {
        guard !overridden(), service.status != .notRegistered else { return }
        try? service.unregister()
    }

    /// launchd finds the agent's program through the app bundle it was
    /// registered from. An update replaces that bundle, and launchd can't find
    /// the program in the new one ("No such process") until the agent is
    /// registered again, so a new build unregisters and registers it.
    private static func reregister() throws {
        let service = service
        try? service.unregister()
        do {
            try service.register()
        } catch {
            throw UserError("Couldn't set up Firefox's add-on helper: \(error.localizedDescription)")
        }
        if service.status == .requiresApproval { throw UserError(loginItemOff) }
    }

    /// Restart the agent. The login item is registered again, which also
    /// fixes one an update left pointing at the old bundle; a test's own
    /// agent is restarted the way launchd runs it.
    static func restart() throws {
        guard installed() else { throw UserError(notInstalled) }
        guard overridden() else {
            try reregister()
            UserDefaults.standard.set(build(of: .main), forKey: buildKey)
            return
        }
        let target = "gui/\(getuid())/\(persistAgentLabel())"
        let ran: (status: Int32, stdout: String, stderr: String)
        do {
            ran = try launchctl(["kickstart", "-k", target])
        } catch {
            throw UserError("Couldn't restart Firefox's add-on helper: \(error.localizedDescription)")
        }
        guard ran.status != 0 else { return }
        let detail = ran.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw UserError("Couldn't restart Firefox's add-on helper: "
                        + (detail.isEmpty ? "launchctl exited with exit status: \(ran.status)" : detail))
    }

    /// Whether Viaduct 1.5's agent runs on the state folder Lavaduct uses.
    ///
    /// Lavaduct can't take it over: the login item belongs to Viaduct, and
    /// only Viaduct can unregister it. A `launchctl bootout` from here lasts
    /// until the next login or the next time Viaduct opens, and then both
    /// agents would load every add-on. So Lavaduct waits: Viaduct 1.6 removes
    /// its agent the first time it opens and leaves the kept add-ons in place.
    /// A Viaduct that was deleted leaves the job unable to start, which this
    /// reads as gone.
    static func viaductRunning() -> Bool {
        guard !overridden(), let ran = try? launchctl(["print", "gui/\(getuid())/\(viaductLabel)"]) else { return false }
        return ran.status == 0 && jobRunning(ran.stdout)
    }

    /// Whether `launchctl print` describes a job that runs now.
    static func jobRunning(_ print: String) -> Bool {
        print.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "state = running" }
    }

    /// What the agent runs: the app's version, and when the helper and persist
    /// in `bundle` were built. A reinstall of the same version, which is what
    /// every prerelease build is, still reads as a new build.
    static func build(of bundle: Bundle) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let built = ["Contents/Helpers/LavaductHelper", "Contents/Resources/firefox/persist.mjs"].map { path in
            let file = bundle.bundleURL.appendingPathComponent(path)
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return date.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
        }
        return ([version] + built).joined(separator: " ")
    }

    private static func launchctl(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Read both before waiting: a full pipe would block launchctl for good.
        let errorData = ErrorData()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            errorData.data = err.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: stdout, as: UTF8.self),
                String(decoding: errorData.data, as: UTF8.self))
    }

    private final class ErrorData: @unchecked Sendable { var data = Data() }
}
