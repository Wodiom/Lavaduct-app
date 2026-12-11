import AppKit
import Security

/// Who sent the lavaduct:// link the app is handling. Any web page or local
/// process can open one, so only links from LavaductHelper (the Add to Firefox
/// button's native host) run straight away; everything else asks first.
enum LinkSender {
    static let helperIdentifier = "com.wodiom.lavaduct.helper"

    /// True when the Apple event being handled came from LavaductHelper,
    /// signed by the same team as this app. Call it while that event is being
    /// handled; the helper waits for `NativeMessaging.linkReceived` so it's
    /// still running.
    static func currentEventIsFromHelper() -> Bool {
        guard let requirement = helperRequirement,
              let token = NSAppleEventManager.shared().currentAppleEvent?
                  .attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data
        else { return false }
        return process(auditToken: token, meets: requirement)
    }

    /// Tells the helper the app has checked it and it can exit.
    static func acknowledge(_ url: URL) {
        DistributedNotificationCenter.default().postNotificationName(
            NativeMessaging.linkReceived, object: url.absoluteString, userInfo: nil, deliverImmediately: true)
    }

    /// Nil when this app has no team (an ad hoc local build): then no sender
    /// passes and every link asks.
    private static let helperRequirement: SecRequirement? =
        ownTeamIdentifier().flatMap { requirement(identifier: helperIdentifier, team: $0) }

    /// Code with this identifier, signed through Apple by this team.
    static func requirement(identifier: String, team: String) -> SecRequirement? {
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(identifier)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    /// False when the process has exited, which is why the helper waits.
    static func process(auditToken: Data, meets requirement: SecRequirement) -> Bool {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: auditToken] as CFDictionary,
                                             [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
