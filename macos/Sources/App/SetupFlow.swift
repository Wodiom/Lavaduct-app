import Foundation

/// First-launch setup, Viaduct's Firefox path: Firefox itself, read access to
/// Firefox's profiles, the store button and a license, then a welcome screen.
/// Full Disk Access is the one step it never lets past. If macOS takes the
/// access away later, setup comes back open on that step until it's granted.
@MainActor
final class SetupFlow: ObservableObject {
    enum Step: Int, CaseIterable, Identifiable {
        case firefox, diskAccess, firefoxStoreButton, license
        var id: Int { rawValue }
    }

    static let steps = Step.allCases

    @Published private(set) var isActive = false
    @Published private(set) var step: Step = .firefox
    /// Past the last step: the welcome screen that closes setup.
    @Published private(set) var showingWelcome = false
    /// True from `start()` until the first checks land. Then setup opens the
    /// first step that still needs something, so a Mac that's already ready
    /// goes straight to the welcome screen.
    @Published private(set) var preparing = false
    /// Back only for Full Disk Access: it closes once that's granted.
    @Published private(set) var returning = false

    /// The store button, as the last check found it. Nil until it lands.
    @Published private(set) var button: ButtonStatus?
    @Published private(set) var installingButton = false
    @Published private(set) var buttonError: String?
    /// "Open Full Disk Access" was clicked and access still hasn't come.
    @Published private(set) var openedDiskAccess = false

    /// Strong, though the model owns setup: both live as long as the app,
    /// and a check still out must find the model there.
    private let model: AppModel
    private var checks = 0

    init(model: AppModel) {
        self.model = model
    }

    // MARK: - Showing it

    /// Fresh installs only: nothing converted and no free conversion spent.
    /// Anyone else is marked done the first time this runs, so an update
    /// never drops an existing user into setup.
    func startIfFreshInstall() {
        guard !model.backend.setupDone else { return }
        Task {
            let installed = (try? await model.backend.installed()) ?? []
            let license = model.license
            guard installed.isEmpty, license.tier == nil, license.freeLeft >= license.freeQuota else {
                model.backend.setupDone = true
                return
            }
            start()
        }
    }

    func start() {
        step = Self.steps[0]
        showingWelcome = false
        returning = false
        openedDiskAccess = false
        preparing = true
        isActive = true
        refresh()
    }

    /// macOS keeps Firefox's profiles from Lavaduct again: setup comes back
    /// on that step, unless it's already up and will get there itself.
    func diskAccessMissing() {
        guard !isActive else { return }
        step = .diskAccess
        showingWelcome = false
        returning = true
        openedDiskAccess = false
        preparing = false
        isActive = true
        refresh()
    }

    func finish() {
        model.backend.setupDone = true
        isActive = false
        returning = false
    }

    // MARK: - Steps

    /// Opens a step's row. Any row can be picked, done or not, which is how
    /// the user goes back to one.
    func select(_ step: Step) {
        guard step != self.step else { return }
        self.step = step
        refresh()
    }

    /// The next step that still needs something, or the welcome screen.
    /// Nothing gets past Full Disk Access while it's missing.
    func next() {
        guard let i = Self.steps.firstIndex(of: step) else { return }
        if returning, isDone(.diskAccess) {
            finish()
        } else if !returning, let later = Self.steps[(i + 1)...].first(where: { !isDone($0) }) {
            step = later
            refresh()
        } else if !isDone(.diskAccess) {
            step = .diskAccess
            refresh()
        } else {
            showingWelcome = true
        }
    }

    /// The step on screen just finished. Move on after a beat, so the green
    /// check registers before its row closes.
    func stepCompleted() {
        let finished = step
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard isActive, !showingWelcome, step == finished, isDone(finished) else { return }
            next()
        }
    }

    // MARK: - Checks

    /// Checks Firefox, Full Disk Access and the store button again, so every
    /// row of the checklist is right from the start. Called on entering a
    /// step and whenever the app comes back to the front, since every fix
    /// happens in another app.
    func refresh() {
        checks += 1
        let check = checks
        Task {
            // Each step keeps its last answer until the new one lands, so going
            // back to a done row doesn't flash a spinner or reopen it.
            await model.loadSetup()
            let status = try? await model.buttonStatus()
            guard check == checks else { return }
            if let status { button = status }
            if preparing {
                preparing = false
                if let first = Self.steps.first(where: { !isDone($0) }) {
                    step = first
                } else {
                    showingWelcome = true
                }
            }
        }
    }

    func openDiskAccess() {
        openedDiskAccess = true
    }

    func installButton() {
        installingButton = true
        buttonError = nil
        Task {
            do {
                button = try await model.installButton()
            } catch {
                buttonError = errorText(of: error)
            }
            installingButton = false
        }
    }

    /// Whether a step needs nothing more from the user.
    func isDone(_ step: Step) -> Bool {
        switch step {
        case .firefox:            return model.setup.map { !$0.installs.isEmpty } ?? false
        case .diskAccess:         return model.needsDiskAccess == false
        case .firefoxStoreButton: return button?.state == .on
        case .license:            return model.license.firefoxUnlimited
        }
    }

    /// Only the open step shows a spinner, and only before its first answer.
    var checking: Bool {
        switch step {
        case .firefox:            return model.setup == nil
        case .diskAccess:         return model.needsDiskAccess == nil
        case .firefoxStoreButton: return button == nil
        case .license:            return false
        }
    }

    #if DEBUG
    /// The tour's way in: a step open, or the welcome screen, with the checks
    /// already landed.
    func showForTour(_ step: Step?, returning: Bool = false) {
        self.step = step ?? .license
        showingWelcome = step == nil
        self.returning = returning
        openedDiskAccess = false
        buttonError = nil
        installingButton = false
        preparing = false
        isActive = true
        refresh()
    }

    func endForTour() {
        isActive = false
        returning = false
        showingWelcome = false
    }
    #endif
}
