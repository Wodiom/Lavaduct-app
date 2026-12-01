import XCTest
@testable import Lavaduct

/// The report the sheet sends to report.wodiom.com, and how the relay's answer reads.
final class ProblemReportTests: XCTestCase {
    private let context = ReportContext(appVersion: "0.1.0", engineVersion: "0.1.6", firefoxVersion: "146.0.1", os: "macOS 15.2")
    private let home = "/Users/sam"

    private func failure(source: ConvertSource? = ConvertSource(value: "/Users/sam/Downloads/Dark Reader.crx",
                                                                 name: "Dark Reader", fromStore: false),
                         summary: String? = "The conversion stopped partway.",
                         log: [String] = []) -> ProblemReport {
        .conversionFailure(source: source, summary: summary, log: log, context: context, home: home)
    }

    // MARK: Payload

    func test_failurePayloadCarriesTheProductVersionsSectionsAndScrubbedLog() throws {
        let log = ["$ lavaduct /Users/sam/Downloads/Dark Reader.crx --profile /Users/sam/Library/Firefox/x.default",
                   "✗ background.js is not in the package"]
        let payload = failure(log: log).payload(description: "  ", email: " sam@example.com ")
        XCTAssertEqual(payload.product, "lavaduct")
        XCTAssertEqual(payload.productVersion, "0.1.0")
        XCTAssertEqual(payload.macos, "macOS 15.2")
        XCTAssertEqual(payload.kind, .conversionFailure)
        XCTAssertEqual(payload.title, "Conversion failed: Dark Reader")
        XCTAssertEqual(payload.description, "")
        XCTAssertEqual(payload.email, "sam@example.com")
        XCTAssertEqual(payload.sections, [
            .init(heading: "Extension", text: "Dark Reader"),
            .init(heading: "What Lavaduct said", text: "The conversion stopped partway."),
            .init(heading: "Firefox", text: "146.0.1"),
            .init(heading: "Engine", text: "lavaduct 0.1.6"),
        ])
        XCTAssertEqual(payload.log, ["$ lavaduct ~/Downloads/Dark Reader.crx --profile ~/Library/Firefox/x.default",
                                     "✗ background.js is not in the package"])
    }

    func test_storeFailureNamesTheListingAndMissingVersionsSaySo() {
        let bare = ReportContext(appVersion: "0.1.0", engineVersion: nil, firefoxVersion: nil, os: "macOS 15.2")
        let store = ConvertSource(value: "https://chromewebstore.google.com/detail/x/abc", name: "X", fromStore: true)
        let report = ProblemReport.conversionFailure(source: store, summary: nil, log: [], context: bare, home: home)
        XCTAssertEqual(report.sections, [
            .init(heading: "Extension", text: "X\nhttps://chromewebstore.google.com/detail/x/abc"),
            .init(heading: "Firefox", text: "Not found"),
            .init(heading: "Engine", text: "lavaduct not installed"),
        ])
    }

    func test_brokenAddonNamesItsVersionAndIdWithoutTheProfilePath() {
        let addon = InstalledAddon(id: "abc@lavaduct", name: "Dark Reader", version: "4.9.99",
                                   profilePath: "/Users/sam/Library/Application Support/Firefox/Profiles/x.default",
                                   lastLoad: nil, removesAt: nil, icon: nil)
        let payload = ProblemReport.convertedButBroken(addon: addon, context: context)
            .payload(description: "The popup is blank.", email: "")
        XCTAssertEqual(payload.kind, .convertedButBroken)
        XCTAssertEqual(payload.title, "Dark Reader doesn't work in Firefox")
        XCTAssertEqual(payload.description, "The popup is blank.")
        XCTAssertEqual(payload.sections.first, .init(heading: "Extension", text: "Dark Reader 4.9.99\nabc@lavaduct"))
        XCTAssertFalse(payload.sections.contains { $0.text.contains("Profiles") })
        XCTAssertEqual(payload.log, [])
    }

