import Foundation

// Free plan: keeps a converted add-on for 7 days, warns at 3 and 1 days
// left, then removes it.
//
// A Firefox (or Mixed) license keeps it. This owns that clock: the removal,
// the warnings before it, and a note once it's gone. The add-ons themselves
// live in the conversion history, reached through `FreeConversions`.

/// How long a free conversion is kept.
let freeKeepFor: TimeInterval = 7 * 86_400

/// How long a removal that didn't go through waits for its next try. Firefox
/// can hold on to an add-on until it quits, so trying again at once would
/// only fail again.
let freeRetryAfterFailure: TimeInterval = 3_600

/// Days before the removal that a free user gets warned. Few on purpose: a
/// notification every day trains people to switch them off, and then the one
/// that matters doesn't arrive.
let freeWarnDaysLeft = [3, 1]

/// An add-on converted on the free plan, with the time it goes. Entries
/// without a date are never pending and are skipped.
struct FreeAddon: Equatable, Sendable {
    var id: UUID
    var name: String
    var removesAt: Date?
}

/// The conversion history, as far as the free plan needs it.
protocol FreeConversions: AnyObject, Sendable {
    /// Every add-on that still has a removal date, due or not.
    func pendingRemovals() async -> [FreeAddon]
    /// Clears every removal date: a Firefox license keeps them all.
    func keepAll() async
    /// Uninstalls every add-on due by `now`, without restarting Firefox, and
    /// forgets it. One that doesn't go keeps its record and date, for the
    /// retry. Returns the ones removed.
    func removeExpired(now: Date) async -> [FreeAddon]
}

/// What the free plan needs to know about the license.
protocol Entitlement: AnyObject, Sendable {
    func firefoxUnlimited() -> Bool
    /// False while the launch check runs, so a paying user is never swept
    /// before it answers.
    func hasLaunchAnswer() -> Bool
}

extension LicenseManager: Entitlement {}

/// A warning before a removal.
struct Warning: Equatable, Sendable {
    var name: String
    var daysLeft: Int

    var title: String {
        daysLeft == 1 ? "\(name) will be removed tomorrow" : "\(name) will be removed in \(daysLeft) days"
    }

    static let body = "Upgrade to keep it."
}

protocol FreePlanNotifier: AnyObject, Sendable {
    func warn(_ warning: Warning)
    func removed(name: String)
    /// Removal dates changed without anything being removed.
    func changed()
}

extension FreePlanNotifier {
    func changed() {}
}

/// When a conversion made right now gets removed, or nil if it's kept.
func removalDate(unlimited: Bool, now: Date) -> Date? {
    unlimited ? nil : now.addingTimeInterval(freeKeepFor)
}

/// When the next sweep is due: the first removal still ahead, or a retry for
/// one whose time came but that didn't go through.
func nextSweepDate(_ removalDates: [Date], now: Date) -> Date? {
    removalDates.map { $0 > now ? $0 : now.addingTimeInterval(freeRetryAfterFailure) }.min()
}

private func warningKey(_ id: UUID, _ days: Int) -> String {
    "\(id.uuidString)-\(days)"
}

/// Whole days left, rounded up, so a removal 30 hours away is 2 days.
func freeDaysLeft(_ removesAt: Date, now: Date) -> Int {
    let seconds = max(1, Int(removesAt.timeIntervalSince(now)))
    return (seconds + 86_399) / 86_400
}

/// The warnings due now, and the warnings sent once these go out. Several
/// due for one add-on (the app was closed for days) make one warning, with
/// the days actually left, so a sync never fires a burst of them at once.
/// Entries for add-ons no longer pending are dropped.
func dueWarnings(_ pending: [FreeAddon], now: Date, warned: Set<String>) -> (due: [Warning], sent: Set<String>) {
    var sent = Set<String>()
    var due: [Warning] = []
    for addon in pending {
        guard let removesAt = addon.removesAt else { continue }
        for days in freeWarnDaysLeft where warned.contains(warningKey(addon.id, days)) {
            sent.insert(warningKey(addon.id, days))
        }
        if removesAt <= now { continue }
        var fresh = false
        for days in freeWarnDaysLeft where now >= removesAt.addingTimeInterval(-Double(days) * 86_400) {
            if sent.insert(warningKey(addon.id, days)).inserted { fresh = true }
        }
        if fresh {
            due.append(Warning(name: addon.name, daysLeft: freeDaysLeft(removesAt, now: now)))
        }
    }
    return (due, sent)
}

