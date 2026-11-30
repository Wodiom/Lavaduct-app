import Combine
import Foundation
import SystemConfiguration

// Polar license keys: activate, validate and deactivate, the key kept in the
// Keychain.
//
// One key per computer. Its tier comes from the benefit Polar sold it under:
// Firefox and Mixed unlock Firefox, the only browser converted here. Without
// one, Firefox follows the free plan (see `FreePlan`).
//
// Every launch checks the key with Polar. A key Polar turns down is dropped.
// A key that can't be checked keeps working for 14 days from its last good
// check, so a flaky network never locks a paying user out.

/// What the UI shows about the license. `problem` is what the launch check
/// wants the user to know: a key it dropped, or one it couldn't check for
/// too long.
struct LicenseStatus: Equatable {
    var tier: LicenseTier?
    var keyHint: String?
    var firefoxUnlimited: Bool
    var problem: String?
    /// Where activations are freed, for the activation-limit error.
    var portalURL: URL?
    /// Free conversions left before the paywall, and how many there were.
    var freeLeft: Int
    var freeQuota: Int
    /// The note by the convert field, or nil under a Firefox license.
    var freeBadge: String?
    /// The paywall's heading.
    var paywallTitle: String
    /// The License page's first line.
    var summary: String
}

/// Tells a free-plan user how many free conversions remain, so the paywall
/// isn't a surprise.
func freeBadge(_ freeLeft: Int) -> String {
    switch freeLeft {
    case 0: return "No free conversions left. Activate a license to keep going."
    case 1: return "1 free conversion left"
    default: return "\(freeLeft) free conversions left"
    }
}

/// The paywall's heading: it only says the quota is used when it is.
func paywallTitle(freeLeft: Int, quota: Int) -> String {
    freeLeft > 0 ? "Choose a license" : "You've used your \(quota) free conversions"
}

/// The License page's first line: whether Firefox is unlimited here, or how
/// many free conversions it has left.
func summary(firefoxUnlimited: Bool, freeLeft: Int, quota: Int) -> String {
    if firefoxUnlimited { return "Firefox is unlimited on this computer." }
    return "\(freeLeft) of \(quota) free conversions left. On the free plan, Lavaduct removes what you convert after 7 days."
}

/// The problem shown after an offline Remove: the key is gone from this
/// computer, but its Polar activation is still taken.
let activationNotFreed =
    "Lavaduct couldn't reach Polar to free this computer's activation. You can free it from Manage Activations."

let uncheckedTooLong =
    "Couldn't check your license key for 14 days. Lavaduct checks again the next time it opens with an internet connection."

/// Where a Buy link was clicked, reported with the purchase.
enum CheckoutSource: String {
    case paywall, settings
}

/// What goes into a checkout's utm_content: free conversions spent, add-ons
/// converted, and days since Lavaduct was installed.
struct CheckoutUsage: Equatable {
    var freeUsed: Int
    var installed: Int
    var days: Int
}

/// The tier's Polar checkout. The utm_* items are anonymous usage counts;
/// Polar attaches them to the checkout's metadata, which carries over to the
/// order. Keep this list in sync with the privacy page.
func trackedCheckoutURL(link: URL, source: CheckoutSource, usage: CheckoutUsage, appVersion: String) -> URL {
    guard var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return link }
    components.queryItems = (components.queryItems ?? []) + [
        URLQueryItem(name: "utm_source", value: "app"),
        URLQueryItem(name: "utm_medium", value: source.rawValue),
        URLQueryItem(name: "utm_content",
                     value: "conversions-\(usage.freeUsed)_installed-\(usage.installed)_days-\(max(0, usage.days))"),
        URLQueryItem(name: "utm_term", value: "app-\(appVersion)_macOS"),
    ]
    return components.url ?? link
}

/// The Mac's name from Sharing settings, the label its Polar activation goes
/// by. Not `Host.current().localizedName`, which can block on the network.
func computerName() -> String {
    if let name = SCDynamicStoreCopyComputerName(nil, nil) as String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
    }
    return "Mac"
}

/// Thread-safe (the core asks canConvert from background work); publishes
/// changes on the main thread.
final class LicenseManager: ObservableObject, @unchecked Sendable {
    static let shared: LicenseManager = {
        let config = Paths.platform().config
        return LicenseManager(
            store: LicenseStore(file: config.appendingPathComponent("license.json"), secrets: KeychainSecret()),
            polar: PolarClient.live,
            benefitIds: PolarConfig.benefitIds,
            now: Date.init,
            label: computerName(),
            quota: FreeQuota(file: config.appendingPathComponent("free-conversions.json")),
            configDir: config)
    }()

    @Published private(set) var current: LicenseStatus

    private struct State {
        var key: StoredKey?
        var problem: String?
        /// Whether the launch check has an answer yet. The free plan waits
        /// for it, so a paying user is never swept while it runs.
        var hasLaunchAnswer = false
        /// Keys on their way in, so pasting one twice can't use up a second
        /// activation.
        var beingAdded: Set<String> = []
    }

