import XCTest
@testable import Lavaduct

/// The prefilled GitHub issues (the Tauri app's copy.test.ts report cases).
final class IssueReportTests: XCTestCase {
    private let context = ReportContext(appVersion: "0.1.0", engineVersion: "0.1.6", firefoxVersion: "146.0", os: "macOS 15.2")

    /// The query fields in order, decoded the way GitHub reads them.
    private func fields(_ url: URL) -> [(String, String)] {
        let query = url.query ?? ""
        return query.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map {
                String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            }
            return (parts[0], parts.count > 1 ? parts[1] : "")
        }
    }

    private func field(_ url: URL, _ name: String) -> String? {
        fields(url).first { $0.0 == name }?.1
    }

    func test_failureFormCarriesWhatLavaductSaidAndTheVersions() {
        let url = IssueReport.conversionFailure(name: "C++ Helper", summary: "Boom", context: context)
        XCTAssertEqual(url.absoluteString.components(separatedBy: "?")[0], "https://github.com/Wodiom/Lavaduct-app/issues/new")
        XCTAssertEqual(field(url, "title"), "Conversion failed: C++ Helper")
        XCTAssertEqual(field(url, "error"), "Lavaduct said: Boom\nLavaduct app 0.1.0 · lavaduct 0.1.6 · Firefox")
        XCTAssertEqual(field(url, "extension"), "C++ Helper")
        XCTAssertEqual(field(url, "os"), "macOS 15.2, Firefox 146.0")
    }

    func test_failureWithoutSummaryOrVersionsSaysSo() {
        let bare = ReportContext(appVersion: "0.1.0", engineVersion: nil, firefoxVersion: nil, os: "macOS 15.2")
        let url = IssueReport.conversionFailure(name: "Dark Reader", summary: nil, context: bare)
        XCTAssertEqual(field(url, "error"), "Lavaduct app 0.1.0 · lavaduct ? · Firefox")
        XCTAssertEqual(field(url, "os"), "macOS 15.2, Firefox ?")
    }

    /// GitHub silently drops a query field that matches no id in the form.
    func test_eachFormGetsItsTemplateTitleAndOnlyItsFieldsInNameOrder() {
        let failure = IssueReport.conversionFailure(name: "Dark Reader", summary: "Boom", context: context)
        XCTAssertEqual(fields(failure).map(\.0), ["template", "title", "error", "extension", "os"])
        XCTAssertEqual(field(failure, "template"), "conversion-failure.yml")

        let broken = IssueReport.convertedButBroken(name: "Dark Reader", version: "4.9.99", context: context)
        XCTAssertEqual(fields(broken).map(\.0), ["template", "title", "extension", "firefox-version", "steps"])
        XCTAssertEqual(field(broken, "template"), "converted-but-broken.yml")
    }

    func test_brokenFormNamesTheAddonFirefoxAndTheSteps() {
        let url = IssueReport.convertedButBroken(name: "Dark Reader", version: "4.9.99", context: context)
        XCTAssertEqual(field(url, "title"), "Dark Reader doesn't work in Firefox")
        XCTAssertEqual(field(url, "extension"), "Dark Reader 4.9.99")
        XCTAssertEqual(field(url, "firefox-version"), "Firefox 146.0, macOS 15.2")
        XCTAssertEqual(field(url, "steps"), "1. Converted it with the Lavaduct app 0.1.0 (lavaduct 0.1.6)\n2. Opened it in Firefox\n3. ")
        XCTAssertEqual(field(IssueReport.convertedButBroken(name: "X", version: nil, context: context), "extension"), "X")
    }

    func test_bugReportHasTheVersionsAndTheLastError() {
        let url = IssueReport.bug(context: context, lastError: "Firefox blocked it")
        XCTAssertEqual(fields(url).map(\.0), ["title", "body"])
        XCTAssertEqual(field(url, "title"), "Bug: ")
        XCTAssertEqual(field(url, "body"),
                       "**What happened:**\n\n**What I expected:**\n\n---\nLavaduct app 0.1.0 · lavaduct 0.1.6\nmacOS 15.2\n**Last error:** Firefox blocked it")
        XCTAssertFalse(field(IssueReport.bug(context: context, lastError: nil), "body")!.contains("Last error"))
    }

    func test_formEncodingWritesSpacesAsPlusAndAPlusAsPercent() {
        XCTAssertEqual(IssueReport.formEncode([("title", "C++ a b"), ("x", "é*-._~/")]),
                       "title=C%2B%2B+a+b&x=%C3%A9*-._%7E%2F")
    }

    func test_reportsSayMacOSAndItsVersion() {
        XCTAssertTrue(IssueReport.os.hasPrefix("macOS "))
        XCTAssertTrue(IssueReport.os.dropFirst(6).first?.isNumber == true)
    }

    func test_appcastNotesBecomeOnePlainLine() {
        XCTAssertEqual(Updater.plainNotes("<ul>\n<li>Faster</li>\n<li>Fixes</li></ul>"), "Faster Fixes")
        XCTAssertNil(Updater.plainNotes("  <p></p> "))
        XCTAssertNil(Updater.plainNotes(nil))
    }
}
