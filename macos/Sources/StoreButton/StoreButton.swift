import Foundation

// The Add to Firefox button: a small add-on persist keeps like any other,
// which puts the button on Chrome Web Store pages, plus the native messaging
// manifest that lets it reach Lavaduct. Firefox starts LavaductHelper as the
// add-on's native host (see Helper/NativeHost.swift); installs it asks for go
// through the main window's convert flow, and their progress comes back
// through `store-status.json`, which the host reads.
//
// The button has no history record, so it never counts against the free
// plan, the free plan never removes it, and the installed list leaves it out.

enum StoreButtonText {
    /// The native messaging host's name, which the add-on asks Firefox for.
    static let hostName = NativeMessaging.hostName
    /// The add-on's gecko id.
    static let buttonId = NativeMessaging.buttonId
    static let storeURL = "https://chromewebstore.google.com/"
    static let buttonMissing = "The Add to Firefox button is missing from this copy of Lavaduct. Download Lavaduct again."
}

// MARK: - Files

/// What installing the button needs from this copy of the app.
struct ButtonFiles: Sendable {
    /// The add-on as bundled, `store-button` in the resources.
    var addon: URL?
    /// The program Firefox starts as the native host.
    var host: URL?
    /// Where Firefox looks for the host's manifest.
    var manifest: URL?
    /// The app's version, which the installed copy carries: persist only
    /// reloads an add-on whose version changed.
    var version: String

    static func locate(runtime: Runtime, version: String) -> ButtonFiles {
        let addon = runtime.storeButton.flatMap { dir -> URL? in
            var isDirectory: ObjCBool = false
            let manifest = dir.appendingPathComponent("manifest.json").path
            return FileManager.default.fileExists(atPath: manifest, isDirectory: &isDirectory) && !isDirectory.boolValue
                ? dir : nil
        }
        return ButtonFiles(addon: addon, host: hostProgram(), manifest: hostManifestPath(),
                           version: addonVersion(version))
    }
}

/// The program Firefox should start: the helper inside this app.
func hostProgram(bundle: Bundle = .main) -> URL? {
    let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/LavaductHelper")
    return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
}

/// Firefox's per-user host folder on macOS.
func hostManifestPath() -> URL? {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Mozilla/NativeMessagingHosts", isDirectory: true)
        .appendingPathComponent("\(StoreButtonText.hostName).json")
}

private let jsonOptions: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

/// Firefox's native messaging manifest. Only the button may start the host.
func hostManifest(host: URL) -> String {
    let manifest: [String: Any] = [
        "name": StoreButtonText.hostName,
        "description": "Lavaduct",
        "path": host.path,
        "type": "stdio",
        "allowed_extensions": [StoreButtonText.buttonId],
    ]
    let data = (try? JSONSerialization.data(withJSONObject: manifest, options: jsonOptions)) ?? Data()
    return String(decoding: data, as: UTF8.self) + "\n"
}

/// Firefox add-on versions are dot-separated numbers, so a prerelease or
/// build suffix goes.
func addonVersion(_ appVersion: String) -> String {
    String(appVersion.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "+" })[0])
}

/// The bundled manifest with this version in it.
func stampVersion(_ manifest: String, version: String) -> String? {
    guard var value = (try? JSONSerialization.jsonObject(with: Data(manifest.utf8))) as? [String: Any] else {
        return nil
    }
    value["version"] = version
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: jsonOptions) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

/// Points Firefox at the host. Leaves a manifest that already says the same alone.
func registerHost(_ files: ButtonFiles) throws {
    guard let host = files.host, let path = files.manifest else { throw UserError(StoreButtonText.buttonMissing) }
    let manifest = hostManifest(host: host)
    guard (try? String(contentsOf: path, encoding: .utf8)) != manifest else { return }
    do {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: path, options: .atomic)
    } catch {
        throw UserError("Couldn't connect the Add to Firefox button to Lavaduct: \(error.localizedDescription)")
    }
}

