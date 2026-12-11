import Foundation

/// The only value that a direct-checkout browser return may carry into the Mac app.
///
/// The callback is an untrusted provider reference. It never contains account, price, offer,
/// payment or grant facts; the licensing service remains the authority for all of those facts.
public struct MacCommercialCheckoutCallback: Equatable, Sendable {
    public let transactionID: String

    public init(transactionID: String) throws {
        guard Self.isValidTransactionID(transactionID) else {
            throw MacCommercialCheckoutCallbackError.transactionID
        }
        self.transactionID = transactionID
    }

    public init(url: URL) throws {
        guard url.absoluteString.utf8.count <= Self.maximumURLBytes else {
            throw MacCommercialCheckoutCallbackError.url
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MacCommercialCheckoutCallbackError.url
        }
        guard components.scheme == Self.scheme else {
            throw MacCommercialCheckoutCallbackError.scheme
        }
        guard components.host == Self.host,
              components.port == nil,
              components.user == nil,
              components.password == nil else {
            throw MacCommercialCheckoutCallbackError.host
        }
        guard components.path.isEmpty, components.fragment == nil else {
            throw MacCommercialCheckoutCallbackError.url
        }
        guard let queryItems = components.queryItems,
              queryItems.count == 1,
              let item = queryItems.first,
              item.name == Self.queryName,
              let value = item.value else {
            throw MacCommercialCheckoutCallbackError.query
        }
        try self.init(transactionID: value)
    }

    public static let scheme = "superconnect"
    public static let host = "checkout"
    public static let queryName = "transactionId"

    private static let maximumURLBytes = 512
    private static let maximumTransactionIDBytes = 64

    private static func isValidTransactionID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard value.hasPrefix("txn_"),
              bytes.count > "txn_".utf8.count,
              bytes.count <= maximumTransactionIDBytes else {
            return false
        }
        return bytes.dropFirst("txn_".utf8.count).allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39)
                || ($0 >= 0x61 && $0 <= 0x7A)
        }
    }
}

public enum MacCommercialCheckoutCallbackError: Error, Equatable, Sendable {
    case url
    case scheme
    case host
    case query
    case transactionID
}
