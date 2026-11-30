import Foundation
@preconcurrency import UserNotifications

extension Notification.Name {
    /// A free-plan warning went out. userInfo: "name" (String), "daysLeft"
    /// (Int). The window shows it as a banner.
    static let freePlanWarning = Notification.Name("com.wodiom.lavaduct.freePlanWarning")
}

/// macOS notifications through UNUserNotificationCenter, plus the in-app
/// warning the window listens for.
final class SystemFreePlanNotifier: FreePlanNotifier, @unchecked Sendable {
    /// Every notification this posts starts with this.
    static let identifierPrefix = "free-plan-"

    private let onChanged: @Sendable () -> Void

    /// `onChanged` runs when removal dates changed without anything being
    /// removed (a license kept them), so the add-on list can refresh.
    init(onChanged: @escaping @Sendable () -> Void = {}) {
        self.onChanged = onChanged
    }

    func warn(_ warning: Warning) {
        let post = {
            NotificationCenter.default.post(name: .freePlanWarning, object: nil,
                                            userInfo: ["name": warning.name, "daysLeft": warning.daysLeft])
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        notify(title: warning.title, body: Warning.body)
    }

    func removed(name: String) {
        notify(title: "Removed \(name)", body: "Upgrade to keep the ones you convert.")
    }

    func changed() {
        onChanged()
    }

    private func notify(title: String, body: String) {
        // Only an app bundle has a notification center; a bare test binary
        // would crash asking for one.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: Self.identifierPrefix + UUID().uuidString,
                                             content: content, trigger: nil))
        }
    }
}
