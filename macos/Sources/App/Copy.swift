import Foundation

// The words the windows show, and the small rules behind them. Ported from
// the Tauri app's src/copy.ts and the screens, which took them from Viaduct
// for Mac, so both apps read the same.

/// A running stage's two lines on the converting card.
struct StageCopy: Equatable {
    let title: String
    let subtitle: String
}

/// A pasted Chrome Web Store link or bare id, as the source `convert` takes,
/// with a readable name for the card.
struct StoreLink: Equatable {
    let source: String
    let id: String
    let name: String
}

/// A license that unlocks Firefox, with its price.
struct TierInfo: Equatable, Identifiable {
    let tier: LicenseTier
    let name: String
    let price: String
    var id: LicenseTier { tier }
}

enum Copy {
    // MARK: Converting

    /// The card's lines for the stage the core reports.
    static func stage(_ stage: Stage) -> StageCopy {
        switch stage {
        case .downloading: return StageCopy(title: "Downloading from Chrome Web Store", subtitle: "This usually takes a few seconds")
        case .converting: return StageCopy(title: "Converting for Firefox", subtitle: "Patching Chrome APIs for Firefox")
        case .installing: return StageCopy(title: "Adding to Firefox", subtitle: "Firefox keeps it from now on")
        case .done: return StageCopy(title: "Installed", subtitle: "It's on in Firefox")
        }
    }

    static let finishing = StageCopy(title: "Finishing up", subtitle: "Almost there")
    /// Before the core's first report, a local file is unpacking.
    static let unpacking = StageCopy(title: "Unpacking extension", subtitle: "Opening the package")

    /// Names the step that broke.
    static func failedHeadline(_ lastStage: Stage?) -> String {
        guard let lastStage, lastStage != .done else { return "Conversion failed" }
        let title = stage(lastStage).title
        // Lower only the first letter, so "Firefox" keeps its capital.
        return "Failed while " + title.prefix(1).lowercased() + title.dropFirst()
    }

    /// How many orbiting parts each stage has absorbed.
    static func absorbed(by stage: Stage?) -> Int {
        switch stage {
        case .converting: return 2
        case .installing, .done: return 5
        default: return 0
        }
    }

    // MARK: Firefox

    static let firefoxDownloadURL = URL(string: "https://www.mozilla.org/firefox/new/")!
    static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    static let diskAccessNote =
        "Lavaduct needs Full Disk Access to add extensions to Firefox. In Privacy & Security › Full Disk Access, add Lavaduct and turn it on, then come back."

    /// The profile picker's entry: the name, then the marks that set it apart.
    static func profileLabel(_ profile: FirefoxProfile) -> String {
        let marks = [profile.isDefault ? "Firefox's default" : nil, profile.inUse ? "open now" : nil].compactMap { $0 }
        return marks.isEmpty ? profile.name : "\(profile.name) — \(marks.joined(separator: ", "))"
    }

    /// A Firefox install's name: its channel, unless it's the release one.
    static func firefoxName(channel: String) -> String {
        if channel.isEmpty || channel == "release" { return "Firefox" }
        return "Firefox " + channel.prefix(1).uppercased() + channel.dropFirst()
    }

    /// The profile's name in Firefox, else its folder name.
    static func profileName(_ path: String, profiles: [FirefoxProfile]) -> String {
        if let name = profiles.first(where: { $0.path == path })?.name { return name }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    // MARK: Free plan

    /// Whole days until `removesAt`, rounded up, as the warnings count them.
    static func daysLeft(_ removesAt: Date, now: Date = Date()) -> Int {
        Int((removesAt.timeIntervalSince(now) / 86_400).rounded(.up))
    }

    /// A free-plan add-on's line in a list.
    static func removalLine(_ removesAt: Date, now: Date = Date()) -> String {
        let days = daysLeft(removesAt, now: now)
        if days <= 0 { return "Removal pending" }
        if days == 1 { return "Removed tomorrow" }
        return "Removed in \(days) days"
    }

    /// The free plan's warning title, which the window shows as a banner.
    static func removalWarning(name: String, days: Int) -> String {
        days <= 1 ? "\(name) will be removed tomorrow" : "\(name) will be removed in \(days) days"
    }

    /// What a row says under the name: the version, or when the free plan removes it.
    static func addonStatus(_ addon: InstalledAddon, now: Date = Date()) -> String {
        addon.removesAt.map { removalLine($0, now: now) } ?? "Version \(addon.version)"
    }

    /// The main window's list: soonest free-plan removal first, the rest in
    /// the order they came.
    static func recentOrder(_ installed: [InstalledAddon]) -> [InstalledAddon] {
        installed.enumerated()
            .sorted { a, b in
                let x = a.element.removesAt ?? .distantFuture, y = b.element.removesAt ?? .distantFuture
                return x == y ? a.offset < b.offset : x < y
            }
            .map(\.element)
    }

    /// The removal the banner names: a warning the free plan just sent, else
    /// the soonest one once it's three days out.
    static func dueRemoval(installed: [InstalledAddon], warning: (name: String, daysLeft: Int)?,
                           now: Date = Date()) -> (name: String, daysLeft: Int)? {
        if let warning { return warning }
        let soonest = installed
            .compactMap { addon in addon.removesAt.map { (name: addon.name, daysLeft: daysLeft($0, now: now)) } }
            .enumerated()
            .min { a, b in a.element.daysLeft == b.element.daysLeft ? a.offset < b.offset : a.element.daysLeft < b.element.daysLeft }?
            .element
        guard let soonest, soonest.daysLeft <= 3 else { return nil }
        return soonest
    }

    // MARK: License

    /// The licenses that unlock Firefox. Safari's alone means nothing here.
    static let firefoxTiers = [
        TierInfo(tier: .firefox, name: "Firefox", price: "$19"),
        TierInfo(tier: .mixed, name: "Mixed", price: "$29"),
    ]

    static let activationMessage =
        "A license makes its browser unlimited and keeps what you convert there. You pay once, with no subscription."
    static let haveKey = "Bought one already? Paste the key from your purchase email."
    static let keyPlaceholder = "XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"

    // MARK: Sources

    /// A pasted Chrome Web Store link or bare id; nil when it's neither.
    static func storeLink(_ input: String) -> StoreLink? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isChromeId(text) { return StoreLink(source: text, id: text, name: text) }
        guard let url = URLComponents(string: text), url.scheme != nil,
              let host = url.host?.lowercased(),
              ["chromewebstore.google.com", "chrome.google.com"].contains(host) else { return nil }
        let parts = url.percentEncodedPath.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(where: isChromeId) else { return nil }
        let id = parts[index]
        let before = index > 0 ? parts[index - 1] : nil
        let slug = before.flatMap { $0 == "detail" ? nil : $0 }
        let name = slug.map { slug in
            (slug.removingPercentEncoding ?? slug)
                .split(separator: "-")
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        } ?? id
        let path = slug.map { "\($0)/\(id)" } ?? id
        return StoreLink(source: "https://chromewebstore.google.com/detail/\(path)", id: id, name: name)
    }

