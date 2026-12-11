import Foundation

/// What a license key buys. The raw values are stored in license.json, so
/// they never change. Lavaduct sells one license, Pro, under the Firefox
/// tier; keys bought as Mixed, which once covered both apps, still unlock it
/// and show as Pro. Safari keys are Viaduct's.
enum LicenseTier: String, Codable, CaseIterable, Identifiable, Sendable {
    case firefox, safari, mixed

    var id: Self { self }

    var displayName: String {
        switch self {
        case .firefox, .mixed: return "Pro"
        case .safari: return "Safari"
        }
    }

    /// Whether Firefox converts without the free-plan limits under this
    /// tier. Firefox is the only browser Lavaduct converts to.
    var unlocksFirefox: Bool {
        self == .firefox || self == .mixed
    }

    /// Matches a Polar benefit ID to its tier. Keys from any other benefit
    /// (another product on the same organization) give nil.
    static func fromBenefit(_ benefitId: String, in benefitIds: [(LicenseTier, String)]) -> LicenseTier? {
        benefitIds.first { $0.1 == benefitId }?.0
    }
}

/// The key on this computer, with the tier it unlocks and when it last
/// checked out with Polar.
struct StoredKey: Equatable, Sendable {
    var key: String
    /// Polar's activation for this computer.
    var activationId: String
    var tier: LicenseTier
    var lastValidated: Date

    /// How long a key keeps working without reaching Polar.
    static let offlineGrace: TimeInterval = 14 * 86_400

    func isUsable(at now: Date) -> Bool {
        now.timeIntervalSince(lastValidated) < Self.offlineGrace
    }

    /// Enough of the key to tell it apart in Settings.
    var maskedKey: String {
        "••••" + key.suffix(6)
    }
}