/// The next time a warning not yet sent comes due.
func nextWarningDate(_ pending: [FreeAddon], now: Date, warned: Set<String>) -> Date? {
    var dates: [Date] = []
    for addon in pending {
        guard let removesAt = addon.removesAt else { continue }
        for days in freeWarnDaysLeft {
            let at = removesAt.addingTimeInterval(-Double(days) * 86_400)
            if at > now && !warned.contains(warningKey(addon.id, days)) { dates.append(at) }
        }
    }
    return dates.min()
}

final class FreePlan: @unchecked Sendable {
    private struct SavedState: Codable {
        /// `<id>-<days>` for every warning sent.
        var warned: Set<String> = []
    }

    private struct Sweep {
        var running = false
        /// Another sync came in while a sweep was running.
        var again = false
    }

    private let conversions: FreeConversions
    private let entitlement: Entitlement
    private let notifier: FreePlanNotifier
    private let stateURL: URL
    private let clock: () -> Date
    private let lock = NSLock()
    private var sweep = Sweep()
    private var timer: DispatchSourceTimer?
    private var wake: Date?

    init(conversions: FreeConversions, entitlement: Entitlement, notifier: FreePlanNotifier, stateURL: URL,
         clock: @escaping () -> Date = Date.init) {
        self.conversions = conversions
        self.entitlement = entitlement
        self.notifier = notifier
        self.stateURL = stateURL
        self.clock = clock
    }

    /// The time removals go by. A debug build adds the
    /// LAVADUCT_APP_FREE_PLAN_CLOCK_OFFSET environment variable, in seconds,
    /// so a removal can be tried without waiting a week.
    static var clock: () -> Date {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["LAVADUCT_APP_FREE_PLAN_CLOCK_OFFSET"],
           let offset = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return { Date().addingTimeInterval(TimeInterval(offset)) }
        }
        #endif
        return Date.init
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The first sync, after `launchCheck` (the license's launch check) when
    /// one is given: nothing is swept until the license has an answer.
    func start(after launchCheck: (@Sendable () async -> Void)? = nil) {
        Task {
            await launchCheck?()
            await self.runSync()
        }
    }

    /// Brings the free plan in line with the history and license, in the
    /// background. Safe to call as often as anything changes.
    func sync() {
        Task { await self.runSync() }
    }

    /// Brings removals, warnings and the timer in line with the license.
    /// Returns the add-ons it removed. Does nothing until the license check
    /// has an answer. A call while a sweep runs makes that sweep go once more
    /// instead of starting a second one.
    @discardableResult
    func runSync() async -> [FreeAddon] {
        guard entitlement.hasLaunchAnswer() else { return [] }
        let started: Bool = locked {
            if sweep.running {
                sweep.again = true
                return false
            }
            sweep.running = true
            return true
        }
        guard started else { return [] }

        var removed: [FreeAddon] = []
        var kept = false
        var sweptAt: Date
        while true {
            locked { sweep.again = false }
            sweptAt = clock()
            if entitlement.firefoxUnlimited(), !(await conversions.pendingRemovals()).isEmpty {
                await conversions.keepAll()
                kept = true
            }
            removed += await conversions.removeExpired(now: sweptAt)
            let done: Bool = locked {
                if sweep.again { return false }
                sweep.running = false
                return true
            }
            if done { break }
        }
        for addon in removed {
            notifier.removed(name: addon.name)
        }
        if kept && removed.isEmpty {
            notifier.changed()
        }

        let pending = await conversions.pendingRemovals()
        let now = clock()
        let saved = loadState()
        let (warnings, warned) = dueWarnings(pending, now: now, warned: saved.warned)
        for warning in warnings {
            notifier.warn(warning)
        }
        if warned != saved.warned {
            saveState(SavedState(warned: warned))
        }

        // Only a removal due by the time the sweep went by can have failed;
        // one that came due as the sweep waited on Firefox is simply next.
        let next = [nextSweepDate(pending.compactMap(\.removesAt), now: sweptAt),
                    nextWarningDate(pending, now: now, warned: warned)]
            .compactMap { $0 }
            .min()
        arm(next, now: now)
        return removed
    }

    /// When the timer wakes next, or nil when nothing is due.
    var nextWake: Date? {
        locked { wake }
    }

    /// Wakes for the next sweep due. Re-armed on every sync.
    private func arm(_ next: Date?, now: Date) {
        locked {
            wake = next
            timer?.cancel()
            timer = nil
            guard let next else { return }
            let delay = max(1, next.timeIntervalSince(now) + 1)
            let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            source.schedule(deadline: .now() + delay)
            source.setEventHandler { [weak self] in
                self?.sync()
            }
            timer = source
            source.resume()
        }
    }

    private func loadState() -> SavedState {
        (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(SavedState.self, from: $0) }
            ?? SavedState()
    }

    private func saveState(_ state: SavedState) {
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            LicenseStore.writeAtomically(stateURL, data)
        }
    }
}
