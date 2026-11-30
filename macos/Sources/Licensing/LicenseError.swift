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
    /// A Safari key: it unlocks nothing Lavaduct converts to.
    case notForFirefox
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
        case .notForFirefox:
            return "That key unlocks Safari, which only Viaduct for Mac converts to. A Firefox or Mixed key works here."
        case .alreadyAdded:
            return "That key is already on this computer."
        case .unreachable:
            return "Couldn't reach the license server. Check your connection and try again."
        }
    }
}