/// Takes the host away once no Firefox profile has the button.
func unregisterHost(_ files: ButtonFiles) {
    guard let path = files.manifest, FileManager.default.fileExists(atPath: path.path) else { return }
    try? FileManager.default.removeItem(at: path)
}

/// A fresh copy of the bundled add-on in `dir`, carrying `files.version`.
func stage(_ files: ButtonFiles, dir: URL) throws -> URL {
    guard let addon = files.addon else { throw UserError(StoreButtonText.buttonMissing) }
    let fm = FileManager.default
    func failed(_ error: Error) -> UserError {
        UserError("Couldn't prepare the Add to Firefox button: \(error.localizedDescription)")
    }
    try? fm.removeItem(at: dir)
    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for entry in try fm.contentsOfDirectory(at: addon, includingPropertiesForKeys: [.isRegularFileKey]) {
            guard try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try fm.copyItem(at: entry, to: dir.appendingPathComponent(entry.lastPathComponent))
        }
    } catch {
        throw failed(error)
    }
    let manifest = dir.appendingPathComponent("manifest.json")
    guard let text = try? String(contentsOf: manifest, encoding: .utf8),
          let stamped = stampVersion(text, version: files.version) else {
        throw UserError(StoreButtonText.buttonMissing)
    }
    do {
        try Data(stamped.utf8).write(to: manifest)
    } catch {
        throw failed(error)
    }
    return dir
}

/// Opens `url` in this Firefox. Firefox hands it to the copy already
/// running. The app bundle opens it, so a running Firefox doesn't meet a
/// second process of itself.
func openInFirefox(binary: String, url: String) throws {
    let process = Process()
    var bundle: URL? = URL(fileURLWithPath: binary)
    while let candidate = bundle, candidate.path != "/", candidate.pathExtension != "app" {
        bundle = candidate.deletingLastPathComponent()
    }
    if let app = bundle, app.pathExtension == "app" {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", app.path, url]
    } else {
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [url]
    }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        throw UserError("Couldn't open Firefox: \(error.localizedDescription)")
    }
}

// MARK: - Requests from the store page

/// What the native host asks the app for, by opening
/// `lavaduct://store/install?id=…[&name=…]` or `lavaduct://store/remove?id=…[&restart=1]`.
enum StoreRequest: Equatable {
    case install(id: String, name: String?)
    case remove(id: String, restart: Bool)

    /// Nil unless the link is a store install or removal of a Chrome Web Store id.
    init?(url: URL) {
        guard url.scheme == NativeMessaging.scheme, url.host == "store",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value,
              NativeMessaging.isChromeId(id) else { return nil }
        switch url.path {
        case "/install":
            let name = items.first(where: { $0.name == "name" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self = .install(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 })
        case "/remove":
            self = .remove(id: id, restart: items.contains { $0.name == "restart" && $0.value == "1" })
        default:
            return nil
        }
    }

    /// The same link the helper builds.
    var url: URL {
        switch self {
        case .install(let id, let name): return NativeMessaging.installURL(id: id, name: name)
        case .remove(let id, let restart): return NativeMessaging.removeURL(id: id, restart: restart)
        }
    }
}

/// A store install waiting for the main window, as the UI takes it.
struct InstallRequest: Equatable, Sendable {
    var id: String
    var name: String?

    var source: String { "https://chromewebstore.google.com/detail/\(id)" }
}

/// Store installs in the order they came, one per extension.
final class StoreInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [InstallRequest] = []

    init() {}

    func push(_ request: InstallRequest) {
        lock.lock()
        defer { lock.unlock() }
        queue.removeAll { $0.id == request.id }
        queue.append(request)
    }

    func take() -> InstallRequest? {
        lock.lock()
        defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }
}

// MARK: - Outcomes the store page shows

/// The text an error carries, as the Rust core compares it.
private func errorText(_ error: Error) -> String {
    (error as? UserError)?.message ?? error.localizedDescription
}

