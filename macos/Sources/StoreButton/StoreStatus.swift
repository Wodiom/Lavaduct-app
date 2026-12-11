import Foundation

// What the store page's Add to Firefox button reads back, and the native
// messaging protocol it speaks. Compiled into both the app, which writes
// `store-status.json`, and LavaductHelper, which Firefox starts as the
// button's native host and which only reads it. Foundation and Models.swift
// only, so the helper can build it.

// MARK: - Status the store page reads

enum StoreAction: String, Codable, Sendable {
    case install, remove
}

enum StoreState: String, Codable, Sendable {
    case active, done, failed
}

/// One store request's latest step, every string ready for the page.
struct StoreStatus: Codable, Equatable, Sendable {
    var action: StoreAction
    var state: StoreState
    var title: String
    var subtitle: String
    var fraction: Double
    var message: String
    var pending: Bool
    var restart: Bool
    /// When the request started, in milliseconds since 1970.
    var startedAt: Int64
    var updatedAt: Int64

    init(action: StoreAction, state: StoreState, title: String, subtitle: String = "", fraction: Double = 0,
         message: String = "", pending: Bool = false, restart: Bool = false, startedAt: Int64, updatedAt: Int64) {
        self.action = action
        self.state = state
        self.title = title
        self.subtitle = subtitle
        self.fraction = fraction
        self.message = message
        self.pending = pending
        self.restart = restart
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }

    init(action: StoreAction, state: StoreState, title: String, startedAt: Int64) {
        self.init(action: action, state: state, title: title, startedAt: startedAt, updatedAt: startedAt)
    }

    func subtitle(_ subtitle: String) -> StoreStatus {
        var status = self
        status.subtitle = subtitle
        return status
    }

    func message(_ message: String) -> StoreStatus {
        var status = self
        status.message = message
        return status
    }

    private enum CodingKeys: String, CodingKey {
        case action, state, title, subtitle, fraction, message, pending, restart, startedAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(StoreAction.self, forKey: .action)
        state = try c.decode(StoreState.self, forKey: .state)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        fraction = try c.decodeIfPresent(Double.self, forKey: .fraction) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        pending = try c.decodeIfPresent(Bool.self, forKey: .pending) ?? false
        restart = try c.decodeIfPresent(Bool.self, forKey: .restart) ?? false
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
    }
}

let firefoxMustRestart = "Firefox will restart once to remove it. Your tabs come back."

/// The page's lines for a step of the convert flow, as the window words it.
func progressStatus(_ progress: ConvertProgress, startedAt: Int64) -> StoreStatus {
    let title: String
    let subtitle: String
    switch progress.stage {
    case .downloading where progress.message.contains("converter"):
        (title, subtitle) = ("Getting Lavaduct ready", "Downloading the converter engine. This happens once.")
    case .downloading:
        (title, subtitle) = ("Downloading from Chrome Web Store", "This usually takes a few seconds")
    case .converting:
        (title, subtitle) = ("Converting for Firefox", "Patching Chrome APIs for Firefox")
    case .installing:
        (title, subtitle) = ("Adding to Firefox", "Firefox keeps it from now on")
    case .done:
        (title, subtitle) = ("Finishing up", "Almost there")
    }
    var status = StoreStatus(action: .install, state: .active, title: title, startedAt: startedAt).subtitle(subtitle)
    status.fraction = max(progress.fraction, 0.04)
    return status
}

func nowMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
}

/// `store-status.json`: each store request's latest status, by extension id.
/// The app writes it; the native host only reads it.
final class StoreBoard: @unchecked Sendable {
    /// An hour-old status answers nobody's click.
    static let keptMs: Int64 = 3600 * 1000

    private let url: URL
    private let lock = NSLock()

    init(config: URL) {
        url = statusPath(config: config)
    }

    /// Writes `status` for `id`, keeping the request's start time.
    func set(id: String, status: StoreStatus) {
        lock.lock()
        defer { lock.unlock() }
        var all = readStatuses(url)
        let now = nowMs()
        all = all.filter { now - $0.value.updatedAt < Self.keptMs }
        var status = status
        status.updatedAt = now
        all[id] = status
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let json = try? encoder.encode(all) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? json.write(to: url, options: .atomic)
    }

    func get(id: String) -> StoreStatus? {
        readStatuses(url)[id]
    }
}

func statusPath(config: URL) -> URL {
    config.appendingPathComponent("store-status.json")
}

func readStatuses(_ url: URL) -> [String: StoreStatus] {
    guard let data = try? Data(contentsOf: url),
          let statuses = try? JSONDecoder().decode([String: StoreStatus].self, from: data) else { return [:] }
    return statuses
}

/// A little slack for a request the app stamped just before the page's clock.
private let sinceSlackMs: Int64 = 5000

/// The native host's answer to a progress poll: the status of a request that
/// started after the click, else waiting.
func progressReply(statuses: [String: StoreStatus], id: String, since: Int64) -> [String: Any] {
    // A since from the page near Int64.min can't push the floor past it.
    let floor = since < Int64.min + sinceSlackMs ? Int64.min : since - sinceSlackMs
    guard let status = statuses[id], status.startedAt >= floor else { return ["state": "waiting"] }
    return [
        "state": status.state.rawValue,
        "action": status.action.rawValue,
        "title": status.title,
        "subtitle": status.subtitle,
        "fraction": status.fraction,
        "message": status.message,
        "pending": status.pending,
        "restart": status.restart,
    ]
}

