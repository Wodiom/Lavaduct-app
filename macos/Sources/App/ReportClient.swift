import Foundation

enum ReportError: LocalizedError, Equatable {
    /// No answer, or one we can't read: offer the GitHub link instead.
    case unreachable
    /// The relay said no and said why (bad input, rate limit, switched off).
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: return "Couldn't send the report."
        case let .rejected(message): return message
        }
    }
}

/// Sends a report to the Wodiom report relay at report.wodiom.com, which files
/// it in a private repo and keeps the email to itself. Source:
/// wodiom-report-relay; change the payload in both places together.
struct ReportClient {
    static let endpoint: URL = {
        #if DEBUG
        // Points a Debug build at `npx wrangler dev` in wodiom-report-relay.
        if let local = ProcessInfo.processInfo.environment["LAVADUCT_REPORT_URL"].flatMap(URL.init(string:)) {
            return local
        }
        #endif
        return URL(string: "https://report.wodiom.com/")!
    }()

    var endpoint = Self.endpoint
    var session: URLSession = .shared

    func send(_ payload: ProblemReport.Payload) async throws {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        request.timeoutInterval = 30

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ReportError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw ReportError.unreachable }
        try Self.outcome(status: http.statusCode, body: data)
    }

    /// 2xx with an issue number is a filed report. A 4xx or 503 with a message
    /// is the relay turning it away; anything else (502, a proxy's HTML page)
    /// counts as unreachable so the user still gets the GitHub link.
    static func outcome(status: Int, body: Data) throws {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if (200..<300).contains(status), json?["number"] is Int { return }
        if (400..<500).contains(status) || status == 503, let message = json?["error"] as? String, !message.isEmpty {
            throw ReportError.rejected(message)
        }
        throw ReportError.unreachable
    }

    static func isPlausibleEmail(_ email: String) -> Bool {
        email.utf16.count <= ProblemReport.maxEmail
            && email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }
}
