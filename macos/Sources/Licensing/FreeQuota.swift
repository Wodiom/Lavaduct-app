import Foundation

/// Free conversions per computer.
let freeQuota = 2

/// The free conversions spent on this computer, kept in free-conversions.json.
///
/// Soft on purpose, like Viaduct's UserDefaults count: deleting the file only
/// buys two more free conversions before the paywall returns.
final class FreeQuota: @unchecked Sendable {
    private struct Saved: Codable {
        var used: Int
    }

    let file: URL
    private let lock = NSLock()
    private var spent: Int

    init(file: URL) {
        self.file = file
        spent = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.used ?? 0
    }

    /// Conversions spent on the free plan. Only ever goes up.
    func used() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return spent
    }

    /// Free conversions left before the paywall (0 once spent).
    func remaining() -> Int {
        max(0, freeQuota - used())
    }

    func spend() {
        lock.lock()
        defer { lock.unlock() }
        spent += 1
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Saved(used: spent)) {
            LicenseStore.writeAtomically(file, data)
        }
    }
}
