import Foundation

// The types every part of the app shares. They mirror the Tauri app's Rust
// types (src-tauri/src/convert.rs and persist.rs) so the two apps behave the
// same; see the Rust doc comments there for the reasoning behind each rule.

// MARK: - Paths

/// Where Lavaduct keeps its files. Everything sits under the bundle
/// identifier, out of the way of persist's own `lavaduct` folder and Viaduct's.
struct Paths: Sendable {
    /// Settings, history, license metadata, free-plan state, store-status.json.
    var config: URL
    /// Conversion output, one folder per extension.
    var cache: URL
    /// The engine (`cli`) and archived sources (`sources`).
    var data: URL

    static let identifier = "com.wodiom.lavaduct"

    static func platform() -> Paths {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent(identifier, isDirectory: true)
        return Paths(config: root,
                     cache: caches.appendingPathComponent(identifier, isDirectory: true)
                         .appendingPathComponent("firefox", isDirectory: true),
                     data: root)
    }

    var cliDir: URL { data.appendingPathComponent("cli", isDirectory: true) }
    var sources: URL { data.appendingPathComponent("sources", isDirectory: true) }
}

// MARK: - ConvertProgress

enum Stage: String, Codable, Sendable {
    case downloading, converting, installing, done
}

/// A conversion's progress, as the Convert window and the store page show it.
struct ConvertProgress: Equatable, Sendable {
    var stage: Stage
    var fraction: Double
    var message: String

    /// The track the Mac app always used: each step at (index + 1) / 7.
    static func of(_ stage: Stage, step: Int, _ message: String) -> ConvertProgress {
        ConvertProgress(stage: stage, fraction: Double(step) / 7, message: message)
    }

    static func downloading(_ message: String) -> ConvertProgress {
        ConvertProgress(stage: .downloading, fraction: 0, message: message)
    }

    static let unpacking = ConvertProgress.of(.converting, step: 1, "Unpacking extension")
    static let staging = ConvertProgress.of(.converting, step: 3, "Converting for Firefox")
    static let installing = ConvertProgress.of(.installing, step: 6, "Adding to Firefox")
    static let done = ConvertProgress.of(.done, step: 7, "Installed")
}

// MARK: - History

enum Browser: String, Codable, Sendable {
    case safari, firefox
}

/// One converted extension. Same JSON as Viaduct's ConversionRecord, so
/// Viaduct 1.5's history decodes into it during the takeover. Dates use
/// Foundation's default (seconds since 2001), as Viaduct wrote them.
struct ConversionRecord: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var sourcePath: String
    var appName: String?
    var installedPath: String?
    var date: Date
    var adHoc: Bool?
    var lastUpdateFailed: Bool?
    var iconData: Data?
    var storeId: String?
    var chromeId: String?
    var version: String?
    var lastUpdateCheck: Date?
    var freeRemovesAt: Date?
    var browser: Browser = .safari
    var addonId: String?
    var profilePath: String?

    /// A Firefox record made now.
    static func firefox(name: String, sourcePath: String, appName: String, now: Date = Date()) -> ConversionRecord {
        ConversionRecord(name: name, sourcePath: sourcePath, appName: appName, date: now, browser: .firefox)
    }

    var resolvedAppName: String { appName ?? name }

    enum CodingKeys: String, CodingKey {
        case id, name, sourcePath, appName, installedPath, date, adHoc, lastUpdateFailed, iconData, storeId,
             chromeId, version, lastUpdateCheck, freeRemovesAt, browser, addonId, profilePath
    }

    init(id: UUID = UUID(), name: String, sourcePath: String, appName: String? = nil, installedPath: String? = nil,
         date: Date, adHoc: Bool? = nil, lastUpdateFailed: Bool? = nil, iconData: Data? = nil,
         storeId: String? = nil, chromeId: String? = nil, version: String? = nil, lastUpdateCheck: Date? = nil,
         freeRemovesAt: Date? = nil, browser: Browser = .safari, addonId: String? = nil, profilePath: String? = nil) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.appName = appName
        self.installedPath = installedPath
        self.date = date
        self.adHoc = adHoc
        self.lastUpdateFailed = lastUpdateFailed
        self.iconData = iconData
        self.storeId = storeId
        self.chromeId = chromeId
        self.version = version
        self.lastUpdateCheck = lastUpdateCheck
        self.freeRemovesAt = freeRemovesAt
        self.browser = browser
        self.addonId = addonId
        self.profilePath = profilePath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        sourcePath = try c.decode(String.self, forKey: .sourcePath)
        appName = try c.decodeIfPresent(String.self, forKey: .appName)
        installedPath = try c.decodeIfPresent(String.self, forKey: .installedPath)
        date = try c.decode(Date.self, forKey: .date)
        adHoc = try c.decodeIfPresent(Bool.self, forKey: .adHoc)
        lastUpdateFailed = try c.decodeIfPresent(Bool.self, forKey: .lastUpdateFailed)
        iconData = try c.decodeIfPresent(Data.self, forKey: .iconData)
        storeId = try c.decodeIfPresent(String.self, forKey: .storeId)
        chromeId = try c.decodeIfPresent(String.self, forKey: .chromeId)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        lastUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        freeRemovesAt = try c.decodeIfPresent(Date.self, forKey: .freeRemovesAt)
        // Records from before Firefox have no browser key; every one went to Safari.
        browser = try c.decodeIfPresent(Browser.self, forKey: .browser) ?? .safari
        addonId = try c.decodeIfPresent(String.self, forKey: .addonId)
        profilePath = try c.decodeIfPresent(String.self, forKey: .profilePath)
    }
}