    /// What Polar said about a key.
    private enum Answer {
        case good(LicenseTier)
        /// It turned the key down, in its own words when it gave some.
        case refused(String?)
        /// Nothing that settles it, so the key stays as it was.
        case unanswered
    }

    private let store: LicenseStore
    private let polar: PolarLicensing
    private let benefitIds: [(LicenseTier, String)]
    private let now: () -> Date
    /// The label this computer's Polar activation goes by.
    private let label: String
    private let quota: FreeQuota
    private let portalURL: URL?
    private let checkoutLink: (LicenseTier) -> URL?
    private let configDir: URL?
    private let appVersion: String
    private let lock = NSLock()
    private var state: State

    init(store: LicenseStore, polar: PolarLicensing, benefitIds: [(LicenseTier, String)],
         now: @escaping () -> Date, label: String, quota: FreeQuota,
         portalURL: URL? = PolarConfig.portalURL,
         checkoutLink: @escaping (LicenseTier) -> URL? = PolarConfig.checkoutLink,
         configDir: URL? = nil,
         appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.store = store
        self.polar = polar
        self.benefitIds = benefitIds
        self.now = now
        self.label = label
        self.quota = quota
        self.portalURL = portalURL
        self.checkoutLink = checkoutLink
        self.configDir = configDir
        self.appVersion = appVersion
        state = State(key: store.load())
        current = LicenseStatus(tier: nil, keyHint: nil, firefoxUnlimited: false, problem: nil, portalURL: nil,
                                freeLeft: 0, freeQuota: freeQuota, freeBadge: nil, paywallTitle: "", summary: "")
        current = status()
    }

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    /// Refreshes `current` on the main thread with the status as it is then.
    private func publish() {
        if Thread.isMainThread {
            current = status()
        } else {
            DispatchQueue.main.async { self.current = self.status() }
        }
    }

    func status() -> LicenseStatus {
        let date = now()
        let (key, problem) = withState { ($0.key, $0.problem) }
        let unlimited = Self.unlocksFirefox(key, at: date)
        let freeLeft = quota.remaining()
        return LicenseStatus(
            tier: key?.tier,
            keyHint: key?.maskedKey,
            firefoxUnlimited: unlimited,
            problem: problem,
            portalURL: portalURL,
            freeLeft: freeLeft,
            freeQuota: freeQuota,
            freeBadge: unlimited ? nil : freeBadge(freeLeft),
            paywallTitle: paywallTitle(freeLeft: freeLeft, quota: freeQuota),
            summary: summary(firefoxUnlimited: unlimited, freeLeft: freeLeft, quota: freeQuota))
    }

    /// The gate a conversion checks: a Firefox license always passes, the
    /// free plan until its conversions are spent.
    func canConvert() -> Bool {
        firefoxUnlimited() || quota.remaining() > 0
    }

    /// Spends one free conversion, after one went through. Does nothing
    /// under a Firefox license.
    func spendFreeConversion() {
        guard !firefoxUnlimited() else { return }
        quota.spend()
        publish()
    }

    func freeConversionsUsed() -> Int {
        quota.used()
    }

    /// Whether the key, while within its grace, unlocks Firefox. Read from
    /// the saved key at launch, so a paying user is right before the check
    /// answers; the check can only take it away.
    func firefoxUnlimited() -> Bool {
        Self.unlocksFirefox(withState { $0.key }, at: now())
    }

    func hasLaunchAnswer() -> Bool {
        withState { $0.hasLaunchAnswer }
    }

    private static func unlocksFirefox(_ key: StoredKey?, at date: Date) -> Bool {
        guard let key else { return false }
        return key.tier.unlocksFirefox && key.isUsable(at: date)
    }

    /// The launch check.
    func validateStoredKey() async {
        let checked: StoredKey? = withState {
            $0.problem = nil
            return $0.key
        }
        guard let checked else {
            withState { $0.hasLaunchAnswer = true }
            publish()
            return
        }
        let answer = await check(checked)

        let date = now()
        withState { state in
            // A key added or removed while the check ran is left alone.
            if state.key?.key == checked.key {
                switch answer {
                case .good(let tier):
                    state.key?.tier = tier
                    state.key?.lastValidated = date
                    store.save(state.key)
                case .refused(let reason):
                    let message = "Your \(checked.tier.displayName) license key no longer works on this computer."
                    state.key = nil
                    state.problem = reason.map { "\(message) \($0)" } ?? message
                    store.save(nil)
                case .unanswered:
                    if !checked.isUsable(at: date) {
                        state.problem = uncheckedTooLong
                    }
                }
            }
            state.hasLaunchAnswer = true
        }
        publish()
    }

