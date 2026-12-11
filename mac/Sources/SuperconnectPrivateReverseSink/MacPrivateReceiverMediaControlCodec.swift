import Foundation
import SuperconnectCore

/// Strict value codec for the three media CONTROL messages already emitted by the source.
/// It owns no owner state, socket, Session, decoder, surface or access unit.
public enum MacPrivateReceiverMediaControlCodec {
    public static let maxPayloadBytes = 16 * 1_024

    enum Kind: String {
        case videoConfig = "video_config"
        case videoEpoch = "video_epoch"
        case recoveryAnchor = "recovery_anchor"
    }

    static func inspectKind(_ payload: Data) throws -> Kind? {
        let object = try parseObject(payload)
        let type = try requiredString("type", in: object)
        return Kind(rawValue: type)
    }

    static func decode(_ payload: Data) throws -> MacPrivateReceiverMediaControlEvent {
        if let value = VideoConfigControl(wirePayload: payload) {
            return .videoConfig(.init(
                width: UInt16(value.width), height: UInt16(value.height),
                codec: .h264, hdr: .off, lowLatency: value.lowLatency,
                refreshRate: UInt16(value.refreshRate)))
        }
        let object = try parseObject(payload)
        let type = try requiredString("type", in: object)
        switch Kind(rawValue: type) {
        case .videoConfig: throw MacPrivateReceiverMediaControlFailureReason.invalidValue
        case .videoEpoch: return try decodeVideoEpoch(object)
        case .recoveryAnchor:
            guard let control = MediaRecoveryControl(wirePayload: payload, expected: .anchor)
            else { throw MacPrivateReceiverMediaControlFailureReason.invalidValue }
            return .recoveryAnchor(control.identity)
        case nil: throw MacPrivateReceiverMediaControlFailureReason.unknownMessageType
        }
    }
}

private extension MacPrivateReceiverMediaControlCodec {
    static func parseObject(_ payload: Data) throws -> [String: StrictSessionJSONValue] {
        guard payload.count <= maxPayloadBytes else {
            throw MacPrivateReceiverMediaControlFailureReason.payloadTooLarge
        }
        do {
            var parser = try StrictSessionJSONObjectParser(data: payload)
            return try parser.parse()
        } catch let reason as MacPrivateSessionControlWireFailureReason {
            throw map(reason)
        } catch let reason as MacPrivateReceiverMediaControlFailureReason {
            throw reason
        } catch {
            throw MacPrivateReceiverMediaControlFailureReason.invalidJSON
        }
    }

    static func decodeVideoEpoch(
        _ object: [String: StrictSessionJSONValue]
    ) throws -> MacPrivateReceiverMediaControlEvent {
        try rejectUnknown(object, allowed: ["type", "videoEpoch", "firstFrameSeq"])
        return .videoEpoch(.init(
            epoch: try requiredUInt32("videoEpoch", in: object),
            firstFrameSequence: try requiredUInt32("firstFrameSeq", in: object)
        ))
    }

    static func rejectUnknown(
        _ object: [String: StrictSessionJSONValue],
        allowed: Set<String>
    ) throws {
        guard Set(object.keys).isSubset(of: allowed) else {
            throw MacPrivateReceiverMediaControlFailureReason.unknownField
        }
    }

    static func requiredString(
        _ key: String,
        in object: [String: StrictSessionJSONValue]
    ) throws -> String {
        guard let value = object[key] else {
            throw MacPrivateReceiverMediaControlFailureReason.missingField
        }
        guard case .string(let text) = value, !text.isEmpty else {
            throw MacPrivateReceiverMediaControlFailureReason.invalidValue
        }
        return text
    }

    static func requiredUInt32(
        _ key: String,
        in object: [String: StrictSessionJSONValue]
    ) throws -> UInt32 {
        guard object[key] != nil else {
            throw MacPrivateReceiverMediaControlFailureReason.missingField
        }
        guard let decoded = try optionalUInt32(key, in: object) else {
            throw MacPrivateReceiverMediaControlFailureReason.invalidValue
        }
        return decoded
    }

    static func optionalUInt32(
        _ key: String,
        in object: [String: StrictSessionJSONValue]
    ) throws -> UInt32? {
        guard let value = object[key] else { return nil }
        guard case .number(let text) = value else {
            throw MacPrivateReceiverMediaControlFailureReason.invalidValue
        }
        guard !text.isEmpty,
              text.allSatisfy({ $0.isASCII && $0.isNumber }),
              text == "0" || text.first != "0" else {
            throw MacPrivateReceiverMediaControlFailureReason.nonCanonicalNumber
        }
        guard let decoded = UInt64(text), decoded <= UInt64(UInt32.max) else {
            throw MacPrivateReceiverMediaControlFailureReason.valueOutOfRange
        }
        return UInt32(decoded)
    }

    static func map(
        _ reason: MacPrivateSessionControlWireFailureReason
    ) -> MacPrivateReceiverMediaControlFailureReason {
        switch reason {
        case .payloadTooLarge: .payloadTooLarge
        case .invalidUTF8: .invalidUTF8
        case .invalidJSON: .invalidJSON
        case .duplicateField: .duplicateField
        case .unknownField: .unknownField
        case .missingField: .missingField
        case .invalidUInt64: .nonCanonicalNumber
        case .unknownMessageType: .unknownMessageType
        case .released: .released
        case .invalidValue, .invalidBase64, .nonControlFrame, .invalidControlFlags,
             .staleSessionGeneration: .invalidValue
        }
    }
}
