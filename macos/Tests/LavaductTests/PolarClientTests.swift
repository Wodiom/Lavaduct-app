@testable import Lavaduct
import XCTest

/// Answers every request on its session from `handler`, and keeps the
/// requests with their JSON bodies.
final class PolarStub: URLProtocol {
    struct Seen {
        let path: String
        let contentType: String?
        let body: [String: String]
    }

    private static let lock = NSLock()
    private static var _handler: ((Seen) -> (Int, Data))?
    private static var _seen: [Seen] = []

    static func answer(_ handler: @escaping (Seen) -> (Int, Data)) {
        lock.lock()
        _handler = handler
        _seen = []
        lock.unlock()
    }

    static var seen: [Seen] {
        lock.lock()
        defer { lock.unlock() }
        return _seen
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PolarStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
        let seen = Seen(path: request.url?.path ?? "", contentType: request.value(forHTTPHeaderField: "Content-Type"),
                        body: body)
        Self.lock.lock()
        Self._seen.append(seen)
        let handler = Self._handler
        Self.lock.unlock()
        let (status, reply) = handler?(seen) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class PolarClientTests: XCTestCase {
    private let base = URL(string: "https://polar.test/v1/license-keys/")!

    private func client(organization: String = "org-1") -> PolarClient {
        PolarClient(organizationId: organization, baseURL: base, session: PolarStub.session())
    }

    private func data(_ s: String) -> Data { Data(s.utf8) }

    private func thrown(_ body: () async throws -> Void) async -> LicenseError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? LicenseError
        }
    }

