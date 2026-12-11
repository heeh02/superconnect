import Foundation

@MainActor
final class IPadEmailAccountSession: IPadCommercialAccountSession {
    let appAccountToken: UUID
    let expiresAtUnixSeconds: UInt64
    private var token: Data

    init(
        response: IPadEmailAccountSessionResponse,
        appAccountToken: UUID,
        now: UInt64
    ) throws {
        guard !response.sessionToken.isEmpty,
              response.sessionToken.count <= 1_024,
              IPadEmailActivationWire.validSessionToken(response.sessionToken),
              response.expiresAtUnixSeconds > now,
              response.expiresAtUnixSeconds - now <= 900 else {
            throw IPadEmailActivationError.sessionExpired
        }
        self.appAccountToken = appAccountToken
        self.expiresAtUnixSeconds = response.expiresAtUnixSeconds
        token = response.sessionToken
    }

    func authorize(_ request: URLRequest) async throws -> URLRequest {
        guard !token.isEmpty,
              UInt64(Date().timeIntervalSince1970.rounded(.down)) < expiresAtUnixSeconds,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              let token = String(data: token, encoding: .utf8) else {
            throw IPadEmailActivationError.authenticationMutation
        }
        var authorized = request
        authorized.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return authorized
    }

    func clear() { Self.wipe(&token) }

    deinit { Self.wipe(&token) }

    private nonisolated static func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
        data.removeAll(keepingCapacity: false)
    }
}
