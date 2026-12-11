import Foundation

// MARK: - Copy

enum CoreText {
    /// The UI opens the paywall on exactly this error.
    static let freeLimit = "free-limit"
    static let cancelled = "Conversion cancelled."
    static let alreadyRunning = "A task is already running."
    static let pickFirst = "Pick an extension first."
    static let notASource = "Paste a Chrome Web Store link or ID, or choose a .crx, .zip or extension folder."
    static let noFirefox = "Lavaduct adds the extension to Firefox on this computer. Get Firefox, then try again."
    static let stoppedPartway = "The conversion stopped partway through. Copy the log to see what failed, or report it."
    static let nothingStaged = "The conversion finished without making the Firefox add-on. Copy the log to see what happened, or report it."
    static let notConvertedHere = "Lavaduct didn't convert this add-on, so it can't update it."
    static let storeUnreachable = "Couldn't reach the Chrome Web Store. Check your internet connection and try again."
    /// Viaduct 1.5's Add to Firefox button: a kept add-on that talks to
    /// Viaduct's native host, which Viaduct 1.6 deletes.
    static let viaductStoreButton = "store-button@viaduct.magicelklabs.com"
}

// MARK: - Weekly store update

/// How often each store install is polled for a new version.
let weeklyGap: TimeInterval = 7 * 24 * 3600

/// Exact string inequality, not semver: store versions are monotonic and a
/// publisher's scheme may not parse. No stored version adopts what's live.
func versionChanged(stored: String?, latest: String) -> Bool {
    stored != latest
}

/// Never checked, or checked at least a week ago.
func dueForUpdateCheck(lastCheck: Date?, now: Date) -> Bool {
    guard let lastCheck else { return true }
    return now.timeIntervalSince(lastCheck) >= weeklyGap
}

/// The weekly store update looks after a store install under a license
/// that covers Firefox.
func covers(_ record: ConversionRecord, firefoxUnlimited: Bool) -> Bool {
    record.storeId != nil && record.browser == .firefox && firefoxUnlimited
}

// MARK: - History

/// The conversion history, kept as one JSON array of records in the order
/// the Mac app keeps them: newest first, at most 200. Not thread-safe: the
/// core holds it behind its lock.
final class History {
    private let url: URL?
    var records: [ConversionRecord]

