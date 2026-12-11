import AppKit
import Sparkle

/// A newer Lavaduct on GitHub Releases.
struct AppUpdate: Equatable {
    var version: String
    var currentVersion: String
    var notes: String?
    var date: String?
}

/// Lavaduct's own updates, through Sparkle (feed and key in Info.plist).
///
/// Sparkle draws nothing: this is its user driver, and Settings → General →
/// App updates shows every step. At launch it checks quietly and publishes
/// `available` when there's a newer version. Nothing downloads until the user
/// clicks Update Now, which downloads, installs and relaunches.
@MainActor
final class Updater: NSObject, ObservableObject, SPUUserDriver {
    static let shared = Updater()
    /// What `install` throws when there's nothing to install.
    static let upToDate = "Lavaduct is up to date."

    /// The update the last check found.
    @Published private(set) var available: AppUpdate?
    /// While an update downloads: bytes so far, and the size once known.
    @Published private(set) var downloaded: (bytes: UInt64, total: UInt64?)?

    private var updater: SPUUpdater?
    private var startError: Error?
    /// Sparkle's question about the update found; answering it installs.
    private var found: ((SPUUserUpdateChoice) -> Void)?
    private var checking: CheckedContinuation<AppUpdate?, Error>?
    private var installing: CheckedContinuation<Void, Error>?

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// Starts Sparkle. Called once at launch.
    func start() {
        guard updater == nil else { return }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
        // Only the launch check and the Settings button look for updates, and
        // nothing downloads before the user says so.
        updater.automaticallyChecksForUpdates = false
        updater.automaticallyDownloadsUpdates = false
        do {
            try updater.start()
            self.updater = updater
        } catch {
            startError = error
        }
    }

    /// The quiet launch check. A failure (offline, no release yet) stays quiet.
    func checkAtLaunch() {
        guard let updater, !updater.sessionInProgress else { return }
        updater.checkForUpdatesInBackground()
    }

    /// A newer version, or nil when this one is current.
    func check() async throws -> AppUpdate? {
        #if DEBUG
        if tourMode {
            try? await Task.sleep(nanoseconds: 200_000_000)
            return available
        }
        #endif
        guard let updater else { throw UserError("Couldn't check for updates: \(startError?.localizedDescription ?? "Sparkle didn't start.")") }
        if found != nil, let available { return available }
        return try await withCheckedThrowingContinuation { continuation in
            checking?.resume(returning: nil)
            checking = continuation
            updater.checkForUpdates()
        }
    }

    /// Downloads and installs the update the last check found, then relaunches.
    func install() async throws {
        #if DEBUG
        if tourMode {
            // Partway through the download, for as long as the step lasts.
            downloaded = (41_900_000, 104_200_000)
            try await Task.sleep(nanoseconds: 3_600_000_000_000)
            return
        }
        #endif
        if found == nil {
            guard try await check() != nil else { throw UserError(Self.upToDate) }
        }
        guard let reply = found else { throw UserError(Self.upToDate) }
        found = nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            installing = continuation
            reply(.install)
        }
    }

    #if DEBUG
    /// The Debug UI tour: Sparkle never starts, and these stand in for its answers.
    private var tourMode = false

    func showForTour(available: AppUpdate?) {
        tourMode = true
        self.available = available
        downloaded = nil
    }
    #endif

    private func finishCheck(_ result: Result<AppUpdate?, Error>) {
        checking?.resume(with: result)
        checking = nil
    }

    private func failInstall(_ error: Error) {
        downloaded = nil
        installing?.resume(throwing: UserError("Couldn't install the update: \(error.localizedDescription)"))
        installing = nil
    }

    /// Appcast notes can be HTML; the card shows one plain line.
    nonisolated static func plainNotes(_ description: String?) -> String? {
        guard let description else { return nil }
        let text = description
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest,
              reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !appcastItem.isInformationOnlyUpdate else {
            reply(.dismiss)
            finishCheck(.success(nil))
            return
        }
        let update = AppUpdate(version: appcastItem.displayVersionString, currentVersion: Self.currentVersion,
                               notes: Self.plainNotes(appcastItem.itemDescription), date: appcastItem.dateString)
        found = reply
        available = update
        finishCheck(.success(update))
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        available = nil
        finishCheck(.success(nil))
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        if installing != nil {
            failInstall(error)
        } else {
            finishCheck(.failure(UserError("Couldn't check for updates: \(error.localizedDescription)")))
        }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        downloaded = (0, nil)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        downloaded = (downloaded?.bytes ?? 0, expectedContentLength > 0 ? expectedContentLength : nil)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        downloaded = ((downloaded?.bytes ?? 0) + length, downloaded?.total)
    }

    func showDownloadDidStartExtractingUpdate() {}

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        downloaded = nil
        installing?.resume()
        installing = nil
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {
        // A session ended without an answer the card is waiting on.
        finishCheck(.success(available))
        if installing != nil { failInstall(UserError("The update stopped.")) }
        if found == nil { available = nil }
    }
}
