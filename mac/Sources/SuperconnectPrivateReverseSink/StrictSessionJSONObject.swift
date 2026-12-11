import Foundation

indirect enum StrictSessionJSONValue: Equatable {
    case object([String: StrictSessionJSONValue])
    case array([StrictSessionJSONValue])
    case string(String)
    /// The original JSON token is retained so UInt64 validation never passes through Double.
    case number(String)
    case bool(Bool)
    case null
}

struct StrictSessionJSONObjectParser {
    private let bytes: [UInt8]
    private var offset = 0
    private static let maximumDepth = 16

    init(data: Data) throws {
        guard String(data: data, encoding: .utf8) != nil else {
            throw MacPrivateSessionControlWireFailureReason.invalidUTF8
        }
        bytes = Array(data)
    }

    mutating func parse() throws -> [String: StrictSessionJSONValue] {
        skipWhitespace()
        let value = try parseValue(depth: 0)
        skipWhitespace()
        guard offset == bytes.count, case .object(let object) = value else {
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
        return object
    }

    private mutating func parseValue(depth: Int) throws -> StrictSessionJSONValue {
        guard depth <= Self.maximumDepth, let byte = peek() else {
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
        switch byte {
        case 0x7b: return .object(try parseObject(depth: depth + 1))
        case 0x5b: return .array(try parseArray(depth: depth + 1))
        case 0x22: return .string(try parseString())
        case 0x74: try takeLiteral("true"); return .bool(true)
        case 0x66: try takeLiteral("false"); return .bool(false)
        case 0x6e: try takeLiteral("null"); return .null
        case 0x2d, 0x30...0x39: return .number(try parseNumber())
        default: throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
    }

    private mutating func parseObject(
        depth: Int
    ) throws -> [String: StrictSessionJSONValue] {
        try take(0x7b)
        skipWhitespace()
        var result = [String: StrictSessionJSONValue]()
        if peek() == 0x7d { offset += 1; return result }
        while true {
            skipWhitespace()
            let key = try parseString()
            guard result[key] == nil else {
                throw MacPrivateSessionControlWireFailureReason.duplicateField
            }
            skipWhitespace(); try take(0x3a); skipWhitespace()
            result[key] = try parseValue(depth: depth)
            skipWhitespace()
            if peek() == 0x2c { offset += 1; continue }
            if peek() == 0x7d { offset += 1; return result }
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
    }

    private mutating func parseArray(depth: Int) throws -> [StrictSessionJSONValue] {
        try take(0x5b)
        skipWhitespace()
        var result = [StrictSessionJSONValue]()
        if peek() == 0x5d { offset += 1; return result }
        while true {
            result.append(try parseValue(depth: depth))
            skipWhitespace()
            if peek() == 0x2c { offset += 1; skipWhitespace(); continue }
            if peek() == 0x5d { offset += 1; return result }
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
    }

    private mutating func parseString() throws -> String {
        let start = offset
        try take(0x22)
        var escaped = false
        while let byte = peek() {
            offset += 1
            if escaped {
                escaped = false
                continue
            }
            if byte == 0x5c {
                escaped = true
                continue
            }
            if byte == 0x22 {
                let token = Data(bytes[start..<offset])
                guard let decoded = try? JSONSerialization.jsonObject(
                    with: token,
                    options: .fragmentsAllowed
                ) as? String else {
                    throw MacPrivateSessionControlWireFailureReason.invalidJSON
                }
                return decoded
            }
        }
        throw MacPrivateSessionControlWireFailureReason.invalidJSON
    }

    private mutating func parseNumber() throws -> String {
        let start = offset
        if peek() == 0x2d { offset += 1 }
        guard let first = peek() else {
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
        if first == 0x30 {
            offset += 1
            if let next = peek(), (0x30...0x39).contains(next) {
                throw MacPrivateSessionControlWireFailureReason.invalidJSON
            }
        } else {
            guard (0x31...0x39).contains(first) else {
                throw MacPrivateSessionControlWireFailureReason.invalidJSON
            }
            offset += 1
            takeDigits()
        }
        if peek() == 0x2e {
            offset += 1
            guard let digit = peek(), (0x30...0x39).contains(digit) else {
                throw MacPrivateSessionControlWireFailureReason.invalidJSON
            }
            takeDigits()
        }
        if peek() == 0x65 || peek() == 0x45 {
            offset += 1
            if peek() == 0x2b || peek() == 0x2d { offset += 1 }
            guard let digit = peek(), (0x30...0x39).contains(digit) else {
                throw MacPrivateSessionControlWireFailureReason.invalidJSON
            }
            takeDigits()
        }
        return String(decoding: bytes[start..<offset], as: UTF8.self)
    }

    private mutating func takeDigits() {
        while let byte = peek(), (0x30...0x39).contains(byte) { offset += 1 }
    }

    private mutating func takeLiteral(_ literal: StaticString) throws {
        for expected in String(describing: literal).utf8 { try take(expected) }
    }

    private mutating func take(_ expected: UInt8) throws {
        guard peek() == expected else {
            throw MacPrivateSessionControlWireFailureReason.invalidJSON
        }
        offset += 1
    }

    private func peek() -> UInt8? { offset < bytes.count ? bytes[offset] : nil }

    private mutating func skipWhitespace() {
        while let byte = peek(), byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d {
            offset += 1
        }
    }
}