    /// Asks Polar about a key. A benefit that isn't in `benefitIds` counts as
    /// no answer: drift in the settings mustn't cost a paying user their key.
    private func check(_ key: StoredKey) async -> Answer {
        do {
            let benefit = try await polar.validate(key: key.key, activationId: key.activationId)
            return LicenseTier.fromBenefit(benefit, in: benefitIds).map(Answer.good) ?? .unanswered
        } catch LicenseError.rejected(let message) {
            return .refused(message)
        } catch LicenseError.unknownKey {
            return .refused(nil)
        } catch {
            return .unanswered
        }
    }

    /// Adds a key the user typed or pasted. Polar activates it for this
    /// computer. The key already here, past its grace, is checked again
    /// instead, which needs no activation. A new key replaces the old one,
    /// whose activation is given back. Throws `LicenseError`.
    func activate(_ typed: String) async throws {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LicenseError.unknownKey }
        let date = now()
        let stale: Result<StoredKey?, LicenseError> = withState { state in
            let stored = state.key?.key == key ? state.key : nil
            if let stored, stored.isUsable(at: date) { return .failure(.alreadyAdded) }
            guard state.beingAdded.insert(key).inserted else { return .failure(.alreadyAdded) }
            return .success(stored)
        }
        let stored = try stale.get()
        defer {
            withState { _ = $0.beingAdded.remove(key) }
            publish()
        }
        if let stored {
            try await checkAgain(stored)
        } else {
            try await activateNew(key)
        }
    }

    private func activateNew(_ key: String) async throws {
        let activation: PolarActivation
        do {
            activation = try await polar.activate(key: key, label: label)
        } catch let error as LicenseError {
            throw error
        } catch {
            throw LicenseError.unreachable
        }
        guard let tier = LicenseTier.fromBenefit(activation.benefitId, in: benefitIds) else {
            // A key for another product on the same Polar account.
            try? await polar.deactivate(key: key, activationId: activation.activationId)
            throw LicenseError.notForThisApp
        }
        guard tier.unlocksFirefox else {
            try? await polar.deactivate(key: key, activationId: activation.activationId)
            throw LicenseError.notForFirefox
        }
        let added = StoredKey(key: key, activationId: activation.activationId, tier: tier, lastValidated: now())
        let replaced: StoredKey? = withState { state in
            let replaced = state.key
            state.key = added
            store.save(added)
            state.problem = nil
            return replaced
        }
        if let old = replaced, old.key != key {
            do {
                try await polar.deactivate(key: old.key, activationId: old.activationId)
            } catch {
                if (error as? LicenseError ?? .unreachable) == .unreachable {
                    withState { $0.problem = activationNotFreed }
                }
            }
        }
    }

    /// Checks the stored key past its grace and keeps what Polar says, like
    /// the launch check does. Throws when the key isn't back.
    private func checkAgain(_ stored: StoredKey) async throws {
        let answer = await check(stored)
        let date = now()
        let failure: LicenseError? = withState { state in
            // Removed while the check ran.
            guard state.key?.key == stored.key else { return nil }
            switch answer {
            case .good(let tier):
                state.key?.tier = tier
                state.key?.lastValidated = date
                store.save(state.key)
                state.problem = nil
                return nil
            case .refused(let reason):
                state.key = nil
                state.problem = nil
                store.save(nil)
                return reason.map(LicenseError.rejected) ?? .unknownKey
            case .unanswered:
                return .unreachable
            }
        }
        if let failure { throw failure }
    }

    /// Forgets the key on this computer. Its activation is given back first,
    /// so it can go on another computer, and the key goes anyway when Polar
    /// can't be reached; `problem` then says the activation is still taken.
    func deactivate() async {
        guard let key = withState({ $0.key }) else { return }
        var freed = true
        do {
            try await polar.deactivate(key: key.key, activationId: key.activationId)
        } catch {
            freed = (error as? LicenseError ?? .unreachable) != .unreachable
        }
        let date = now()
        withState { state in
            if state.key?.key == key.key {
                state.key = nil
                store.save(nil)
            }
            if freed {
                state.problem = state.key.flatMap { $0.isUsable(at: date) ? nil : uncheckedTooLong }
            } else {
                state.problem = activationNotFreed
            }
        }
        publish()
    }

    /// The tier's checkout with this computer's usage counts, or nil when
    /// this build sells no such tier. `installed` is how many add-ons the
    /// window lists.
    func checkoutURL(tier: LicenseTier, source: CheckoutSource, installed: Int) -> URL? {
        guard let link = checkoutLink(tier) else { return nil }
        let usage = CheckoutUsage(freeUsed: freeConversionsUsed(), installed: installed, days: daysInstalled())
        return trackedCheckoutURL(link: link, source: source, usage: usage, appVersion: appVersion)
    }

    /// Days since the app's config folder was made, standing in for the
    /// install date.
    private func daysInstalled() -> Int {
        guard let configDir,
              let created = try? configDir.resourceValues(forKeys: [.creationDateKey]).creationDate
        else { return 0 }
        return Int(Date().timeIntervalSince(created) / 86_400)
    }
}