    /// The file or folder name a path ends in, without .crx or .zip.
    static func sourceName(_ path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        let lower = last.lowercased()
        if lower.hasSuffix(".crx") || lower.hasSuffix(".zip") { return String(last.dropLast(4)) }
        return last
    }

    /// A picked or dropped `manifest.json` stands for its folder.
    static func sourcePath(_ url: URL) -> String {
        url.lastPathComponent.lowercased() == "manifest.json" ? url.deletingLastPathComponent().path : url.path
    }

    // MARK: Settings

    /// "Loaded 4 hours ago", worded like RelativeDateTimeFormatter in English.
    static func loadedAgo(_ lastLoad: Date?, now: Date = Date()) -> String {
        guard let lastLoad else { return "Not loaded yet" }
        let seconds = jsRound(min(lastLoad, now).timeIntervalSince(now))
        for (unit, size) in [("day", 86_400.0), ("hour", 3_600.0), ("minute", 60.0)] where abs(seconds) >= size {
            return "Loaded " + relative(Int(jsRound(seconds / size)), unit)
        }
        return "Loaded " + relative(Int(seconds), "second")
    }

    /// Halves round up, toward +∞, as JavaScript's Math.round does.
    private static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    private static func relative(_ value: Int, _ unit: String) -> String {
        let count = "\(abs(value)) \(unit)\(abs(value) == 1 ? "" : "s")"
        return value < 0 ? "\(count) ago" : "in \(count)"
    }

    /// "Downloading… 40%", or without a size, how much so far.
    static func downloadStatus(downloaded: UInt64, total: UInt64?) -> String {
        if let total, total > 0 {
            return "Downloading… \(min(100, Int(Double(downloaded) / Double(total) * 100)))%"
        }
        return "Downloading… " + String(format: "%.1f", Double(downloaded) / 1_000_000) + " MB"
    }
}

/// Back and forward through the pages visited, like System Settings.
struct PageHistory<Page: Equatable>: Equatable {
    private(set) var visited: [Page]
    private(set) var index = 0

    init(_ initial: Page) { visited = [initial] }

    var current: Page { visited[index] }
    var canBack: Bool { index > 0 }
    var canForward: Bool { index < visited.count - 1 }

    /// A new page drops whatever was ahead of this one.
    mutating func go(_ page: Page) {
        guard page != current else { return }
        visited = Array(visited.prefix(index + 1)) + [page]
        index += 1
    }

    mutating func step(_ delta: Int) {
        let target = index + delta
        if visited.indices.contains(target) { index = target }
    }
}

/// The convert progress model from the Mac app's GlassProgressBar, advanced
/// once per 50 ms tick. It models real work rather than a timeline:
/// finishing races to 100%; behind the real phase it catches up quickly; ahead
/// of it, it creeps toward a soft ceiling, slower the higher it is, so it never
/// freezes and never overruns by much.
enum ProgressModel {
    static let tick: TimeInterval = 0.05

    static func next(_ current: Double, fraction: Double, finishing: Bool) -> Double {
        if finishing { return min(current + (1 - current) * 0.22 + 0.01, 1) }
        let gap = fraction - current
        if gap > 0.001 { return min(current + gap * 0.28 + 0.002, 0.995) }
        let ceiling = min(fraction + 0.06, 0.985)
        if current >= ceiling { return current }
        let remaining = 1 - current
        let creep = 0.006 * remaining * remaining
        return min(current + max(creep, 0.0004), ceiling)
    }
}
