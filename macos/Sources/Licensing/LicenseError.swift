import Foundation

/// Why a key couldn't be added or checked. Only `.unreachable` leaves a
/// stored key alone; the rest mean Polar looked at the key and said no.
enum LicenseError: LocalizedError, Equatable, Sendable {
    /// Polar said no, in its own words.
    case rejected(String)
    /// Polar's words. The UI adds a Manage Activations button.
    case activationLimitReached(String)
    case unknownKey
    case notForThisApp
    /// A Viaduct for Mac key: it unlocks Safari, which Lavaduct doesn't convert to.
    case forViaduct
    case alreadyAdded
    /// No answer, or one Lavaduct can't read.
    case unreachable

    var errorDescription: String? {
        switch self {
        case .rejected(let message), .activationLimitReached(let message):
            return message
        case .unknownKey:
            return "That key wasn't found. Copy it again from your purchase email."
        case .notForThisApp:
            return "That key is for a different app."
        case .forViaduct:
            return "That key is for Viaduct for Mac. Lavaduct needs a Pro license."
        case .alreadyAdded:
            return "That key is already on this computer."
        case .unreachable:
            return "Couldn't reach the license server. Check your connection and try again."
        }
    }
}
