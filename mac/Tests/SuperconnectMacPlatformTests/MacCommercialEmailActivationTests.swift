import Foundation
import XCTest
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialEmailActivationTests: XCTestCase {
    func testEmailCodeRequestAndSessionUseStrictDtos() throws {
        let request = try MacCommercialEmailServiceWire.encodeCodeRequest(
            email: "person@example.com"
        )
        XCTAssertEqual(
            String(decoding: request, as: UTF8.self),
            #"{"email":"person@example.com"}"#
        )

        let response = try MacCommercialEmailServiceWire.decodeCodeResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"em_request-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060}"#.utf8
        ))
        XCTAssertEqual(response.requestID, "em_request-1")

        let sessionRequest = try MacCommercialEmailServiceWire.encodeSessionRequest(
            requestID: response.requestID,
            code: "123456"
        )
        XCTAssertEqual(
            String(decoding: sessionRequest, as: UTF8.self),
            #"{"code":"123456","requestId":"em_request-1"}"#
        )

        let session = try MacCommercialEmailServiceWire.decodeSessionResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"opaque-session","expiresAtUnixSeconds":2000001500}"#.utf8
        ))
        XCTAssertEqual(session.sessionToken, "opaque-session")
    }

    func testEmailWireRejectsUnknownDuplicateAndMalformedCodeFields() throws {
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeCodeRequest(
            email: "not-an-email"
        ))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeSessionRequest(
            requestID: "em_request-1",
            code: "12345"
        ))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.decodeCodeResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"em_request-1","requestId":"em_request-2","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060}"#.utf8
        )))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.decodeSessionResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"opaque-session","expiresAtUnixSeconds":2000001500,"email":"leak"}"#.utf8
        )))
        let notVerified = try MacCommercialLicenseServiceWire.decodeStoreVerification(Data(
            #"{"contract":"SC-LICENSE-HTTP-v1","verified":false,"changed":false,"authenticatedServerTimeUnixSeconds":2000000000}"#.utf8
        ))
        XCTAssertFalse(notVerified.verified)
    }

    func testEmailWireRejectsInputsOutsideSharedServiceBounds() throws {
        let maximumEmail = String(repeating: "a", count: 64)
            + "@"
            + String(repeating: "b", count: 63)
            + "."
            + String(repeating: "c", count: 63)
            + "."
            + String(repeating: "d", count: 61)
        XCTAssertEqual(maximumEmail.utf8.count, 254)
        XCTAssertNoThrow(try MacCommercialEmailServiceWire.encodeCodeRequest(email: maximumEmail))

        let tooLongEmail = String(repeating: "a", count: 64)
            + "@"
            + String(repeating: "b", count: 63)
            + "."
            + String(repeating: "c", count: 63)
            + "."
            + String(repeating: "d", count: 62)
        XCTAssertEqual(tooLongEmail.utf8.count, 255)
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeCodeRequest(email: tooLongEmail))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeCodeRequest(email: "person@例子.公司"))

        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeSessionRequest(
            requestID: "request-1",
            code: "123456"
        ))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeSessionRequest(
            requestID: "em_" + String(repeating: "a", count: 62),
            code: "123456"
        ))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.encodeSessionRequest(
            requestID: "em_é",
            code: "123456"
        ))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.decodeCodeResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"request-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060}"#.utf8
        )))

        let tooLongToken = String(repeating: "t", count: 2_049)
        let tooLongTokenResponse = try JSONSerialization.data(withJSONObject: [
            "contract": "SC-EMAIL-ACTIVATION-v1",
            "sessionToken": tooLongToken,
            "expiresAtUnixSeconds": 2_000_001_500,
        ], options: [.sortedKeys])
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.decodeSessionResponse(Data(
            tooLongTokenResponse
        )))
        XCTAssertThrowsError(try MacCommercialEmailServiceWire.decodeSessionResponse(Data(
            #"{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"opaque-é","expiresAtUnixSeconds":2000001500}"#.utf8
        )))
    }

    @MainActor
    func testEmailTransportUsesUnauthenticatedStrictRoutesAndCheckoutUsesSession() async throws {
        let endpoints = try MacCommercialLicenseServiceEndpoints(
            refreshURL: URL(string: "https://license.example/v1/grants/refresh")!
        )
        XCTAssertEqual(endpoints.emailCodeURL.path, "/v1/account/email/code")
        XCTAssertEqual(endpoints.emailSessionURL.path, "/v1/account/email/session")
        XCTAssertEqual(endpoints.storeVerifyURL.path, "/v1/store/verify")

        let authorizer = RecordingRequestAuthorizer()
        let client = RecordingHTTPClient(responses: [
            (
                Data(#"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"em_request-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060}"#.utf8),
                response(url: endpoints.emailCodeURL, status: 202)
            ),
            (
                Data(#"{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"opaque-session","expiresAtUnixSeconds":2000001500}"#.utf8),
                response(url: endpoints.emailSessionURL, status: 200)
            ),
            (
                Data(#"{"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000}"#.utf8),
                response(url: endpoints.storeVerifyURL, status: 200)
            ),
        ])
        let transport = MacCommercialLicenseHTTPTransport(
            endpoints: endpoints,
            authorizer: authorizer,
            client: client
        )

        _ = try await transport.requestEmailCode(
            MacCommercialEmailServiceWire.encodeCodeRequest(email: "person@example.com")
        )
        _ = try await transport.createEmailSession(
            MacCommercialEmailServiceWire.encodeSessionRequest(requestID: "em_request-1", code: "123456")
        )
        _ = try await transport.submitStoreVerification(
            MacCommercialLicenseServiceWire.encodeStoreVerification(checkoutSessionID: "checkout-1")
        )

        XCTAssertEqual(authorizer.calls, 1, "email endpoints must not receive account auth")
        XCTAssertEqual(client.requests.map(\.url), [
            endpoints.emailCodeURL, endpoints.emailSessionURL, endpoints.storeVerifyURL,
        ])
        XCTAssertNil(client.requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(client.requests[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(client.requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
        let checkout = try XCTUnwrap(client.requests[2].httpBody)
        XCTAssertEqual(
            String(decoding: checkout, as: UTF8.self),
            #"{"checkoutSessionId":"checkout-1","storefront":"approved-direct-checkout"}"#
        )
    }

    func testCheckoutURLIsOptionalOnlyForStagingAndUnconfiguredConfigStaysLocked() throws {
        let staging = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"https://license.example",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://license.example/v1/grants/refresh",
          "checkoutUrl":"https://checkout.example/superconnect",
          "verificationKeys":[{"kid":"test","publicKeySEC1Base64URL":"BDrasV1mJWvxXNcWA1s_BBRE5RL-0d1k1Lp1WX0g42bxVG0skKg-uroBWVCZ5fP_u9M4THSU3mdZ_dXmXvrpzGc"}]
        }
        """
        let configured = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(staging.utf8)
        )
        XCTAssertEqual(configured.checkoutURL?.host, "checkout.example")

        let unconfigured = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"UNCONFIGURED",
          "issuer":null,
          "audience":"com.superconnect.mac",
          "refreshUrl":null,
          "checkoutUrl":null,
          "verificationKeys":[]
        }
        """
        let config = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data(unconfigured.utf8)
        )
        XCTAssertNil(config.checkoutURL)
        XCTAssertNil(config.serviceEndpoints)
    }

    func testAccountSessionAuthorizerAddsOnlyOpaqueBearerAndClearsOnExpiry() async throws {
        let store = MemoryAccountSessionStore()
        let authorizer = MacCommercialAccountSessionAuthorizer(
            store: store,
            now: { Date(timeIntervalSince1970: 2_000_000_000) }
        )
        try authorizer.accept(MacCommercialEmailSessionResponse(
            sessionToken: "opaque-session",
            expiresAtUnixSeconds: 2_000_000_100
        ))

        var request = URLRequest(url: URL(string: "https://license.example/v1/grants/refresh")!)
        request.httpMethod = "POST"
        let authorized = try await authorizer.authorize(request)
        XCTAssertEqual(authorized.value(forHTTPHeaderField: "Authorization"), "Bearer opaque-session")
        XCTAssertNil(authorized.value(forHTTPHeaderField: "X-Email"))

        XCTAssertThrowsError(try authorizer.accept(MacCommercialEmailSessionResponse(
            sessionToken: String(repeating: "t", count: 2_049),
            expiresAtUnixSeconds: 2_000_000_100
        )))

        let expired = MacCommercialAccountSessionAuthorizer(
            store: store,
            now: { Date(timeIntervalSince1970: 2_000_000_101) }
        )
        do {
            _ = try await expired.authorize(request)
            XCTFail("expired account session must fail closed")
        } catch {
            XCTAssertEqual(error as? MacCommercialAccountSessionError, .expired)
        }
        XCTAssertNil(store.session)
    }

    private final class MemoryAccountSessionStore: MacCommercialAccountSessionStoring {
        var session: MacCommercialEmailSessionResponse?

        func load() -> MacCommercialEmailSessionResponse? { session }
        func store(_ session: MacCommercialEmailSessionResponse) throws { self.session = session }
        func remove() throws { session = nil }
    }
}

@MainActor
private final class RecordingRequestAuthorizer: MacCommercialRequestAuthorizing {
    private(set) var calls = 0

    func authorize(_ request: URLRequest) async throws -> URLRequest {
        calls += 1
        var authorized = request
        authorized.setValue("Bearer test-session", forHTTPHeaderField: "Authorization")
        return authorized
    }
}

@MainActor
private final class RecordingHTTPClient: MacCommercialHTTPPerforming {
    private var responses: [(Data, HTTPURLResponse)]
    private(set) var requests = [URLRequest]()

    init(responses: [(Data, HTTPURLResponse)]) { self.responses = responses }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return responses.removeFirst()
    }
}

private func response(url: URL, status: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
    )!
}