    func testActivationReadsItsIdAndTheKeysBenefit() throws {
        let body = data(#"{"id":"act-1","license_key_id":"lk-1","label":"Mac","meta":{},"created_at":"2026-11-03T00:00:00Z","modified_at":null,"license_key":{"id":"lk-1","benefit_id":"b-sa","key":"K","status":"granted"}}"#)
        XCTAssertEqual(try PolarClient.activation(body), PolarActivation(activationId: "act-1", benefitId: "b-sa"))
    }

    func testValidationReadsTheBenefit() throws {
        let body = data(#"{"id":"lk-1","benefit_id":"b-ff","key":"K","status":"granted","activation":{"id":"act-1"}}"#)
        XCTAssertEqual(try PolarClient.benefitId(body), "b-ff")
    }

    func testActivationLimitIsItsOwnError() {
        XCTAssertEqual(
            PolarClient.error(status: 403, body: data(#"{"error":"NotPermitted","detail":"License key activation limit already reached"}"#)),
            .activationLimitReached("License key activation limit already reached"))
    }

    func testRevokedAndUnknownKeys() {
        XCTAssertEqual(PolarClient.error(status: 403, body: data(#"{"error":"NotPermitted","detail":"License key has expired."}"#)),
                       .rejected("License key has expired."))
        XCTAssertEqual(
            PolarClient.error(status: 404, body: data(#"{"error":"ResourceNotFound","detail":"License key is no longer active."}"#)),
            .rejected("License key is no longer active."))
        XCTAssertEqual(PolarClient.error(status: 404, body: data(#"{"error":"ResourceNotFound","detail":"Not found"}"#)),
                       .unknownKey)
    }

    func testAnythingUnexpectedKeepsTheKey() {
        XCTAssertEqual(PolarClient.error(status: 404, body: data("<html>Not Found</html>")), .unreachable)
        XCTAssertEqual(PolarClient.error(status: 503, body: Data()), .unreachable)
        XCTAssertEqual(
            PolarClient.error(status: 422, body: data(#"{"detail":[{"loc":["body","organization_id"],"msg":"invalid","type":"uuid_parsing"}]}"#)),
            .unreachable)
        XCTAssertThrowsError(try PolarClient.benefitId(data(#"{"benefit":"b-ff"}"#))) {
            XCTAssertEqual($0 as? LicenseError, .unreachable)
        }
    }

    func testWhichForbiddenAnswersMeanNo() {
        let cases: [(String, LicenseError)] = [
            (#"{"error":"NotPermitted","detail":"Activation Limit reached"}"#, .activationLimitReached("Activation Limit reached")),
            (#"{"error":"Forbidden","detail":"You are not allowed to do this."}"#, .unreachable),
            (#"{"detail":"Not authenticated"}"#, .unreachable),
        ]
        for (body, expected) in cases {
            XCTAssertEqual(PolarClient.error(status: 403, body: data(body)), expected, body)
        }
    }

    func testActivatePostsTheKeyLabelAndOrganization() async throws {
        PolarStub.answer { _ in (200, Data(#"{"id":"act-1","license_key":{"benefit_id":"b-ff"}}"#.utf8)) }
        let activation = try await client().activate(key: "K", label: "Desk")
        XCTAssertEqual(activation, PolarActivation(activationId: "act-1", benefitId: "b-ff"))
        let seen = try XCTUnwrap(PolarStub.seen.first)
        XCTAssertEqual(seen.path, "/v1/license-keys/activate")
        XCTAssertEqual(seen.contentType, "application/json")
        XCTAssertEqual(seen.body, ["key": "K", "label": "Desk", "organization_id": "org-1"])
    }

    func testValidateSendsTheActivationWhenThereIsOne() async throws {
        PolarStub.answer { seen in
            seen.body["activation_id"] == nil ? (200, Data(#"{"benefit_id":"b-ff"}"#.utf8))
                                              : (200, Data(#"{"benefit_id":"b-mx"}"#.utf8))
        }
        let withActivation = try await client().validate(key: "K", activationId: "act-1")
        XCTAssertEqual(withActivation, "b-mx")
        let without = try await client().validate(key: "K", activationId: nil)
        XCTAssertEqual(without, "b-ff")
        XCTAssertEqual(PolarStub.seen.map(\.body), [
            ["key": "K", "activation_id": "act-1", "organization_id": "org-1"],
            ["key": "K", "organization_id": "org-1"],
        ])
        XCTAssertEqual(PolarStub.seen.map(\.path), ["/v1/license-keys/validate", "/v1/license-keys/validate"])
    }

    func testDeactivateExpectsNoContent() async throws {
        PolarStub.answer { _ in (204, Data()) }
        try await client().deactivate(key: "K", activationId: "act-1")
        XCTAssertEqual(PolarStub.seen.first?.body, ["key": "K", "activation_id": "act-1", "organization_id": "org-1"])
        XCTAssertEqual(PolarStub.seen.first?.path, "/v1/license-keys/deactivate")
    }

    func testPolarErrorsComeThroughMapped() async {
        PolarStub.answer { seen in
            seen.path.hasSuffix("activate")
                ? (403, Data(#"{"error":"NotPermitted","detail":"License key activation limit already reached"}"#.utf8))
                : (502, Data("<html>Bad Gateway</html>".utf8))
        }
        let c = client()
        let activateError = await thrown { _ = try await c.activate(key: "K", label: "Desk") }
        XCTAssertEqual(activateError, .activationLimitReached("License key activation limit already reached"))
        let validateError = await thrown { _ = try await c.validate(key: "K", activationId: nil) }
        XCTAssertEqual(validateError, .unreachable)
    }

    func testNoServerMeansUnreachable() async {
        let c = PolarClient(organizationId: "org-1", baseURL: URL(string: "http://127.0.0.1:9")!)
        let error = await thrown { _ = try await c.validate(key: "K", activationId: nil) }
        XCTAssertEqual(error, .unreachable)
    }

    func testABuildWithoutAnOrganizationAsksNobody() async {
        PolarStub.answer { _ in (200, Data()) }
        let c = client(organization: "")
        let error = await thrown { _ = try await c.validate(key: "K", activationId: nil) }
        XCTAssertEqual(error, .unreachable)
        XCTAssertTrue(PolarStub.seen.isEmpty)
    }
}
