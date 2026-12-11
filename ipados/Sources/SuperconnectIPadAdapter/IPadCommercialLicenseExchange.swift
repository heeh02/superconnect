import CryptoKit
import Foundation

@MainActor
final class IPadCommercialLicenseExchange {
    private let runtime: IPadCommercialAccessRuntime
    private let transport: any IPadCommercialLicenseTransporting
    private let audience: String

    init(
        runtime: IPadCommercialAccessRuntime,
        transport: any IPadCommercialLicenseTransporting,
        audience: String
    ) {
        self.runtime = runtime
        self.transport = transport
        self.audience = audience
    }

    func enroll() async throws -> IPadCommercialEnrollmentReceipt {
        let proof = try await makeProof(operation: .enroll)
        let response = try await transport.submitEnrollment(
            IPadCommercialLicenseServiceWire.encodeProofRequest(proof)
        )
        let receipt = try IPadCommercialLicenseServiceWire.decodeEnrollment(response)
        let expected = Data(SHA256.hash(data: proof.publicKeySEC1))
        guard receipt.deviceThumbprintSHA256 == expected else {
            throw IPadCommercialLicenseWireError.deviceBinding
        }
        return receipt
    }

    func refresh(now: Date = Date()) async throws -> IPadCommercialVerifiedGrant {
        let proof = try await makeProof(operation: .refresh)
        var response = try await transport.submitRefresh(
            IPadCommercialLicenseServiceWire.encodeProofRequest(proof)
        )
        defer { response.resetBytes(in: 0..<response.count) }
        var grant = try IPadCommercialLicenseServiceWire.decodeGrant(response)
        defer { grant.token.resetBytes(in: 0..<grant.token.count) }
        return try runtime.acceptAuthenticatedServerGrant(
            token: grant.token,
            authenticatedServerTime: grant.authenticatedServerTime,
            now: now
        )
    }

    private func makeProof(
        operation: IPadCommercialLicenseOperation
    ) async throws -> IPadCommercialDeviceProofSubmission {
        let request = try IPadCommercialLicenseServiceWire.encodeChallengeRequest(
            operation: operation,
            audience: audience
        )
        let response = try await transport.requestChallenge(request)
        let challenge = try IPadCommercialLicenseServiceWire.decodeChallenge(
            response,
            expectedOperation: operation,
            expectedAudience: audience
        )
        return try runtime.makeDeviceProof(for: challenge)
    }
}
