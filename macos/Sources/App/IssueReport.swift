import Foundation

/// The versions a report carries.
struct ReportContext: Equatable {
    var appVersion: String
    var engineVersion: String?
    var firefoxVersion: String?
    var os: String
}

/// Prefilled GitHub issues: the form, its title and the fields Lavaduct
/// already knows. The report sheet opens one when the relay can't be reached.
enum IssueReport {
    static let repo = "https://github.com/Wodiom/Lavaduct-app/issues/new"

    /// A conversion that failed (Convert window → Report this issue).
    static func conversionFailure(name: String, summary: String?, context: ReportContext) -> URL {
        let header = [summary.map { "Lavaduct said: \($0)" },
                      "Lavaduct app \(context.appVersion) · lavaduct \(context.engineVersion ?? "?") · Firefox"]
            .compactMap { $0 }
            .joined(separator: "\n")
        return issueURL(template: "conversion-failure.yml", title: "Conversion failed: \(name)", fields: [
            "error": header,
            "extension": name,
            "os": "\(context.os), Firefox \(context.firefoxVersion ?? "?")",
        ])
    }

    /// An add-on that installed but doesn't work (the add-on sheet's Report a Problem).
    static func convertedButBroken(name: String, version: String?, context: ReportContext, description: String = "") -> URL {
        var fields = [
            "extension": version.map { "\(name) \($0)" } ?? name,
            "firefox-version": "Firefox \(context.firefoxVersion ?? "?"), \(context.os)",
            "steps": "1. Converted it with the Lavaduct app \(context.appVersion) (lavaduct \(context.engineVersion ?? "?"))\n2. Opened it in Firefox\n3. ",
        ]
        if !description.isEmpty { fields["actual"] = description }
        return issueURL(template: "converted-but-broken.yml", title: "\(name) doesn't work in Firefox", fields: fields)
    }

    /// Settings → Support → Report a Bug.
    static func bug(context: ReportContext, lastError: String?, description: String = "") -> URL {
        let happened = description.isEmpty ? "" : description + "\n"
        var body = "**What happened:**\n\(happened)\n**What I expected:**\n\n---\nLavaduct app \(context.appVersion) · lavaduct \(context.engineVersion ?? "?")\n\(context.os)"
        if let lastError { body += "\n**Last error:** \(lastError)" }
        return URL(string: "\(repo)?\(formEncode([("title", "Bug: "), ("body", body)]))")!
    }

    /// "macOS 15.2", the OS line every report carries.
    static var os: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    /// The template and title first, then the fields in name order.
    private static func issueURL(template: String, title: String, fields: [String: String]) -> URL {
        let pairs = [("template", template), ("title", title)] + fields.keys.sorted().map { ($0, fields[$0]!) }
        return URL(string: "\(repo)?\(formEncode(pairs))")!
    }

    /// application/x-www-form-urlencoded, as a browser's URLSearchParams writes
    /// it: spaces as "+", which GitHub reads back as spaces, and a literal "+"
    /// as %2B.
    static func formEncode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    private static func encode(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "*"), UInt8(ascii: "-"),
                 UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(UnicodeScalar(byte)))
            case UInt8(ascii: " "):
                out.append("+")
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}
