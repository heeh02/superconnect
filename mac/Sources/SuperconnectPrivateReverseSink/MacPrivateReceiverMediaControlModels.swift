import Foundation
import SuperconnectCore

public enum MacPrivateReceiverVideoCodec: String, CaseIterable, Equatable, Sendable {
    case h264
    case hevc
}

public enum MacPrivateReceiverHDRMode: String, CaseIterable, Equatable, Sendable {
    case off
    case hdr10
}

public struct MacPrivateReceiverVideoConfiguration: Equatable, Sendable {
    public let width: UInt16
    public let height: UInt16
    public let codec: MacPrivateReceiverVideoCodec
    public let hdr: MacPrivateReceiverHDRMode
    public let lowLatency: Bool
    public let refreshRate: UInt16

    public init(
        width: UInt16,
        height: UInt16,
        codec: MacPrivateReceiverVideoCodec,
        hdr: MacPrivateReceiverHDRMode,
        lowLatency: Bool,
        refreshRate: UInt16
    ) {
        self.width = width
        self.height = height
        self.codec = codec
        self.hdr = hdr
        self.lowLatency = lowLatency
        self.refreshRate = refreshRate
    }
}

public struct MacPrivateReceiverVideoEpoch: Equatable, Sendable {
    public let epoch: UInt32
    public let firstFrameSequence: UInt32

    public init(epoch: UInt32, firstFrameSequence: UInt32) {
        self.epoch = epoch
        self.firstFrameSequence = firstFrameSequence
    }
}

public enum MacPrivateReceiverMediaControlEvent: Equatable, Sendable {
    case videoConfig(MacPrivateReceiverVideoConfiguration)
    case videoEpoch(MacPrivateReceiverVideoEpoch)
    case recoveryAnchor(PortableRecoveryIdentity)
}

/// Every published value retains socket owner, frame-decoder lifetime and Rust Session lifetime.
public struct MacPrivateReceiverTaggedMediaControlEvent: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let event: MacPrivateReceiverMediaControlEvent

    public init(
        context: MacPrivateSessionControlWireContext,
        event: MacPrivateReceiverMediaControlEvent
    ) {
        self.context = context
        self.event = event
    }
}

public enum MacPrivateReceiverMediaControlFailureReason: Error, Equatable, Sendable {
    case payloadTooLarge
    case invalidUTF8
    case invalidJSON
    case duplicateField
    case unknownField
    case missingField
    case nonCanonicalNumber
    case valueOutOfRange
    case invalidValue
    case unknownMessageType
    case nonControlFrame
    case invalidControlFlags
    case released
}

public struct MacPrivateReceiverMediaControlFailure: Error, Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let reason: MacPrivateReceiverMediaControlFailureReason

    public init(
        context: MacPrivateSessionControlWireContext,
        reason: MacPrivateReceiverMediaControlFailureReason
    ) {
        self.context = context
        self.reason = reason
    }
}

/// A non-media CONTROL is returned intact and owner-tagged for an upper control router.
public struct MacPrivateReceiverTaggedOtherControl: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let frame: MacReceiverWireFrame

    public init(context: MacPrivateSessionControlWireContext, frame: MacReceiverWireFrame) {
        self.context = context
        self.frame = frame
    }
}

/// Pure post-ready classification. No branch calls or owns a Session reducer.
public enum MacPrivateReceiverPostReadyControlClassification: Sendable {
    case media(Result<
        MacPrivateReceiverTaggedMediaControlEvent,
        MacPrivateReceiverMediaControlFailure
    >)
    case other(MacPrivateReceiverTaggedOtherControl)
}
