import CoreVideo
import Foundation

/// Explicit, single-use configuration for a physical optical-evidence run. Ordinary product
/// sessions pass `nil`; no entitlement, store state or protocol capability can turn this on.
public struct OpticalWatermarkSessionConfiguration: Equatable, Sendable {
    public static let contract = "superconnect.frame-watermark.v1"

    public let sessionIDHashHex: String
    public let generation: UInt64
    let sessionIDHash: Data

    public init(sessionIDHashHex: String, generation: UInt64) throws {
        guard sessionIDHashHex.utf8.count == 64,
              sessionIDHashHex.utf8.allSatisfy({
                  (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                      || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
              }),
              let bytes = Self.decodeCanonicalHex(sessionIDHashHex),
              bytes.count == 32 else {
            throw OpticalWatermarkError.invalidSessionIDHash
        }
        guard generation > 0 else {
            throw OpticalWatermarkError.invalidEvidenceGeneration
        }
        self.sessionIDHashHex = sessionIDHashHex
        self.generation = generation
        self.sessionIDHash = bytes
    }

    private static func decodeCanonicalHex(_ value: String) -> Data? {
        var output = Data(capacity: value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            output.append(byte)
            index = next
        }
        return output
    }
}

/// The exact machine-readable content burned into one source frame.
public struct OpticalWatermarkPayload: Equatable, Sendable {
    public let contract: String
    public let sessionIDHashHex: String
    public let generation: UInt64
    public let sourceFrameID: UInt32
    public let senderMonotonicUs: UInt64
    let sessionIDHash: Data

    init(
        sessionIDHash: Data,
        generation: UInt64,
        sourceFrameID: UInt32,
        senderMonotonicUs: UInt64
    ) {
        self.contract = OpticalWatermarkSessionConfiguration.contract
        self.sessionIDHash = sessionIDHash
        self.sessionIDHashHex = sessionIDHash.map { String(format: "%02x", $0) }.joined()
        self.generation = generation
        self.sourceFrameID = sourceFrameID
        self.senderMonotonicUs = senderMonotonicUs
    }
}

public enum OpticalWatermarkApplication: Equatable {
    case disabled
    case applied(CVPixelBuffer, OpticalWatermarkPayload)

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.disabled, .disabled): return true
        case let (.applied(leftBuffer, leftPayload), .applied(rightBuffer, rightPayload)):
            return leftBuffer === rightBuffer && leftPayload == rightPayload
        default: return false
        }
    }

    public var pixelBuffer: CVPixelBuffer? {
        guard case .applied(let buffer, _) = self else { return nil }
        return buffer
    }
}

public enum OpticalWatermarkError: Error, Equatable, CustomStringConvertible {
    case invalidSessionIDHash
    case invalidEvidenceGeneration
    case configurationAlreadyConsumed
    case inactive
    case ownerGenerationMismatch(expected: UInt64, actual: UInt64)
    case syntheticFrameUnsupported
    case sourceFrameIDOutOfRange(UInt64)
    case sourceFrameIDNotIncreasing(previous: UInt32, current: UInt32)
    case invalidSenderMonotonicTime(UInt64)
    case senderMonotonicTimeNotIncreasing(previous: UInt64, current: UInt64)
    case unsupportedPixelFormat(OSType)
    case unsupportedPixelLayout
    case frameTooSmall(width: Int, height: Int)
    case pixelBufferLockFailed(CVReturn)

    public var description: String {
        switch self {
        case .invalidSessionIDHash:
            return "sessionIdSha256 must be exactly 64 lowercase hexadecimal characters"
        case .invalidEvidenceGeneration:
            return "evidence generation must be nonzero"
        case .configurationAlreadyConsumed:
            return "optical evidence session configuration is single-use"
        case .inactive:
            return "optical evidence watermark stage is inactive"
        case .ownerGenerationMismatch(let expected, let actual):
            return "stale owner generation (expected \(expected), got \(actual))"
        case .syntheticFrameUnsupported:
            return "synthetic frame cannot reuse an optical watermark source identity"
        case .sourceFrameIDOutOfRange(let value):
            return "source frame id is outside optical evidence u32 range: \(value)"
        case .sourceFrameIDNotIncreasing(let previous, let current):
            return "source frame id did not increase (previous \(previous), current \(current))"
        case .invalidSenderMonotonicTime(let value):
            return "sender monotonic time must be nonzero: \(value)"
        case .senderMonotonicTimeNotIncreasing(let previous, let current):
            return "sender monotonic time did not increase (previous \(previous), current \(current))"
        case .unsupportedPixelFormat(let format):
            return "unsupported pixel format \(Self.fourCC(format)); evidence watermark requires 420f"
        case .unsupportedPixelLayout:
            return "unsupported non-writable or non-NV12 pixel layout"
        case .frameTooSmall(let width, let height):
            return "frame \(width)x\(height) is too small for the optical grid"
        case .pixelBufferLockFailed(let status):
            return "pixel buffer write lock failed (\(status))"
        }
    }

    private static func fourCC(_ value: OSType) -> String {
        let bytes: [UInt8] = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        let printable = bytes.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "?" }
        return "'" + String(printable) + "'"
    }
}