/// How a store install ended, for the page.
func installOutcome(_ result: Result<ConvertResult, Error>, startedAt: Int64) -> StoreStatus {
    switch result {
    case .success(let done):
        var status = StoreStatus(action: .install, state: .done, title: "Installed", startedAt: startedAt)
            .subtitle(done.pending ? done.arrivalNote ?? "Ready to use in Firefox" : "Ready to use in Firefox")
        status.pending = done.pending
        status.fraction = 1
        return status
    case .failure(let error):
        switch errorText(error) {
        case CoreText.freeLimit:
            return StoreStatus(action: .install, state: .failed, title: "Free conversions used up", startedAt: startedAt)
                .message("Get a license in Lavaduct to keep converting.")
        case CoreText.cancelled:
            return StoreStatus(action: .install, state: .failed, title: "Cancelled", startedAt: startedAt)
                .message("The conversion was stopped in Lavaduct.")
        case let message:
            return StoreStatus(action: .install, state: .failed, title: "Install failed", startedAt: startedAt)
                .message(message)
        }
    }
}

/// How a store removal ended, for the page.
func removeOutcome(_ result: Result<Void, Error>, startedAt: Int64) -> StoreStatus {
    switch result {
    case .success:
        return StoreStatus(action: .remove, state: .done, title: "Removed", startedAt: startedAt)
            .subtitle("Gone from Firefox")
    case .failure(let error):
        let message = errorText(error)
        if message == restartNotice {
            var status = StoreStatus(action: .remove, state: .failed, title: "Firefox has to restart", startedAt: startedAt)
                .message(firefoxMustRestart)
            status.restart = true
            return status
        }
        return StoreStatus(action: .remove, state: .failed, title: "Couldn't remove it", startedAt: startedAt)
            .message(message)
    }
}

// MARK: - The button in Firefox

enum ButtonState: String, Sendable {
    case on, off, noFirefox
}

struct ButtonStatus: Equatable, Sendable {
    var state: ButtonState
    var arrivalNote: String?
}

/// An install that only arrives once Firefox opens the profile again.
struct ButtonArrival: Equatable, Sendable {
    var profilePath: String
    var installedAt: Date
    var note: String
}

/// Kept in the chosen profile, or in any profile when there's none to choose.
func buttonOn(kept: [PersistAddon], profilePath: String?) -> Bool {
    kept.contains { $0.id == StoreButtonText.buttonId && (profilePath == nil || $0.profilePath == profilePath) }
}

/// The copies of the button that aren't this app's build.
func staleButtons(kept: [PersistAddon], version: String) -> [PersistAddon] {
    kept.filter { $0.id == StoreButtonText.buttonId && $0.version != version }
}

extension Core {
    /// Whether the button is in the Firefox profile Lavaduct installs into.
    func buttonStatus() async throws -> ButtonStatus {
        let profile: String?
        do {
            profile = try await target().profilePath
        } catch let error where errorText(error) == CoreText.noFirefox {
            return ButtonStatus(state: .noFirefox, arrivalNote: nil)
        } catch {
            profile = nil
        }
        let kept = try await persist.list()
        let on = buttonOn(kept: kept, profilePath: profile)
        var note: String?
        if on, let arrival = buttonArrival {
            // The agent loading that profile since means Firefox has it now.
            let status = try? await persist.status()
            let loaded = status?.profiles.first { $0.profilePath == arrival.profilePath }?.lastLoad
                .map { $0 > arrival.installedAt } ?? false
            if loaded {
                buttonArrival = nil
            } else {
                note = arrival.note
            }
        }
        return ButtonStatus(state: on ? .on : .off, arrivalNote: note)
    }

    private func installButton(into files: ButtonFiles, profile: String, firefox: String,
                               launch: Bool) async throws -> PersistResult {
        // In place first, so the button reaches Lavaduct the moment it loads.
        try registerHost(files)
        let staged = try stage(files, dir: paths.cache.appendingPathComponent("store-button", isDirectory: true))
        // Firefox never restarts for it: an open profile takes it at its next start.
        return try await persist.install(staged: staged, profile: profile, firefox: firefox, restart: false,
                                         launch: launch, log: nil)
    }

