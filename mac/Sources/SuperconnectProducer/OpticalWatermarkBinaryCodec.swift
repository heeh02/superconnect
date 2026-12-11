import Foundation

/// Fixed 64-byte payload used by the deterministic optical grid. The trailing CRC32 makes an
/// apparently readable but corrupted camera/codec result fail closed instead of becoming evidence.
enum OpticalWatermarkBinaryCodec {
    static let encodedByteCount = 64
    private static let magic: [UInt8] = [0x53, 0x43, 0x57, 0x4d] // SCWM
    private static let version: UInt8 = 1
    private static let bodyLength: UInt16 = 52

    static func encode(_ payload: OpticalWatermarkPayload) -> [UInt8] {
        precondition(payload.sessionIDHash.count == 32)
        var bytes = [UInt8]()
        bytes.reserveCapacity(encodedByteCount)
        bytes.append(contentsOf: magic)
        bytes.append(version)
        bytes.append(0) // flags, reserved
        append(bodyLength, to: &bytes)
        bytes.append(contentsOf: payload.sessionIDHash)
        append(payload.generation, to: &bytes)
        append(payload.sourceFrameID, to: &bytes)
        append(payload.senderMonotonicUs, to: &bytes)
        precondition(bytes.count == 60)
        append(crc32(bytes), to: &bytes)
        precondition(bytes.count == encodedByteCount)
        return bytes
    }

    static func decode(_ bytes: [UInt8]) -> OpticalWatermarkPayload? {
        guard bytes.count == encodedByteCount,
              Array(bytes[0..<4]) == magic,
              bytes[4] == version,
              bytes[5] == 0,
              readUInt16(bytes, at: 6) == bodyLength,
              readUInt32(bytes, at: 60) == crc32(Array(bytes[0..<60])) else {
            return nil
        }
        let sessionHash = Data(bytes[8..<40])
        let generation = readUInt64(bytes, at: 40)
        let sourceFrameID = readUInt32(bytes, at: 48)
        let senderMonotonicUs = readUInt64(bytes, at: 52)
        guard generation > 0, sourceFrameID > 0, senderMonotonicUs > 0 else { return nil }
        return OpticalWatermarkPayload(
            sessionIDHash: sessionHash,
            generation: generation,
            sourceFrameID: sourceFrameID,
            senderMonotonicUs: senderMonotonicUs
        )
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout [UInt8]) {
        for shift in stride(from: T.bitWidth - 8, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> T(shift)))
        }
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        bytes[offset..<(offset + 2)].reduce(0) { ($0 << 8) | UInt16($1) }
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        bytes[offset..<(offset + 8)].reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc = UInt32.max
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb8_8320)
            }
        }
        return ~crc
    }
}
