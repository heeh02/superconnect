import Foundation
import Security

public protocol MacCommercialAccountSessionStoring: AnyObject {
    func load() -> MacCommercialEmailSessionResponse?
    func store(_ session: MacCommercialEmailSessionResponse) throws
    func remove() throws
}

public enum MacCommercialAccountSessionError: Error, Equatable {
    case invalid
    case expired
    case unavailable
}

@MainActor
public final class MacCommercialAccountSessionAuthorizer: MacCommercialRequestAuthorizing {
    private let store: any MacCommercialAccountSessionStoring
    private let now: () -> Date
    private var session: MacCommercialEmailSessionResponse?

    public init(
        store: any MacCommercialAccountSessionStoring = MacCommercialAccountSessionKeychainStore(),
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.now = now
        if let loaded = store.load() {
            if MacCommercialEmailServiceWire.isValidSessionToken(loaded.sessionToken) {
                session = loaded
            } else {
                session = nil
                try? store.remove()
            }
        } else {
            session = nil
        }
    }

    public var isAuthenticated: Bool {
        guard let session else { return false }
        return MacCommercialEmailServiceWire.isValidSessionToken(session.sessionToken)
            && Date(timeIntervalSince1970: TimeInterval(session.expiresAtUnixSeconds)) > now()
    }

    public func accept(_ response: MacCommercialEmailSessionResponse) throws {
        guard MacCommercialEmailServiceWire.isValidSessionToken(response.sessionToken),
              response.expiresAtUnixSeconds > UInt64(max(0, now().timeIntervalSince1970.rounded(.down))) else {
            throw MacCommercialAccountSessionError.invalid
        }
        do {
            try store.store(response)
        } catch {
            throw MacCommercialAccountSessionError.unavailable
        }
        session = response
    }

    public func clear() {
        session = nil
        try? store.remove()
    }

    public func clearForDeletion() throws {
        try store.remove()
        session = nil
    }

    public func authorize(_ request: URLRequest) async throws -> URLRequest {
        guard let session else { throw MacCommercialAccountSessionError.invalid }
        guard MacCommercialEmailServiceWire.isValidSessionToken(session.sessionToken) else {
            clear()
            throw MacCommercialAccountSessionError.invalid
        }
        guard Date(timeIntervalSince1970: TimeInterval(session.expiresAtUnixSeconds)) > now() else {
            clear()
            throw MacCommercialAccountSessionError.expired
        }
        var authorized = request
        authorized.setValue("Bearer \(session.sessionToken)", forHTTPHeaderField: "Authorization")
        return authorized
    }
}

public final class MacCommercialAccountSessionKeychainStore: MacCommercialAccountSessionStoring {
    private let service = "com.superconnect.commercial.account-session.v1"
    private let account = "com.superconnect.mac"

    public init() {}

    public func load() -> MacCommercialEmailSessionResponse? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let object = try? JSONDecoder().decode(
                  MacCommercialEmailSessionResponse.self,
                  from: data
              ) else { return nil }
        return object
    }

    public func store(_ session: MacCommercialEmailSessionResponse) throws {
        let data = try JSONEncoder().encode(session)
        var query = baseQuery()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data
        let status = SecItemCopyMatching(baseQuery() as CFDictionary, nil) == errSecSuccess
            ? SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            : SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw MacCommercialAccountSessionError.unavailable }
    }

    public func remove() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MacCommercialAccountSessionError.unavailable
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