    func test_generalReportTakesItsTitleFromTheFirstLine() {
        let report = ProblemReport.general(context: context, lastError: "Firefox blocked it", log: [], home: home)
        XCTAssertEqual(report.payload(description: "\n  Settings won't open \nmore", email: "").title, "Settings won't open")
        XCTAssertEqual(report.payload(description: String(repeating: "a", count: 120), email: "").title.count, 80)
        XCTAssertEqual(report.sections.last, .init(heading: "Firefox agent's last error", text: "Firefox blocked it"))
        XCTAssertTrue(report.needsDescription)
        XCTAssertFalse(failure().needsDescription)
    }

    func test_payloadEncodesTheRelaysFieldNames() throws {
        let data = try JSONEncoder().encode(failure(log: ["x"]).payload(description: "", email: ""))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["product", "productVersion", "macos", "kind", "title", "description",
                                        "email", "sections", "log"])
        XCTAssertEqual(json["kind"] as? String, "conversion-failure")
        let section = try XCTUnwrap((json["sections"] as? [[String: Any]])?.first)
        XCTAssertEqual(section["heading"] as? String, "Extension")
        XCTAssertEqual(section["code"] as? Bool, false)
    }

    func test_everythingIsCutToTheRelaysLimits() {
        let long = String(repeating: "é", count: 6_000)
        let lines = (0..<2_500).map { "line \($0) " + String(repeating: "x", count: 1_200) }
        let report = ProblemReport(kind: .general, context: context, title: long,
                                   sections: (0..<12).map { _ in .init(heading: long, text: long) }, log: lines,
                                   home: home) { _ in URL(string: "https://example.com")! }
        let payload = report.payload(description: long, email: "")
        XCTAssertEqual(payload.title.utf16.count, 200)
        XCTAssertEqual(payload.description.utf16.count, 5_000)
        XCTAssertEqual(payload.sections.count, 10)
        XCTAssertEqual(payload.sections[0].heading.utf16.count, 80)
        XCTAssertEqual(payload.sections[0].text.utf16.count, 4_000)
        XCTAssertEqual(payload.log.count, 2_000)
        XCTAssertTrue(payload.log[0].hasPrefix("line 500 "), "keeps the newest lines")
        XCTAssertEqual(payload.log[0].utf16.count, 1_000)
    }

    func test_clipNeverSplitsACharacter() {
        XCTAssertEqual(ProblemReport.clip("ab👍", 3), "ab")
        XCTAssertEqual(ProblemReport.clip("ab👍", 4), "ab👍")
    }

    func test_previewShowsTheVersionsSectionsAndLog() {
        let preview = failure(log: ["✗ boom"]).preview
        XCTAssertTrue(preview.hasPrefix("Lavaduct 0.1.0 · macOS 15.2\n\nExtension\nDark Reader"))
        XCTAssertTrue(preview.contains("Firefox\n146.0.1"))
        XCTAssertTrue(preview.hasSuffix("Log\n✗ boom"))
    }

    // MARK: Scrubbing

    func test_scrubTurnsTheHomeFolderIntoATilde() {
        XCTAssertEqual(ProblemReport.scrub("open /Users/sam/Downloads/a.crx", home: home), "open ~/Downloads/a.crx")
        XCTAssertEqual(ProblemReport.scrub("cd /Users/sam", home: home), "cd ~")
        XCTAssertEqual(ProblemReport.scrub("\"/Users/sam\": denied", home: home), "\"~\": denied")
    }

    func test_scrubHidesOtherAccountsButNotSharedOrALongerName() {
        XCTAssertEqual(ProblemReport.scrub("/Users/samantha/x", home: home), "/Users/<user>/x")
        XCTAssertEqual(ProblemReport.scrub("/Users/Shared/x", home: home), "/Users/Shared/x")
        XCTAssertEqual(ProblemReport.scrub("no paths here", home: home), "no paths here")
    }

    func test_summaryAndTitleAreScrubbedToo() {
        let report = failure(summary: "Couldn't read /Users/sam/Library/Firefox")
        XCTAssertEqual(report.sections[1].text, "Couldn't read ~/Library/Firefox")
    }

    // MARK: Fallback

    func test_fallbackOpensThePrefilledIssueWithWhatTheUserWrote() throws {
        let bug = ProblemReport.general(context: context, lastError: nil, log: [], home: home).fallback("It froze")
        XCTAssertTrue(bug.absoluteString.hasPrefix(IssueReport.repo))
        let body = try XCTUnwrap(URLComponents(url: bug, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value)
        XCTAssertTrue(body.replacingOccurrences(of: "+", with: " ").hasPrefix("**What happened:**\nIt froze\n"))
        XCTAssertTrue(failure().fallback("").query!.contains("template=conversion-failure.yml"))
    }

    // MARK: The relay's answer

    private func outcome(_ status: Int, _ body: String) -> Result<Void, ReportError> {
        do {
            try ReportClient.outcome(status: status, body: Data(body.utf8))
            return .success(())
        } catch let error as ReportError {
            return .failure(error)
        } catch {
            XCTFail("unexpected \(error)")
            return .failure(.unreachable)
        }
    }

    func test_aFiledReportIsSent() {
        XCTAssertNoThrow(try ReportClient.outcome(status: 201, body: Data(#"{"number":123}"#.utf8)))
    }

    func test_theRelaysMessageComesBackOnARefusal() {
        for status in [400, 413, 429, 503] {
            guard case .failure(.rejected("Too many reports. Try again in a minute.")) =
                outcome(status, #"{"error":"Too many reports. Try again in a minute."}"#) else {
                return XCTFail("\(status) should carry the message")
            }
        }
    }

    func test_anythingElseIsUnreachable() {
        let cases: [(Int, String)] = [
            (502, #"{"error":"Couldn't reach GitHub."}"#),
            (500, #"{"error":"boom"}"#),
            (201, #"{"url":"https://github.com"}"#),
            (200, "<html>proxy</html>"),
            (429, "<html>slow down</html>"),
            (400, #"{"error":""}"#),
        ]
        for (status, body) in cases {
            guard case .failure(.unreachable) = outcome(status, body) else {
                return XCTFail("\(status) \(body) should be unreachable")
            }
        }
    }

    func test_emailCheckMatchesTheRelays() {
        XCTAssertTrue(ReportClient.isPlausibleEmail("sam@example.com"))
        XCTAssertFalse(ReportClient.isPlausibleEmail("sam@example"))
        XCTAssertFalse(ReportClient.isPlausibleEmail("sam @example.com"))
        XCTAssertFalse(ReportClient.isPlausibleEmail(String(repeating: "a", count: 250) + "@b.co"))
    }

    func test_sendPostsTheJSONToTheEndpoint() async throws {
        ReportStub.reply = (201, Data(#"{"number":7}"#.utf8))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReportStub.self]
        let client = ReportClient(endpoint: URL(string: "https://report.test/")!, session: URLSession(configuration: config))
        try await client.send(failure().payload(description: "", email: ""))

        let request = try XCTUnwrap(ReportStub.lastRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://report.test/")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: ReportStub.lastBody) as? [String: Any])
        XCTAssertEqual(json["product"] as? String, "lavaduct")
        XCTAssertEqual(json["title"] as? String, "Conversion failed: Dark Reader")
    }

    func test_noAnswerIsUnreachable() async {
        ReportStub.reply = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReportStub.self]
        let client = ReportClient(endpoint: URL(string: "https://report.test/")!, session: URLSession(configuration: config))
        do {
            try await client.send(failure().payload(description: "", email: ""))
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? ReportError, .unreachable)
        }
    }

    func test_theLiveEndpointIsTheWodiomRelay() {
        if ProcessInfo.processInfo.environment["LAVADUCT_REPORT_URL"] == nil {
            XCTAssertEqual(ReportClient.endpoint.absoluteString, "https://report.wodiom.com/")
        }
    }
}

/// Answers the report request with `reply`, or fails it like a dropped connection.
private final class ReportStub: URLProtocol {
    static var reply: (Int, Data)?
    static var lastRequest: URLRequest?
    static var lastBody = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        Self.lastBody = body
        guard let (status, data) = Self.reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
