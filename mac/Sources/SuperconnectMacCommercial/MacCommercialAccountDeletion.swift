import Foundation

public enum MacCommercialAccountDeletionError: Error, Equatable, Sendable {
    case invalidResponse
}

@MainActor
public protocol MacCommercialAccountDeleting: AnyObject {
    func deleteAccount(_ body: Data) async throws -> Data
}

public enum MacCommercialAccountDeletionWire {
    public static func encodeRequest() -> Data {
        Data(#"{"confirm":true}"#.utf8)
    }

    public static func validateResponse(_ data: Data) throws {
        guard data.isEmpty else {
            throw MacCommercialAccountDeletionError.invalidResponse
        }
    }
}
