import Foundation
import SuperconnectCoreFFI

/// The post-ready heartbeat is still the canonical Rust Session CONTROL wire.  The private
/// receiver owns only the routing edge here: JSON is used to identify a malformed heartbeat
/// candidate, while the Rust FFI codec remains authoritative for the actual wire value.
enum MacPrivateReceiverHeartbeatControl {
    enum Classification: Equatable {
        case notHeartbeat
        case ping(sequence: UInt64, t0: UInt64?)
        case malformed
    }

    static func classify(flags: UInt8, payload: Data) -> Classification {
        guard type(of: payload) == "ping" else { return .notHeartbeat }
        guard flags == 0, let value = decode(payload),
              value.kind == UInt32(SC_SESSION_CONTROL_KIND_PING_V1) else {
            return .malformed
        }
        return .ping(
            sequence: value.sequence,
            t0: optional(
                value.presence,
                UInt32(SC_SESSION_CONTROL_FIELD_T0_V1),
                value.t0
            )
        )
    }

    static func pongPayload(
        sequence: UInt64,
        t0: UInt64?,
        t1: UInt64
    ) -> Data? {
        guard sequence > 0, sequence <= 9_007_199_254_740_991,
              t1 > 0, t1 <= 9_007_199_254_740_991,
              t0.map({ $0 > 0 && $0 <= 9_007_199_254_740_991 }) ?? true else {
            return nil
        }
        var value = ScSessionControlWireV1()
        value.struct_size = UInt32(MemoryLayout<ScSessionControlWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.kind = UInt32(SC_SESSION_CONTROL_KIND_PONG_V1)
        value.sequence = sequence
        value.presence = UInt32(SC_SESSION_CONTROL_FIELD_T1_V1)
        value.t1 = t1
        if let t0 {
            value.presence |= UInt32(SC_SESSION_CONTROL_FIELD_T0_V1)
            value.t0 = t0
        }
        return encode(value)
    }
}

private extension MacPrivateReceiverHeartbeatControl {
    static func type(of payload: Data) -> String? {
        guard payload.count <= 16 * 1_024,
              let object = try? JSONSerialization.jsonObject(
                  with: payload,
                  options: [.fragmentsAllowed]
              ) as? [String: Any] else { return nil }
        return object["type"] as? String
    }

    static func decode(_ payload: Data) -> ScSessionControlWireV1? {
        var output = ScSessionControlWireV1()
        output.struct_size = UInt32(MemoryLayout<ScSessionControlWireV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_session_control_wire_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &output
            )
        }
        return status == SC_OK ? output : nil
    }

    static func encode(_ value: ScSessionControlWireV1) -> Data? {
        var value = value
        var needed = 0
        guard sc_session_control_wire_encode_v1(
            &value,
            nil,
            0,
            &needed
        ) == SC_BUFFER_TOO_SMALL, needed > 0 else { return nil }
        var output = Data(count: needed)
        let capacity = needed
        let status = output.withUnsafeMutableBytes { bytes in
            sc_session_control_wire_encode_v1(
                &value,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &needed
            )
        }
        return status == SC_OK && needed == capacity ? output : nil
    }

    static func optional(
        _ presence: UInt32,
        _ field: UInt32,
        _ value: UInt64
    ) -> UInt64? {
        presence & field == 0 ? nil : value
    }
}
