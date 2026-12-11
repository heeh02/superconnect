import CoreMedia
import Foundation
import SuperconnectCore

/// Decoder identity is local and monotonic; it is deliberately not the Session generation or the
/// sender's stream epoch.
public struct MacPrivateReceiverDecoderGeneration: RawRepresentable, Equatable, Sendable {
    public let rawValue: UInt64

    public init?(rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }
}

public enum MacPrivateReceiverStreamScope: Equatable, Sendable {
    case legacySession
    case epoch(UInt64)

    init(streamEpoch: UInt64) {
        self = streamEpoch == 0 ? .legacySession : .epoch(streamEpoch)
    }

    var wireValue: UInt64 {
        switch self {
        case .legacySession: 0
        case .epoch(let value): value
        }
    }
}

public enum MacPrivateReceiverMediaOwnerControlKind: Equatable, Sendable {
    case videoConfig
    case videoEpoch
    case recoveryAnchor
}

public enum MacPrivateReceiverMediaOwnerFailure: Error, Equatable {
    case staleContext(
        expected: MacPrivateSessionControlWireContext,
        actual: MacPrivateSessionControlWireContext
    )
    case released
    case duplicateControl(MacPrivateReceiverMediaOwnerControlKind)
    case configurationRequired
    case nonVideoFrame
    case invalidVideoFlags
    case invalidVideoIdentity
    case emptyAccessUnit
    case anchorRequired(proposed: MacPrivateReceiverStreamScope)
    case unauthorizedStreamTransition(
        current: MacPrivateReceiverStreamScope,
        proposed: MacPrivateReceiverStreamScope
    )
    case recoveryAnchorMismatch(
        expected: PortableRecoveryIdentity,
        actualStreamEpoch: UInt64,
        actualSourceFrameID: UInt64
    )
    case captureTimestampRegressed(previous: UInt32, current: UInt32)
    case captureTimestampOverflow
    case decoderGenerationExhausted
    case runtimeFactoryFailed
    case runtimeOperationFailed
    case decoderRejected(VideoDecoderSubmitResult)
}

/// A recovery CONTROL only arms a future exact anchor. It never reports decoder acceptance/output.
public enum MacPrivateReceiverMediaOwnerOutcome: Equatable {
    case configured(
        MacPrivateReceiverVideoConfiguration,
        decoderGeneration: MacPrivateReceiverDecoderGeneration
    )
    case videoEpochRecorded(MacPrivateReceiverVideoEpoch)
    case recoveryAnchorArmed(PortableRecoveryIdentity)
    case frameSubmitted(
        VideoAccessUnitIdentity,
        stream: MacPrivateReceiverStreamScope,
        anchor: Bool
    )
    case rejected(MacPrivateReceiverMediaOwnerFailure)
}

/// Result of rebuilding only the local decoder after a reliable-TCP source failure. The sender's
/// stream epoch remains unchanged; the returned generation is private decoder identity.
public enum MacPrivateReceiverReliableRecoveryOutcome: Equatable {
    case armed(decoderGeneration: MacPrivateReceiverDecoderGeneration)
    case rejected(MacPrivateReceiverMediaOwnerFailure)
}

public struct MacPrivateReceiverMediaOwnerSnapshot: Equatable {
    public let context: MacPrivateSessionControlWireContext
    public let configuration: MacPrivateReceiverVideoConfiguration?
    public let decoderGeneration: MacPrivateReceiverDecoderGeneration?
    public let stream: MacPrivateReceiverStreamScope?
    public let awaitingAnchor: Bool
    public let pendingRecoveryAnchor: PortableRecoveryIdentity?
    public let lastVideoEpoch: MacPrivateReceiverVideoEpoch?
    public let released: Bool
}

/// Main-actor allocator shared by every media owner in one receiver-service lifetime. Decoder
/// generations therefore remain unique across pending owners, codec rebuilds and reconnects.
@MainActor
final class MacPrivateReceiverDecoderGenerationSource {
    private var nextRawValue: UInt64?

    init(first: MacPrivateReceiverDecoderGeneration) {
        nextRawValue = first.rawValue
    }

    func take() -> MacPrivateReceiverDecoderGeneration? {
        guard let rawValue = nextRawValue,
              let generation = MacPrivateReceiverDecoderGeneration(rawValue: rawValue) else {
            return nil
        }
        nextRawValue = rawValue == UInt64.max ? nil : rawValue + 1
        return generation
    }
}

/// Narrow adapter around `MacReceiverMediaRuntime`, allowing the owner state machine to be tested
/// without constructing VideoToolbox or an AppKit surface.
@MainActor
public protocol MacPrivateReceiverMediaRuntimeDriving: AnyObject {
    var generation: UInt64 { get }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws

    /// Registers the owner callback used after concrete decoder/render progress changes.
    func observeProgressFromMediaOwner(_ observer: @escaping @MainActor () -> Void)

    /// Returns only progress actually observed by the concrete runtime. Test doubles and platform
    /// implementations that cannot provide evidence return `nil`; callers must not synthesize it.
    func progressSnapshotFromMediaOwner(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot?
}

public extension MacPrivateReceiverMediaRuntimeDriving {
    func observeProgressFromMediaOwner(_: @escaping @MainActor () -> Void) {}

    func progressSnapshotFromMediaOwner(
        observedAtUS _: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        nil
    }
}

@MainActor
extension MacReceiverMediaRuntime: MacPrivateReceiverMediaRuntimeDriving {
    public func observeProgressFromMediaOwner(
        _ observer: @escaping @MainActor () -> Void
    ) {
        onEvent = { _ in observer() }
    }

    public func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        try submit(accessUnit, receiverCompletedAtUS: receiverCompletedAtUS)
    }

    public func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        _ = try reset(generation: generation, observedAtUS: observedAtUS)
    }

    public func progressSnapshotFromMediaOwner(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        try snapshot(observedAtUS: observedAtUS)
    }
}

@MainActor
public struct MacPrivateReceiverMediaRuntimeFactory {
    public typealias Builder = @MainActor (
        _ configuration: MacPrivateReceiverVideoConfiguration,
        _ decoderGeneration: UInt64,
        _ startedAtUS: UInt64
    ) throws -> any MacPrivateReceiverMediaRuntimeDriving

    private let builder: Builder

    public init(_ builder: @escaping Builder) {
        self.builder = builder
    }

    func make(
        configuration: MacPrivateReceiverVideoConfiguration,
        decoderGeneration: UInt64,
        startedAtUS: UInt64
    ) throws -> any MacPrivateReceiverMediaRuntimeDriving {
        try builder(configuration, decoderGeneration, startedAtUS)
    }

    /// Production bridge. Dimensions/HDR/latency remain negotiated facts; codec selects the concrete
    /// VideoToolbox runtime and the supplied view remains the sole render surface.
    public static func system(
        videoView: ReceiverVideoView,
        maxTrackedFrames: UInt32 = 64
    ) -> Self {
        Self { configuration, generation, startedAtUS in
            try MacReceiverMediaRuntime(
                codec: ConsumerCodec.from(configuration.codec.rawValue),
                generation: generation,
                startedAtUS: startedAtUS,
                videoView: videoView,
                maxTrackedFrames: maxTrackedFrames
            )
        }
    }
}
