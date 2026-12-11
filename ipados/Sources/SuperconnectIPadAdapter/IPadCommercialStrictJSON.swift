import Foundation

enum IPadCommercialStrictJSON {
    static func exactObject(
        _ data: Data,
        maximumBytes: Int,
        keys: Set<String>
    ) -> [String: Any]? {
        guard !data.isEmpty, data.count <= maximumBytes,
              let occurrences = topLevelKeyOccurrences(data),
              Set(occurrences.keys) == keys,
              occurrences.values.allSatisfy({ $0 == 1 }),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == keys else { return nil }
        return object
    }

    private static func topLevelKeyOccurrences(_ data: Data) -> [String: Int]? {
        let bytes = [UInt8](data)
        var index = 0
        func skipWhitespace() {
            while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
        }
        func parseString() -> String? {
            guard index < bytes.count, bytes[index] == 34 else { return nil }
            index += 1
            let start = index
            while index < bytes.count {
                // Commercial contracts use canonical ASCII keys and strings. Reject escaped forms
                // so duplicate or visually equivalent keys cannot be hidden from this scanner.
                if bytes[index] == 92 { return nil }
                if bytes[index] == 34 {
                    let value = String(bytes: bytes[start..<index], encoding: .utf8)
                    index += 1
                    return value
                }
                guard bytes[index] >= 32 else { return nil }
                index += 1
            }
            return nil
        }
        func skipValue() -> Bool {
            skipWhitespace()
            guard index < bytes.count else { return false }
            if bytes[index] == 34 { return parseString() != nil }
            let start = index
            while index < bytes.count, bytes[index] != 44, bytes[index] != 125 {
                // Current contracts are intentionally flat. A nested object or array is not a
                // forward-compatible extension and must be rejected until the contract changes.
                guard bytes[index] != 123, bytes[index] != 91 else { return false }
                index += 1
            }
            return index > start
        }

        skipWhitespace()
        guard index < bytes.count, bytes[index] == 123 else { return nil }
        index += 1
        var occurrences = [String: Int]()
        while true {
            skipWhitespace()
            if index < bytes.count, bytes[index] == 125 { index += 1; break }
            guard let key = parseString() else { return nil }
            occurrences[key, default: 0] += 1
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 58 else { return nil }
            index += 1
            guard skipValue() else { return nil }
            skipWhitespace()
            guard index < bytes.count else { return nil }
            if bytes[index] == 44 { index += 1; continue }
            if bytes[index] == 125 { index += 1; break }
            return nil
        }
        skipWhitespace()
        return index == bytes.count ? occurrences : nil
    }
}
