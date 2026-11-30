import Foundation

/// `Lavaduct --convert <source> [--profile <folder>] [--firefox <binary>]`
///
/// Converts without opening a window, through the same core, license and
/// persist calls as the Convert window, and prints one JSON object on stdout:
/// the conversion result with `"ok": true`, or `{"ok": false, "error": …}`.
/// The log goes to stderr. Exits 0 on success, 1 when the conversion fails and
/// 2 on bad arguments. `--profile` and `--firefox` are saved as the app's
/// choices, the way picking them in Settings would.
///
/// The end-to-end tests drive the installed app through this.
enum Headless {
    static let usage = "usage: Lavaduct --convert <file, folder, store link or ID> [--profile <folder>] [--firefox <binary>]"

    struct Request: Equatable {
        var source: String
        var profile: String?
        var firefox: String?
    }

    enum ParseError: Error, Equatable {
        case message(String)
    }

    /// The headless request in the command line, or nil when it has no
    /// `--convert` and the app should open as usual. `arguments` includes the
    /// program name, like `CommandLine.arguments`.
    static func request(_ arguments: [String]) -> Result<Request, ParseError>? {
        let args = Array(arguments.dropFirst())
        guard args.contains("--convert") else { return nil }
        var source: String?, profile: String?, firefox: String?
        var rest = args.makeIterator()
        while let flag = rest.next() {
            guard ["--convert", "--profile", "--firefox"].contains(flag) else {
                return .failure(.message("unknown argument \(flag)\n\(usage)"))
            }
            guard let value = rest.next(), !value.isEmpty else {
                return .failure(.message("\(flag) needs a value\n\(usage)"))
            }
            switch flag {
            case "--convert": source = value
            case "--profile": profile = value
            default: firefox = value
            }
        }
        guard let source else { return .failure(.message(usage)) }
        return .success(Request(source: source, profile: profile, firefox: firefox))
    }

    /// Runs a headless request and exits; returns at once when there is none.
    static func runIfRequested(arguments: [String] = CommandLine.arguments) {
        guard let parsed = request(arguments) else { return }
        let code: Int32
        switch parsed {
        case .failure(.message(let message)):
            FileHandle.standardError.write(Data((message + "\n").utf8))
            code = 2
        case .success(let request):
            code = run(request)
        }
        exit(code)
    }

    private static func run(_ request: Request) -> Int32 {
        let paths = Paths.platform()
        let runtime = Runtime.locate()
        let updater = EngineUpdater(dir: paths.cliDir, runtime: runtime)
        let host = HeadlessHost(license: LicenseManager.shared)
        let core = Core(paths: paths,
                        persist: Persist(client: NodePersist(node: runtime.node, script: runtime.persist)),
                        converter: NodeConverter(updater: updater, node: runtime.node),
                        host: host)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let button = ButtonFiles.locate(runtime: runtime, version: version)

        if request.firefox != nil || request.profile != nil {
            do {
                try core.setSettings(firefox: request.firefox.map { .some($0) },
                                     profile: request.profile.map { .some($0) },
                                     autoUpdate: nil)
            } catch {
                return fail("Couldn't save the Firefox choice: \(error.localizedDescription)", log: [])
            }
        }

        // The engine runs from its own folder, so a relative path is made whole.
        let candidate = URL(fileURLWithPath: request.source).standardizedFileURL
        let source = FileManager.default.fileExists(atPath: candidate.path) ? candidate.path : request.source

        let outcome: Result<ConvertResult, Error> = blocking {
            // As at a windowed launch: Viaduct's add-ons first, so this install
            // doesn't set up an agent while Viaduct's still runs them.
            await core.takeOver(button: button)
            do { return .success(try await core.convert(source: source)) } catch { return .failure(error) }
        }
        let log = core.logLines()
        switch outcome {
        case .success(let result):
            log.forEach { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            print(json(result))
            return 0
        case .failure(let error):
            return fail(error.localizedDescription, log: log)
        }
    }

    /// The result as the Tauri app prints it: camelCase keys, the icon as a data: URL.
    static func json(_ result: ConvertResult) -> String {
        let object: [String: Any] = [
            "ok": true,
            "id": result.id,
            "name": result.name,
            "version": result.version,
            "pending": result.pending,
            "arrivalNote": result.arrivalNote.map { $0 as Any } ?? NSNull(),
            "icon": result.icon.flatMap(iconURL).map { $0 as Any } ?? NSNull(),
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{\"ok\":true}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func fail(_ error: String, log: [String]) -> Int32 {
        log.forEach { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
        let data = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error], options: [.sortedKeys])) ?? Data()
        print(String(decoding: data, as: UTF8.self))
        return 1
    }

    /// Runs async work to completion from the synchronous launch path.
    private static func blocking<T>(_ work: @escaping () async -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        var value: T?
        Task.detached {
            value = await work()
            done.signal()
        }
        done.wait()
        return value!
    }
}

/// The core's link to the license when there's no window: no progress to
/// show and no free-plan timers to reschedule.
private final class HeadlessHost: CoreHost, @unchecked Sendable {
    let license: LicenseManager
    init(license: LicenseManager) { self.license = license }
    func progress(_ progress: ConvertProgress) {}
    func installedChanged() {}
    func updateFailed(name: String) {}
    func canConvert() -> Bool { license.canConvert() }
    func firefoxUnlimited() -> Bool { license.firefoxUnlimited() }
    func spendFreeConversion() { license.spendFreeConversion() }
    func freePlanChanged() {}
}
