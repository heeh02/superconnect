import Foundation
import XCTest
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialLicenseHTTPTransportTests: XCTestCase {
    func testExactRoutesAuthorizeEveryRequestWithoutChangingAccountFreeBody() async throws {
        let endpoints = try MacCommercialLicenseServiceEndpoints(
            refreshURL: try XCTUnwrap(URL(
                string: "https://license.superconnect.test/v1/grants/refresh")))
        let authorizer = HTTPAuthorizer()
        let client = HTTPClient(responses: [
            try Self.response(url: endpoints.challengeURL, body: Data("challenge".utf8)),
            try Self.response(url: endpoints.enrollmentURL, body: Data("enrollment".utf8)),
            try Self.response(url: endpoints.refreshURL, body: Data("grant".utf8)),
        ])
        let transport = MacCommercialLicenseHTTPTransport(
            endpoints: endpoints,
            authorizer: authorizer,
            client: client
        )
        let challenge = Data(#"{"operation":"refresh","audience":"com.superconnect.mac"}"#.utf8)
        let proof = Data(
            #"{"challengeId":"id","publicKeySEC1Base64URL":"key","signatureDERBase64URL":"sig"}"#.utf8)

        let challengeResponse = try await transport.requestChallenge(challenge)
        let enrollmentResponse = try await transport.submitEnrollment(proof)
        let grantResponse = try await transport.submitRefresh(proof)
        XCTAssertEqual(challengeResponse, Data("challenge".utf8))
        XCTAssertEqual(enrollmentResponse, Data("enrollment".utf8))
        XCTAssertEqual(grantResponse, Data("grant".utf8))
        XCTAssertEqual(authorizer.calls, 3)
        XCTAssertEqual(client.requests.map(\.url), [
            endpoints.challengeURL, endpoints.enrollmentURL, endpoints.refreshURL,
        ])
        XCTAssertEqual(client.requests.map(\.httpMethod), ["POST", "POST", "POST"])
        XCTAssertEqual(client.requests.map(\.httpBody), [challenge, proof, proof])
        for request in client.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Test account-session")
        }
        let objects = try client.requests.map { request in
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
                as? [String: Any])
        }
        XCTAssertTrue(objects.allSatisfy { $0["account"] == nil && $0["subject"] == nil })
    }

    func testAuthorizationCannotMutateProtectedRequestFacts() async throws {
        let endpoints = try Self.endpoints()
        let transport = MacCommercialLicenseHTTPTransport(
            endpoints: endpoints,
            authorizer: HTTPAuthorizer(mutation: { request in
                var changed = request
                changed.httpBody = Data(#"{"account":"attacker"}"#.utf8)
                return changed
            }),
            client: HTTPClient(responses: [])
        )
        do {
            _ = try await transport.requestChallenge(Data("{}".utf8))
            XCTFail("account authorizer must not rewrite protected request facts")
        } catch {
            XCTAssertEqual(error as? MacCommercialLicenseHTTPError, .authenticationMutation)
        }
    }

    func testResponseStatusTypeRedirectAndSizeFailClosed() async throws {
        let endpoints = try Self.endpoints()
        let cases: [(HTTPURLResponse, Data, MacCommercialLicenseHTTPError)] = [
            (try Self.httpResponse(
                url: endpoints.challengeURL, status: 401, contentType: "application/json"),
             Data("{}".utf8), .status(401)),
            (try Self.httpResponse(
                url: endpoints.challengeURL, status: 200, contentType: "text/html"),
             Data("{}".utf8), .contentType),
            (try Self.httpResponse(
                url: XCTUnwrap(URL(string: "https://other.test/v1/device/challenge")),
                status: 200,
                contentType: "application/json"),
             Data("{}".utf8), .redirect),
            (try Self.httpResponse(
                url: endpoints.challengeURL, status: 200, contentType: "application/json"),
             Data(repeating: 0x41, count: 4_097), .responseSize),
        ]
        for (response, body, expected) in cases {
            let transport = MacCommercialLicenseHTTPTransport(
                endpoints: endpoints,
                authorizer: HTTPAuthorizer(),
                client: HTTPClient(responses: [(body, response)])
            )
            do {
                _ = try await transport.requestChallenge(Data("{}".utf8))
                XCTFail("malformed HTTP response must fail closed")
            } catch {
                XCTAssertEqual(error as? MacCommercialLicenseHTTPError, expected)
            }
        }
    }

    func testEndpointContractRejectsHTTPQueryFragmentAndWrongRefreshPath() throws {
        for value in [
            "http://license.superconnect.test/v1/grants/refresh",
            "https://license.superconnect.test/v1/grants/refresh?account=x",
            "https://license.superconnect.test/v1/grants/refresh#fragment",
            "https://license.superconnect.test/v1/grants/other",
        ] {
            XCTAssertThrowsError(try MacCommercialLicenseServiceEndpoints(
                refreshURL: XCTUnwrap(URL(string: value))))
        }
    }

    func testConfiguredLicenseDerivesExactServiceEndpointsAndRejectsQuery() throws {
        let valid = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"https://license.superconnect.test",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://license.superconnect.test/v1/grants/refresh",
          "verificationKeys":[{
            "kid":"test-key-1",
            "publicKeySEC1Base64URL":"BDrasV1mJWvxXNcWA1s_BBRE5RL-0d1k1Lp1WX0g42bxVG0skKg-uroBWVCZ5fP_u9M4THSU3mdZ_dXmXvrpzGc"
          }]
        }
        """
        let configuration = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(valid.utf8)
        )
        XCTAssertEqual(configuration.serviceEndpoints, try Self.endpoints())
        let invalid = valid.replacingOccurrences(
            of: "/v1/grants/refresh\"",
            with: "/v1/grants/refresh?account=x\""
        )
        XCTAssertThrowsError(try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(invalid.utf8)
        )) {
            XCTAssertEqual($0 as? MacCommercialConfigurationError, .malformed)
        }
    }

    func testSelectedProductionConfigIsVerifierOnlyAndRejectsLegacyRefresh() throws {
        let selected = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"PRODUCTION",
          "issuer":"https://commercial.geminihe.org",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://commercial.geminihe.org/v1/tenants/superconnect/grants/refresh",
          "verificationKeys":[{
            "kid":"commercial-superconnect-production-1",
            "publicKeySEC1Base64URL":"BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
          }]
        }
        """
        let configuration = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(selected.utf8)
        )
        XCTAssertNil(configuration.serviceEndpoints)
        XCTAssertNil(configuration.checkoutURL)

        let legacyProduction = selected.replacingOccurrences(
            of: "/v1/tenants/superconnect/grants/refresh",
            with: "/v1/grants/refresh"
        )
        XCTAssertThrowsError(try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(legacyProduction.utf8)
        )) {
            XCTAssertEqual($0 as? MacCommercialConfigurationError, .untrusted)
        }

        let stagingWithoutCheckout = selected.replacingOccurrences(
            of: "\"environment\":\"PRODUCTION\"",
            with: "\"environment\":\"STAGING\""
        ).replacingOccurrences(
            of: "/v1/tenants/superconnect/grants/refresh",
            with: "/v1/grants/refresh"
        )
        let stagingConfig = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(stagingWithoutCheckout.utf8)
        )
        XCTAssertNil(stagingConfig.checkoutURL)
    }

    private static func endpoints() throws -> MacCommercialLicenseServiceEndpoints {
        try MacCommercialLicenseServiceEndpoints(refreshURL: XCTUnwrap(URL(
            string: "https://license.superconnect.test/v1/grants/refresh")))
    }

    private static func response(url: URL, body: Data) throws -> (Data, HTTPURLResponse) {
        (body, try httpResponse(url: url, status: 200, contentType: "application/json"))
    }

    private static func httpResponse(
        url: URL,
        status: Int,
        contentType: String
    ) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": contentType]
        ))
    }
}

@MainActor
private final class HTTPAuthorizer: MacCommercialRequestAuthorizing {
    private let mutation: (URLRequest) -> URLRequest
    private(set) var calls = 0

    init(mutation: @escaping (URLRequest) -> URLRequest = { request in
        var authorized = request
        authorized.setValue("Test account-session", forHTTPHeaderField: "Authorization")
        return authorized
    }) {
        self.mutation = mutation
    }

    func authorize(_ request: URLRequest) async throws -> URLRequest {
        calls += 1
        return mutation(request)
    }
}

@MainActor
private final class HTTPClient: MacCommercialHTTPPerforming {
    private var responses: [(Data, HTTPURLResponse)]
    private(set) var requests = [URLRequest]()

    init(responses: [(Data, HTTPURLResponse)]) { self.responses = responses }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }
}