    /// Loads `url`; nil keeps the history in memory only.
    init(url: URL?) {
        self.url = url
        records = url.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([ConversionRecord].self, from: $0) } ?? []
    }

    private func save() {
        guard let url, let json = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingPathExtension().appendingPathExtension("json.tmp")
        guard (try? json.write(to: tmp)) != nil else { return }
        _ = Foundation.rename(tmp.path, url.path)
    }

    /// Re-converting the same app replaces its record instead of stacking
    /// duplicates. Each browser keeps its own, and so does each Firefox
    /// profile: dropping one profile's record would orphan its add-on.
    func add(_ record: ConversionRecord) {
        records.removeAll {
            $0.browser == record.browser && $0.resolvedAppName == record.resolvedAppName && $0.profilePath == record.profilePath
        }
        records.insert(record, at: 0)
        if records.count > 200 { records.removeLast(records.count - 200) }
        save()
    }

    func get(_ id: UUID) -> ConversionRecord? {
        records.first { $0.id == id }
    }

    private func edit(_ id: UUID, _ change: (inout ConversionRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    func pendingFreeRemovals() -> [ConversionRecord] {
        records.filter { $0.freeRemovesAt != nil }
    }

    /// A license keeps what it covers.
    func keepFreeExtensions(covered: (ConversionRecord) -> Bool) {
        var changed = false
        for index in records.indices where records[index].freeRemovesAt != nil && covered(records[index]) {
            records[index].freeRemovesAt = nil
            changed = true
        }
        if changed { save() }
    }

    /// `icon`: the rebuilt source's icon; nil keeps the one recorded.
    func markUpdated(_ id: UUID, version: String, icon: Data?, now: Date = Date()) {
        edit(id) {
            $0.version = version
            $0.adHoc = false
            $0.lastUpdateCheck = now
            $0.lastUpdateFailed = false
            if let icon { $0.iconData = icon }
        }
    }

    func stampUpdateCheck(_ id: UUID, now: Date = Date()) {
        edit(id) { $0.lastUpdateCheck = now }
    }

    func markUpdateFailed(_ id: UUID) {
        edit(id) { $0.lastUpdateFailed = true }
    }

    func updateSource(_ id: UUID, path: String) {
        edit(id) { $0.sourcePath = path }
    }

    /// Drop records and delete their archived sources, except a source
    /// another record still uses: an add-on kept in two profiles has one.
    func dropRecords(_ gone: [UUID]) {
        guard !gone.isEmpty else { return }
        let sources = records.filter { gone.contains($0.id) }.map(\.sourcePath)
        records.removeAll { gone.contains($0.id) }
        for path in sources where !records.contains(where: { $0.sourcePath == path }) {
            CoreFiles.remove(URL(fileURLWithPath: path))
        }
        save()
    }

    /// Bring over Viaduct for Mac's records of the add-ons persist still
    /// keeps, so the Installed list keeps their icons and store updates.
    /// Each archived source is copied into `sources`: dropping a record
    /// deletes its source, which must never be Viaduct's file. A record this
    /// history already has for the add-on stays. Returns how many came over.
    @discardableResult
    func importRecords(_ incoming: [ConversionRecord], kept: [PersistAddon], sources: URL) -> Int {
        var added = 0
        for var record in incoming where record.browser == .firefox {
            guard let addon = record.addonId, let profile = record.profilePath else { continue }
            let stillKept = kept.contains { $0.id == addon && $0.profilePath == profile }
            let known = records.contains { $0.addonId == record.addonId && $0.profilePath == record.profilePath }
            if !stillKept || known { continue }
            let source = URL(fileURLWithPath: record.sourcePath)
            if FileManager.default.fileExists(atPath: source.path) {
                guard let copy = archiveSource(source, appName: record.resolvedAppName, root: sources) else { continue }
                record.sourcePath = copy.path
            }
            records.append(record)
            added += 1
        }
        if added > 0 {
            // Newest first; equal dates keep their order.
            records = records.enumerated()
                .sorted { $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset < $1.offset }
                .map(\.element)
            if records.count > 200 { records.removeLast(records.count - 200) }
            save()
        }
        return added
    }
}

// MARK: - Viaduct handoff

/// Viaduct for Mac's conversion history, or nothing when there's none to
/// read. 1.5 kept everything under `conversionHistory`; 1.6 moves the Firefox
/// records out of it to `firefoxHistory` before dropping them from its own
/// list, so both are read.
func viaductHistory(defaults: UserDefaults? = UserDefaults(suiteName: "com.magicelk235.viaduct")) -> [ConversionRecord] {
    guard let defaults else { return [] }
    var seen = Set<UUID>()
    return ["firefoxHistory", "conversionHistory"]
        .compactMap { defaults.data(forKey: $0) }
        .flatMap(decodeViaductHistory)
        .filter { seen.insert($0.id).inserted }
}

/// Viaduct's history from its JSON. Unreadable records are skipped with the
/// rest kept.
func decodeViaductHistory(_ json: Data) -> [ConversionRecord] {
    struct Lenient: Decodable {
        let record: ConversionRecord?
        init(from decoder: Decoder) throws { record = try? ConversionRecord(from: decoder) }
    }
    guard let values = try? JSONDecoder().decode([Lenient].self, from: json) else { return [] }
    return values.compactMap(\.record)
}

// MARK: - Settings

extension Settings {
    /// settings.json, or the defaults when it's missing or unreadable. Keys
    /// it doesn't have keep their defaults.
    static func load(from url: URL) -> Settings {
        struct Stored: Decodable {
            var firefox: String?
            var profile: String?
            var autoUpdate: Bool?
        }
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return Settings() }
        return Settings(firefox: stored.firefox, profile: stored.profile, autoUpdate: stored.autoUpdate ?? false)
    }

    func save(to url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            try encoder.encode(self).write(to: url)
        } catch {
            throw UserError(error.localizedDescription)
        }
    }
}