/// The user's choices: settings.json in `Paths.config`.
struct Settings: Codable, Equatable, Sendable {
    /// The Firefox binary chosen, or nil for persist's pick.
    var firefox: String?
    /// The profile path chosen, or nil for Firefox's default.
    var profile: String?
    /// The weekly store update; off until the user turns it on.
    var autoUpdate = false
}

// MARK: - Persist

/// What persist answers after an install or uninstall.
struct PersistResult: Codable, Equatable, Sendable {
    let id, name, version, profilePath: String
    /// True when the add-on only arrives the next time Firefox starts.
    let pending: Bool
}

/// One add-on persist keeps loading, as `persist list` reports it.
struct PersistAddon: Codable, Equatable, Sendable {
    let id, name, version, profilePath, dir, firefox: String
}

struct PersistStatus: Decodable, Equatable, Sendable {
    struct Agent: Decodable, Equatable, Sendable { let running: Bool; let pid: Int? }
    struct ProfileLoad: Decodable, Equatable, Sendable {
        let profilePath: String
        /// Persist writes `toISOString()`, milliseconds included.
        let lastLoad: Date?
        let lastError: String?
    }
    let agent: Agent
    let profiles: [ProfileLoad]
}

struct FirefoxInstall: Decodable, Equatable, Sendable {
    let channel, version: String
    /// The Firefox binary, which is what `--firefox` takes.
    let path: String
}

struct FirefoxProfile: Decodable, Equatable, Sendable, Identifiable {
    let name, path: String
    let isDefault, inUse: Bool
    var id: String { path }
}

struct PersistProfiles: Decodable, Equatable, Sendable {
    let firefoxes: [FirefoxInstall]
    let profiles: [FirefoxProfile]
}

enum PersistError: LocalizedError, Equatable, Sendable {
    case runtimeMissing
    case failed(String)
    case unreadableOutput(String)

    var errorDescription: String? {
        switch self {
        case .runtimeMissing:
            return "Firefox support is missing from this copy of Lavaduct. Download Lavaduct again."
        case .failed(let message):
            return message
        case .unreadableOutput(let raw):
            return raw.isEmpty ? "Lavaduct couldn't read Firefox's answer." : "Lavaduct couldn't read Firefox's answer.\n\(raw)"
        }
    }

    /// Persist refused because Firefox has the profile open and would have to
    /// restart, which `--no-firefox-restart` ruled out.
    var needsFirefoxRestart: Bool {
        if case .failed(let message) = self { return message.contains("has to restart") }
        return false
    }
}

/// The persist commands, behind a protocol so tests can stand in a fake.
protocol PersistClient: Sendable {
    /// `log` gets persist's stderr lines; only the install the user watches passes one.
    func install(staged: URL, profile: String?, firefox: String, restart: Bool, launch: Bool,
                 log: (@Sendable (String) -> Void)?) async throws -> PersistResult
    func uninstall(id: String, profile: String?, restart: Bool) async throws -> PersistResult
    func list() async throws -> [PersistAddon]
    func status() async throws -> PersistStatus
    func profiles(firefox: String?) async throws -> PersistProfiles
}

// MARK: - Engine

/// How a node run ended.
enum Ending: Equatable, Sendable {
    case exited(Int32)
    case cancelled
    case timedOut
}

/// A cancellation flag shared between the caller and a running process.
final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [@Sendable () -> Void] = []

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let run: [@Sendable () -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            defer { handlers.removeAll() }
            return handlers
        }
        run.forEach { $0() }
    }

    /// Runs `handler` on cancel, or now if already cancelled.
    func onCancel(_ handler: @escaping @Sendable () -> Void) {
        let now: Bool = lock.withLock {
            if cancelled { return true }
            handlers.append(handler)
            return false
        }
        if now { handler() }
    }
}

/// Runs the lavaduct engine, behind a protocol so tests can stand in a fake.
protocol Converter: Sendable {
    /// Whether the engine is installed and new enough.
    func engineCurrent() -> Bool
    /// Install or update the engine as far as Firefox needs.
    func ensureEngine(log: @escaping @Sendable (String) -> Void) async throws
    /// Bring the engine up to npm's latest; called at launch.
    func updateEngine(log: @escaping @Sendable (String) -> Void) async throws
    func run(args: [String], cancel: CancellationToken, onLine: @escaping @Sendable (String) -> Void) async throws -> Ending
}

// MARK: - Core results

/// Where an install goes.
struct Target: Equatable, Sendable {
    var firefox: String
    var profilePath: String
    /// The profile's name while Firefox has another profile open: persist
    /// would start a second Firefox, so the add-on waits for it to open.
    var waitsForProfile: String?
}

struct ConvertResult: Equatable, Sendable {
    var id: String
    var name: String
    var version: String
    var pending: Bool
    var arrivalNote: String?
    var icon: Data?
}

struct InstalledAddon: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var version: String
    var profilePath: String
    var lastLoad: Date?
    var removesAt: Date?
    var icon: Data?
}

/// What the core tells the app and asks of the license.
protocol CoreHost: AnyObject, Sendable {
    func progress(_ progress: ConvertProgress)
    func installedChanged()
    /// A weekly update found a new version and couldn't convert it.
    func updateFailed(name: String)
    func canConvert() -> Bool
    func firefoxUnlimited() -> Bool
    func spendFreeConversion()
    /// Removal dates changed: the free plan reschedules.
    func freePlanChanged()
}

/// Errors with the exact text the Tauri app shows.
struct UserError: LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
