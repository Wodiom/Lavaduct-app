import Foundation
import Security

/// Where the key itself lives.
protocol SecretStore: Sendable {
    func get() throws -> String?
    func set(_ key: String) throws
    func delete() throws
}

struct KeychainError: Error, Equatable {
    let status: OSStatus
}

/// The login Keychain: a generic password under the app's service, account
/// "license-key".
struct KeychainSecret: SecretStore {
    static let liveService = "com.wodiom.lavaduct.license"

    let service: String
    let account: String

    init(service: String = KeychainSecret.liveService, account: String = "license-key") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func get() throws -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func set(_ key: String) throws {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// The license key on this computer: the key itself in the Keychain, and
/// what it unlocks in license.json next to the app's settings.
///
/// The key is only written to license.json when the Keychain refused it: the
/// key is a purchase receipt, not a password, so a Keychain that won't take
/// it mustn't cost a paying user their key.
struct LicenseStore: Sendable {
    let file: URL
    let secrets: SecretStore

    init(file: URL, secrets: SecretStore) {
        self.file = file
        self.secrets = secrets
    }

    private struct LicenseFile: Codable {
        var tier: LicenseTier
        var activationId: String
        var lastValidated: Date
        var key: String?
    }

    /// The saved key, or nil. Never writes. A file that can't be read is
    /// left on disk untouched rather than treated as no key and replaced.
    func load() -> StoredKey? {
        guard let data = try? Data(contentsOf: file),
              let record = try? Self.decoder.decode(LicenseFile.self, from: data)
        else { return nil }
        let key: String
        if let inFile = record.key {
            key = inFile
        } else {
            guard let inKeychain = (try? secrets.get()) ?? nil else { return nil }
            key = inKeychain
        }
        return StoredKey(key: key, activationId: record.activationId, tier: record.tier,
                         lastValidated: record.lastValidated)
    }

    /// Writes the key, or forgets it with nil. An existing file that can't be
    /// read is moved aside first, and when that fails nothing is written, so
    /// it's never overwritten.
    func save(_ key: StoredKey?) {
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: file.path), !isReadable(), !moveAside() { return }
        guard let stored = key else {
            try? secrets.delete()
            try? fm.removeItem(at: file)
            return
        }
        let inKeychain = (try? secrets.set(stored.key)) != nil
        let record = LicenseFile(tier: stored.tier, activationId: stored.activationId,
                                 lastValidated: stored.lastValidated, key: inKeychain ? nil : stored.key)
        if let data = try? Self.encoder.encode(record) {
            Self.writeAtomically(file, data)
        }
    }

    private func isReadable() -> Bool {
        guard let data = try? Data(contentsOf: file) else { return false }
        return (try? Self.decoder.decode(LicenseFile.self, from: data)) != nil
    }

    private func moveAside() -> Bool {
        let aside = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.lastPathComponent).unreadable-\(Int(Date().timeIntervalSince1970))")
        if FileManager.default.fileExists(atPath: aside.path) { return false }
        return (try? FileManager.default.moveItem(at: file, to: aside)) != nil
    }

    // Dates as RFC 3339 text, like the Tauri app's license.json, with
    // fractional seconds so a check's time survives the round trip.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractionalFormatter().string(from: date))
        }
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = fractionalFormatter().date(from: text) ?? ISO8601DateFormatter().date(from: text) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an RFC 3339 date: \(text)")
        }
        return decoder
    }()

    private static func fractionalFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    /// Writes through a temporary file, so a crash never leaves half a file.
    static func writeAtomically(_ url: URL, _ data: Data) {
        try? data.write(to: url, options: .atomic)
    }
}
