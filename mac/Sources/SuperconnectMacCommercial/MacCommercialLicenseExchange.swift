import CryptoKit
import Foundation
import SuperconnectBaselineEntitlement

@MainActor
public protocol MacCommercialLicenseTransporting: AnyObject {
    /// The transport authenticates the account outside this body before forwarding it.
    func requestChallenge(_ body: Data) async throws -> Data
    func submitEnrollment(_ body: Data) async throws -> Data
    func submitRefresh(_ body: Data) async throws -> Data
}

@MainActor
public final class MacCommercialLicenseExchange {
    private let runtime: MacCommercialAccessRuntime
    private let transport: any MacCommercialLicenseTransporting
    private let audience: String

    public init(
        runtime: MacCommercialAccessRuntime,
        transport: any MacCommercialLicenseTransporting,
        audience: String
    ) {
        self.runtime = runtime
        self.transport = transport
        self.audience = audience
    }

    public func enroll() async throws -> MacCommercialEnrollmentReceipt {
        let proof = try await makeProof(operation: .enroll)
        let response = try await transport.submitEnrollment(
            MacCommercialLicenseServiceWire.encodeProofRequest(proof))
        let receipt = try MacCommercialLicenseServiceWire.decodeEnrollment(response)
        let expectedThumbprint = Data(SHA256.hash(data: proof.publicKeySEC1))
        guard receipt.deviceThumbprintSHA256 == expectedThumbprint else {
            throw MacCommercialLicenseServiceWireError.deviceBinding
        }
        return receipt
    }

    @discardableResult
    public func refresh(now: Date = Date()) async throws -> VerifiedCommercialGrant {
        let proof = try await makeProof(operation: .refresh)
        let response = try await transport.submitRefresh(
            MacCommercialLicenseServiceWire.encodeProofRequest(proof))
        let grant = try MacCommercialLicenseServiceWire.decodeGrant(response)
        return try runtime.acceptAuthenticatedServerGrant(
            token: grant.token,
            authenticatedServerTime: grant.authenticatedServerTime,
            now: now
        )
    }

    public func clearLocalGrant() throws {
        try runtime.revokeLocalGrant()
    }

    private func makeProof(
        operation: MacCommercialLicenseOperation
    ) async throws -> MacCommercialDeviceProofSubmission {
        let request = try MacCommercialLicenseServiceWire.encodeChallengeRequest(
            operation: operation,
            audience: audience
        )
        let response = try await transport.requestChallenge(request)
        let challenge = try MacCommercialLicenseServiceWire.decodeChallenge(
            response,
            expectedOperation: operation,
            expectedAudience: audience
        )
        return try runtime.makeDeviceProof(for: challenge)
    }
}
