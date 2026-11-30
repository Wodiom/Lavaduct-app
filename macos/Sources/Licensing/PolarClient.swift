import Foundation

/// The Polar values from Info.plist, filled in through project.yml. None of
/// them is a secret: the app only calls Polar's public customer-portal
/// endpoints. The same products are sold on every platform, so a key bought
/// for Viaduct or the Tauri app works here too. Empty values are left out.
enum PolarConfig {
    static let organizationId: String = string("PolarOrganizationID") ?? ""

    /// Where a customer frees an activation or finds their keys.
    static let portalURL: URL? = url("PolarPortalURL")

    /// The Polar benefit each tier is sold under, the way a key's tier is told.
    static let benefitIds: [(LicenseTier, String)] = LicenseTier.allCases.compactMap { tier in
        string("PolarBenefit\(infoPlistSuffix(tier))").map { (tier, $0) }
    }

    /// The tier's Polar checkout, or nil when this build has none.
    static func checkoutLink(_ tier: LicenseTier) -> URL? {
        url("PolarCheckout\(infoPlistSuffix(tier))")
    }

    private static func string(_ key: String) -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func url(_ key: String) -> URL? {
        string(key).flatMap(URL.init(string:))
    }

    /// The key suffixes are spelled out here, not taken from the tier's name,
    /// so renaming a tier can't lose its Polar values.
    private static func infoPlistSuffix(_ tier: LicenseTier) -> String {
        switch tier {
        case .firefox: return "Firefox"
        case .safari: return "Safari"
        case .mixed: return "Mixed"
        }
    }
}

struct PolarActivation: Equatable, Sendable {
    var activationId: String
    var benefitId: String
}

protocol PolarLicensing: Sendable {
    func activate(key: String, label: String) async throws -> PolarActivation
    /// Returns the key's benefit ID.
    func validate(key: String, activationId: String?) async throws -> String
    func deactivate(key: String, activationId: String) async throws
}

/// Polar's customer-portal license-key endpoints. They need no access token,
/// just the organization ID. No Polar-Version header either: Polar retires a
/// pinned version after about nine months and then answers 404 to everything.
/// Every error thrown is a `LicenseError`.
struct PolarClient: PolarLicensing {
    static let baseURL = URL(string: "https://api.polar.sh/v1/customer-portal/license-keys/")!

    let organizationId: String
    let baseURL: URL
    let session: URLSession

    init(organizationId: String, baseURL: URL = PolarClient.baseURL, session: URLSession = PolarClient.session) {
        self.organizationId = organizationId
        self.baseURL = baseURL
        self.session = session
    }

    static let live = PolarClient(organizationId: PolarConfig.organizationId)

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    func activate(key: String, label: String) async throws -> PolarActivation {
        let body = try await post("activate", [("key", key), ("label", label)], success: 200)
        return try Self.activation(body)
    }

    func validate(key: String, activationId: String?) async throws -> String {
        var fields = [("key", key)]
        if let activationId { fields.append(("activation_id", activationId)) }
        let body = try await post("validate", fields, success: 200)
        return try Self.benefitId(body)
    }

    func deactivate(key: String, activationId: String) async throws {
        _ = try await post("deactivate", [("key", key), ("activation_id", activationId)], success: 204)
    }

    private func post(_ endpoint: String, _ fields: [(String, String)], success: Int) async throws -> Data {
        // A build without an organization has nothing to ask.
        guard !organizationId.isEmpty else { throw LicenseError.unreachable }
        var body: [String: String] = [:]
        for (name, value) in fields { body[name] = value }
        body["organization_id"] = organizationId

        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/\(endpoint)") else { throw LicenseError.unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LicenseError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw LicenseError.unreachable }
        guard http.statusCode == success else { throw Self.error(status: http.statusCode, body: data) }
        return data
    }

    static func activation(_ body: Data) throws -> PolarActivation {
        guard let json = object(body),
              let id = json["id"] as? String,
              let key = json["license_key"] as? [String: Any],
              let benefit = key["benefit_id"] as? String
        else { throw LicenseError.unreachable }
        return PolarActivation(activationId: id, benefitId: benefit)
    }

    static func benefitId(_ body: Data) throws -> String {
        guard let benefit = object(body)?["benefit_id"] as? String else { throw LicenseError.unreachable }
        return benefit
    }

    /// Only Polar's own error bodies count as a no. Anything else (an outage,
    /// a proxy's HTML page, a request Polar couldn't parse) keeps the key.
    static func error(status: Int, body: Data) -> LicenseError {
        guard let json = object(body),
              let kind = json["error"] as? String,
              let detail = json["detail"] as? String
        else { return .unreachable }

        switch (status, kind) {
        case (403, "NotPermitted"):
            return detail.lowercased().contains("limit") ? .activationLimitReached(detail) : .rejected(detail)
        case (404, "ResourceNotFound"):
            // Polar's stock 404 detail, meaning there's no such key.
            return detail == "Not found" ? .unknownKey : .rejected(detail)
        default:
            return .unreachable
        }
    }

    private static func object(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}