/// Whether Lavaduct converted this store extension for Firefox and still
/// keeps it, as its history says.
func storeInstalled(history: [ConversionRecord], id: String) -> Bool {
    history.contains { $0.browser == .firefox && $0.storeId == id }
}

/// Reads `history.json` in `config` the way the app's history loads it: an
/// array of records, or nothing when the file is missing or unreadable.
func storeInstalledAt(config: URL, id: String) -> Bool {
    let url = config.appendingPathComponent("history.json")
    guard let data = try? Data(contentsOf: url),
          let records = try? JSONDecoder().decode([ConversionRecord].self, from: data) else { return false }
    return storeInstalled(history: records, id: id)
}

// MARK: - Native messaging

/// What the button and the native host say to each other. Firefox starts the
/// host for each message the button sends, writes the message to its stdin
/// and reads one framed reply from its stdout. Installs and removals don't
/// run in the host: it hands them to the app as `lavaduct://store/…` links,
/// and the page follows them by polling progress from `store-status.json`.
enum NativeMessaging {
    /// The native messaging host's name, which the button asks Firefox for.
    static let hostName = "com.wodiom.lavaduct"
    /// The button's gecko id.
    static let buttonId = "store-button@lavaduct.wodiom.com"
    /// Firefox caps host-to-browser messages at 1 MB; the same cap applies to input.
    static let maxMessage = 1024 * 1024
    /// Posted by the app with a store link as its object once it has checked
    /// who sent it. The host waits for it, because the check needs the host
    /// still running.
    static let linkReceived = Notification.Name("com.wodiom.lavaduct.link.received")

    /// Firefox starts the host with its manifest's path, then the add-on's id.
    /// `args` includes the program name, as `CommandLine.arguments` does.
    static func launchedByFirefox(_ args: [String]) -> Bool {
        args.count >= 3
            && args[2] == buttonId
            && URL(fileURLWithPath: args[1]).lastPathComponent == "\(hostName).json"
    }

    /// Reads one message: a native-endian u32 length, then that much JSON
    /// holding an object. Nil when the input ends early or holds anything
    /// else. `readExactly(n)` returns exactly n bytes, or nil once input ends.
    static func readMessage(readExactly: (Int) -> Data?) -> [String: Any]? {
        guard let header = readExactly(4), header.count == 4 else { return nil }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length > 0, length <= maxMessage,
              let body = readExactly(length), body.count == length else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// `readMessage` over bytes already in hand.
    static func readMessage(_ input: Data) -> [String: Any]? {
        var offset = input.startIndex
        return readMessage { count in
            guard input.endIndex - offset >= count else { return nil }
            defer { offset += count }
            return input.subdata(in: offset..<(offset + count))
        }
    }

    static func frame(_ reply: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        return withUnsafeBytes(of: UInt32(json.count)) { Data($0) } + json
    }

    static func rejection(_ error: String) -> [String: Any] {
        ["state": "unknown", "error": error]
    }

    /// The answer to one message. `launch` hands the app a store request link.
    static func handle(_ message: [String: Any], config: URL, launch: (URL) throws -> Void) -> [String: Any] {
        // The id ends up in a link and in file lookups, so anything but a
        // Chrome Web Store id is turned away.
        guard let id = message["id"] as? String, isChromeId(id) else {
            return rejection("Not a Chrome Web Store extension id")
        }
        let request: URL
        switch message["type"] as? String {
        case "install":
            let name = (message["name"] as? String)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }
            request = installURL(id: id, name: name)
        case "remove":
            request = removeURL(id: id, restart: jsonBool(message["restart"]) == true)
        case "progress":
            let since = jsonInteger(message["since"]) ?? 0
            return progressReply(statuses: readStatuses(statusPath(config: config)), id: id, since: since)
        case "installed":
            return ["installed": storeInstalledAt(config: config, id: id)]
        case let other:
            return rejection("Unknown request type: \(other ?? "none")")
        }
        do {
            try launch(request)
            return ["ok": true]
        } catch {
            return ["ok": false, "error": (error as? UserError)?.message ?? error.localizedDescription]
        }
    }

    // MARK: Store request links

    static let scheme = "lavaduct"

    /// lavaduct://store/install?id=…[&name=…]
    static func installURL(id: String, name: String?) -> URL {
        var items = [("id", id)]
        if let name { items.append(("name", name)) }
        return link("install", items)
    }

    /// lavaduct://store/remove?id=…[&restart=1]
    static func removeURL(id: String, restart: Bool) -> URL {
        var items = [("id", id)]
        if restart { items.append(("restart", "1")) }
        return link("remove", items)
    }

    private static func link(_ action: String, _ items: [(String, String)]) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "store"
        components.path = "/" + action
        // URLComponents leaves "+" alone, and anything reading the query as a
        // form would turn it into a space, so values get stricter escaping.
        components.percentEncodedQueryItems = items.map {
            URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: valueAllowed))
        }
        return components.url!
    }

    private static let valueAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))

    // MARK: JSON values

    /// The helper doesn't have the app's `isChromeId`, so the rule lives here
    /// too: 32 letters a–p.
    static func isChromeId(_ s: String) -> Bool {
        s.utf8.count == 32 && s.utf8.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }
    }

    /// A JSON `true`/`false`, never a number.
    private static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A JSON integer that fits in Int64; not a bool, a fraction or a float.
    private static func jsonInteger(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }
}