    /// Puts the button in the profile conversions go into.
    func installButton(_ files: ButtonFiles) async throws -> ButtonStatus {
        let target = try await target()
        let result: PersistResult
        do {
            result = try await installButton(into: files, profile: target.profilePath, firefox: target.firefox,
                                              launch: target.waitsForProfile == nil)
        } catch {
            if let kept = try? await persist.list(), !kept.contains(where: { $0.id == StoreButtonText.buttonId }) {
                unregisterHost(files)
            }
            throw error
        }
        buttonArrival = result.pending
            ? ButtonArrival(profilePath: result.profilePath, installedAt: Date(),
                            note: arrivalNote(waitingFor: target.waitsForProfile))
            : nil
        return try await buttonStatus()
    }

    /// Takes the button out of every profile that has it. Firefox restarts
    /// for it only with `restart`, after the user saw the restart notice.
    func removeButton(_ files: ButtonFiles, restart: Bool) async throws -> ButtonStatus {
        let kept = try await persist.list()
        for copy in kept where copy.id == StoreButtonText.buttonId {
            do {
                try await persist.uninstall(id: StoreButtonText.buttonId, profile: copy.profilePath, restart: restart)
            } catch let error as PersistError where error.needsFirefoxRestart {
                throw UserError(restartNotice)
            }
        }
        if let kept = try? await persist.list(), !kept.contains(where: { $0.id == StoreButtonText.buttonId }) {
            unregisterHost(files)
        }
        buttonArrival = nil
        return try await buttonStatus()
    }

    /// At launch: points the host manifest at this copy of the app, which
    /// may have moved, and brings kept copies up to its build. Never asks,
    /// never starts or restarts Firefox; a failure waits for the next launch.
    func syncButton(_ files: ButtonFiles) async {
        guard let kept = try? await persist.list() else { return }
        guard kept.contains(where: { $0.id == StoreButtonText.buttonId }) else {
            unregisterHost(files)
            return
        }
        do {
            try registerHost(files)
        } catch {
            pushLog(errorText(error))
            return
        }
        for copy in staleButtons(kept: kept, version: files.version) {
            do {
                _ = try await installButton(into: files, profile: copy.profilePath, firefox: copy.firefox, launch: false)
            } catch {
                pushLog("Couldn't update the Add to Firefox button: \(errorText(error))")
            }
        }
    }

    /// Puts Lavaduct's button where Viaduct's was, once Viaduct's is gone.
    func replaceViaductButtons(_ files: ButtonFiles, removed: [PersistAddon]) async {
        for button in removed {
            do {
                _ = try await installButton(into: files, profile: button.profilePath, firefox: button.firefox,
                                            launch: false)
            } catch {
                pushLog("Couldn't add the Add to Firefox button: \(errorText(error))")
            }
        }
    }

    /// A store install the main window will run: the page shows Lavaduct
    /// opening, or waiting for the conversion that's running now.
    func acceptStoreInstall(id: String) {
        let busy = converting()
        storeStatus.set(id: id, status: StoreStatus(action: .install, state: .active, title: "Opening Lavaduct\u{2026}",
                                                    startedAt: nowMs())
            .subtitle(busy ? "After the extension it's converting now" : "Starting the converter"))
    }

    /// Removes the add-ons Lavaduct made from this store extension, for the
    /// store page's Remove button.
    func removeFromStore(id: String, restart: Bool) async {
        let started = nowMs()
        storeStatus.set(id: id, status: StoreStatus(action: .remove, state: .active, title: "Removing\u{2026}",
                                                    startedAt: started)
            .subtitle("Removing it and its data"))
        var addons: [String] = []
        for record in records() where record.browser == .firefox && record.storeId == id {
            // Consecutive repeats only, as the Rust dedup does.
            if let addon = record.addonId, addons.last != addon { addons.append(addon) }
        }
        var result: Result<Void, Error> = .success(())
        for addon in addons {
            do {
                try await removeAddon(id: addon, restart: restart)
            } catch {
                result = .failure(error)
                break
            }
        }
        storeStatus.set(id: id, status: removeOutcome(result, startedAt: started))
    }
}
