import Foundation
import SuperconnectCore

/// Lifetime identity of one owner-scoped socket ingress. It is never reused by a live runtime.
public struct MacReceiverWireGeneration: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

/// Complete, validated logical records. Payload interpretation remains above this transport seam:
/// control is not parsed as JSON, input is not decoded, and video is not submitted to a codec.
public enum MacReceiverWireFrame: Equatable, Sendable {
    case control(flags: UInt8, payload: Data)
    case video(flags: UInt8, meta: VideoFrameMeta.Fields, accessUnit: Data)
    case input(flags: UInt8, payload: Data)
}

public enum MacReceiverWireIngressFailure: Error, Equatable, Sendable {
    case framePayloadTooLarge(Int)
    case frameDecoderFailure
    case controlClassificationRequired
    case unsupportedChannel(UInt8)
    case videoMetadataRequired
    case malformedVideoMetadata
    case invalidVideoIdentity
    case emptyVideoAccessUnit
    case videoKeyframeFlagMismatch
}

extension MacReceiverWireFrame {
    /// Validates an already-opened frame without owning a decoder. Production secure ingress calls
    /// this after Rust has authenticated and decrypted the record; the legacy transport-only test
    /// adapter also reuses the same channel/media boundary.
    static func validated(_ frame: Frame) throws -> MacReceiverWireFrame {
        guard let channel = Channel(rawValue: frame.channel) else {
            throw MacReceiverWireIngressFailure.unsupportedChannel(frame.channel)
        }
        switch channel {
        case .control:
            return .control(flags: frame.flags, payload: frame.payload)
        case .input:
            return .input(flags: frame.flags, payload: frame.payload)
        case .video:
            return try validatedVideo(frame)
        case .audio, .stats:
            throw MacReceiverWireIngressFailure.unsupportedChannel(frame.channel)
        }
    }

    private static func validatedVideo(_ frame: Frame) throws -> MacReceiverWireFrame {
        guard VideoFrameMeta.hasMagic(frame.payload) else {
            throw MacReceiverWireIngressFailure.videoMetadataRequired
        }
        guard let parsed = VideoFrameMeta.parse(frame.payload) else {
            throw MacReceiverWireIngressFailure.malformedVideoMetadata
        }
        let versionIndex = frame.payload.index(frame.payload.startIndex, offsetBy: 2)
        let wireVersion = frame.payload[versionIndex]
        let validEpoch = wireVersion == VideoFrameMeta.version || parsed.fields.streamEpoch != 0
        guard validEpoch,
              parsed.fields.sourceFrameID != 0,
              parsed.fields.accessUnitSeq != 0 else {
            throw MacReceiverWireIngressFailure.invalidVideoIdentity
        }
        guard !parsed.rest.isEmpty else {
            throw MacReceiverWireIngressFailure.emptyVideoAccessUnit
        }
        let keyframe = frame.flags & FrameFlags.keyframe.rawValue != 0
        guard keyframe == parsed.fields.isKeyframe else {
            throw MacReceiverWireIngressFailure.videoKeyframeFlagMismatch
        }
        return .video(flags: frame.flags, meta: parsed.fields, accessUnit: parsed.rest)
    }
}
