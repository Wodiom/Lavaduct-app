import Foundation

/// A problem report as the report sheet sends it: what Lavaduct already knows
/// about the problem, plus whatever the user writes. The Wodiom report relay
/// files it in a private repo; the user only sees GitHub when the relay can't
/// be reached.
struct ProblemReport: Identifiable {
    enum Kind: String, Encodable {
        case conversionFailure = "conversion-failure"
        case convertedButBroken = "converted-but-broken"
        case general
    }

    struct Section: Equatable, Encodable {
        let heading: String
        let text: String
        var code = false
    }

    /// What goes over the wire; the relay's report.js reads the same fields.
    struct Payload: Equatable, Encodable {
        var product = "lavaduct"
        let productVersion: String
        let macos: String
        let kind: Kind
        let title: String
        let description: String
        let email: String
        let sections: [Section]
        let log: [String]
    }

    let id = UUID()
    let kind: Kind
    let context: ReportContext
    /// nil for a general report, whose title is the first line the user writes.
    let title: String?
    let sections: [Section]
    let log: [String]
    /// The prefilled GitHub issue, for when the relay can't be reached. Takes
    /// what the user wrote.
    let fallback: (String) -> URL

    // The relay's limits, counted the way its JavaScript counts. Anything past
    // them is cut here rather than turned away there.
    static let maxTitle = 200
    static let maxDescription = 5_000
    static let maxVersion = 64
    static let maxSections = 10
    static let maxHeading = 80
    static let maxSectionText = 4_000
    static let maxLogLines = 2_000
    static let maxLogLine = 1_000
    static let maxEmail = 254

    init(kind: Kind, context: ReportContext, title: String?, sections: [Section], log: [String] = [],
         home: String = NSHomeDirectory(), fallback: @escaping (String) -> URL) {
        self.kind = kind
        self.context = context
        self.title = title.map { Self.clip(Self.scrub($0, home: home), Self.maxTitle) }
        self.sections = sections.prefix(Self.maxSections).map {
            Section(heading: Self.clip($0.heading, Self.maxHeading),
                    text: Self.clip(Self.scrub($0.text, home: home), Self.maxSectionText), code: $0.code)
        }
        // The newest lines carry the failure.
        self.log = log.suffix(Self.maxLogLines).map { Self.clip(Self.scrub($0, home: home), Self.maxLogLine) }
        self.fallback = fallback
    }

    // MARK: The three reports

    /// A conversion that failed (Convert window → Report this issue).
    static func conversionFailure(source: ConvertSource?, summary: String?, log: [String], context: ReportContext,
                                  home: String = NSHomeDirectory()) -> ProblemReport {
        let name = source?.name ?? "Extension"
        // A store link names the extension; a file's path would name the user.
        let extensionText = source.map { $0.fromStore ? "\($0.name)\n\($0.value)" : $0.name } ?? name
        var sections = [Section(heading: "Extension", text: extensionText)]
        if let summary { sections.append(Section(heading: "What Lavaduct said", text: summary)) }
        sections += versionSections(context)
        return ProblemReport(kind: .conversionFailure, context: context, title: "Conversion failed: \(name)",
                             sections: sections, log: log, home: home) { _ in
            IssueReport.conversionFailure(name: name, summary: summary, context: context)
        }
    }

    /// An add-on that installed but doesn't work (the add-on sheet's Report a Problem).
    static func convertedButBroken(addon: InstalledAddon, context: ReportContext) -> ProblemReport {
        let name = addon.name, version = addon.version
        let sections = [Section(heading: "Extension", text: "\(name) \(version)\n\(addon.id)")] + versionSections(context)
        return ProblemReport(kind: .convertedButBroken, context: context, title: "\(name) doesn't work in Firefox",
                             sections: sections) { description in
            IssueReport.convertedButBroken(name: name, version: version, context: context, description: description)
        }
    }

    /// Settings → Support → Report a Bug.
    static func general(context: ReportContext, lastError: String?, log: [String],
                        home: String = NSHomeDirectory()) -> ProblemReport {
        var sections = versionSections(context)
        if let lastError { sections.append(Section(heading: "Firefox agent's last error", text: lastError)) }
        return ProblemReport(kind: .general, context: context, title: nil, sections: sections, log: log,
                             home: home) { description in
            IssueReport.bug(context: context, lastError: lastError, description: description)
        }
    }

    private static func versionSections(_ context: ReportContext) -> [Section] {
        [Section(heading: "Firefox", text: context.firefoxVersion ?? "Not found"),
         Section(heading: "Engine", text: "lavaduct \(context.engineVersion ?? "not installed")")]
    }

    // MARK: Sending

    /// A user-written description is needed except on a failed conversion,
    /// where the log says it.
    var needsDescription: Bool { kind != .conversionFailure }

    func payload(description: String, email: String) -> Payload {
        let description = Self.clip(description.trimmingCharacters(in: .whitespacesAndNewlines), Self.maxDescription)
        return Payload(productVersion: Self.clip(context.appVersion, Self.maxVersion),
                       macos: Self.clip(context.os, Self.maxVersion),
                       kind: kind, title: title(describing: description), description: description,
                       email: email.trimmingCharacters(in: .whitespaces), sections: sections, log: log)
    }

    func title(describing description: String) -> String {
        if let title { return title }
        let firstLine = description.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Problem report" : String(trimmed.prefix(80))
    }

    /// What gets sent besides the user's words, as the sheet's preview shows it.
    var preview: String {
        var parts = ["Lavaduct \(context.appVersion) · \(context.os)"]
        parts += sections.map { "\($0.heading)\n\($0.text)" }
        if !log.isEmpty { parts.append("Log\n" + log.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Text

    /// At most `limit` UTF-16 units, the way the relay's JavaScript counts,
    /// without splitting a character.
    static func clip(_ text: String, _ limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var count = 0
        var end = text.startIndex
        for index in text.indices {
            count += text[index].utf16.count
            if count > limit { break }
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    /// The engine logs full paths, and the home folder carries the user's
    /// name: it becomes `~`, and any other account's folder `/Users/<user>`.
    static func scrub(_ text: String, home: String = NSHomeDirectory()) -> String {
        var out = text
        if home.count > 1 {
            // Only the whole folder: /Users/bob leaves /Users/bobby alone.
            out = out.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: home) + #"(?![^/\s"':,)\]])"#,
                                           with: "~", options: .regularExpression)
        }
        return out.replacingOccurrences(of: #"/Users/(?!Shared/)[^/\s"':,)\]]+"#, with: "/Users/<user>",
                                        options: .regularExpression)
    }
}
