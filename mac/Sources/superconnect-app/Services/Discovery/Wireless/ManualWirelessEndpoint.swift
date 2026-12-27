import Darwin
import Foundation

/// Parses only the manual wireless field. Network.framework receives the unbracketed host,
/// including the interface scope for link-local IPv6. No name resolution or pairing occurs here.
struct ManualWirelessEndpoint: Encodable, Hashable {
    static let defaultPort: UInt16 = 8888

    let host: String
    let port: UInt16

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostEnd: String.Index
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            hostEnd = text.index(after: close)
        } else if let colon = text.firstIndex(of: ":"), colon == text.lastIndex(of: ":") {
            hostEnd = colon
        } else {
            // A bare IPv6 address can end in decimal digits. Only [IPv6]:port has a port.
            hostEnd = text.endIndex
        }

        let port: UInt16
        if hostEnd == text.endIndex {
            port = Self.defaultPort
        } else {
            let suffix = text[hostEnd...]
            let digits = suffix.dropFirst()
            guard suffix.first == ":", (1...5).contains(digits.utf8.count),
                  digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  let parsed = UInt16(digits) else { return nil }
            port = parsed
        }
        self.init(storedHost: String(text[..<hostEnd]), port: port)
    }

    /// The previous app stored typed brackets verbatim. Normalize those on read without
    /// guessing which part of an already split legacy entry might have been an IPv6 suffix.
    init?(storedHost: String, port: UInt16) {
        guard port > 0, !storedHost.isEmpty, !storedHost.utf8.contains(0) else { return nil }
        let host: String
        if storedHost.hasPrefix("[") {
            guard storedHost.hasSuffix("]") else { return nil }
            host = String(storedHost.dropFirst().dropLast())
            guard Self.isIPv6(host) else { return nil }
        } else {
            host = storedHost
            guard host.contains(":") ? Self.isIPv6(host) : Self.isIPv4OrHostname(host) else { return nil }
        }
        self.host = host
        self.port = port
    }

    var displayAddress: String {
        guard port != Self.defaultPort else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private static func isIPv6(_ host: String) -> Bool {
        let parts = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard let literal = parts.first, !literal.isEmpty else { return false }
        if parts.count == 2 {
            let scope = parts[1]
            guard !scope.isEmpty, scope.allSatisfy({
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".")
            }) else { return false }
        }
        var address = in6_addr()
        return String(literal).withCString { inet_pton(AF_INET6, $0, &address) == 1 }
    }

    private static func isIPv4OrHostname(_ host: String) -> Bool {
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            var address = in_addr()
            return host.withCString { inet_pton(AF_INET, $0, &address) == 1 }
        }
        let name = host.hasSuffix(".") ? host.dropLast() : host[...]
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}
