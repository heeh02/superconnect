import CoreMedia
import Foundation
import SuperconnectCore

/// Single-owner admission state for the private Mac receiver media path.
///
/// The main actor serializes control, complete-AU admission, decoder resets, and release. Socket and
/// Session lifetimes remain outside this type; every input must carry the exact context captured at
/// construction. A sender stream epoch is never reused as a local decoder generation.
@MainActor
public final class MacPrivateReceiverMediaOwnerRuntime {
    public let context: MacPrivateSessionControlWireContext

    private let factory: MacPrivateReceiverMediaRuntimeFactory
    private let nowUS: () -> UInt64
    private let progressChanged: @MainActor () -> Void
    private let decoderGenerations: MacPrivateReceiverDecoderGenerationSource
    private var mediaRuntime: (any MacPrivateReceiverMediaRuntimeDriving)?
    private var configuration: MacPrivateReceiverVideoConfiguration?
    private var lastConfigurationSeen: MacPrivateReceiverVideoConfiguration?
    private var decoderGeneration: MacPrivateReceiverDecoderGeneration?
    private var stream: MacPrivateReceiverStreamScope?
    private var awaitingAnchor = true
    private var configurationAuthorizesStream = false
    private var reliableRecoveryStream: MacPrivateReceiverStreamScope?
    private var pendingRecoveryAnchor: PortableRecoveryIdentity?
    private var lastRecoveryAnchor: PortableRecoveryIdentity?
    private var lastVideoEpoch: MacPrivateReceiverVideoEpoch?
    private var lastCaptureRaw: UInt32?
    private var lastCaptureUnwrapped: UInt64?
    private var latestObservedAtUS: UInt64 = 0
    private var released = false

    public init(
        context: MacPrivateSessionControlWireContext,
        firstDecoderGeneration: MacPrivateReceiverDecoderGeneration,
        factory: MacPrivateReceiverMediaRuntimeFactory,
        progressChanged: @escaping @MainActor () -> Void = {},
        nowUS: @escaping () -> UInt64 = {
            max(1, DispatchTime.now().uptimeNanoseconds / 1_000)
        }
    ) {
        self.context = context
        self.decoderGenerations = MacPrivateReceiverDecoderGenerationSource(
            first: firstDecoderGeneration
        )
        self.factory = factory
        self.progressChanged = progressChanged
        self.nowUS = nowUS
    }

    init(
        context: MacPrivateSessionControlWireContext,
        decoderGenerations: MacPrivateReceiverDecoderGenerationSource,
        factory: MacPrivateReceiverMediaRuntimeFactory,
        progressChanged: @escaping @MainActor () -> Void = {},
        nowUS: @escaping () -> UInt64 = {
            max(1, DispatchTime.now().uptimeNanoseconds / 1_000)
        }
    ) {
        self.context = context
        self.decoderGenerations = decoderGenerations
        self.factory = factory
        self.progressChanged = progressChanged
        self.nowUS = nowUS
    }

    @discardableResult
    public func receive(
        _ tagged: MacPrivateReceiverTaggedMediaControlEvent
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        guard !released else { return reject(.released) }
        guard tagged.context == context else {
            return reject(.staleContext(expected: context, actual: tagged.context))
        }
        switch tagged.event {
        case .videoConfig(let value): return receive(configuration: value)
        case .videoEpoch(let value): return receive(videoEpoch: value)
        case .recoveryAnchor(let value): return receive(recoveryAnchor: value)
        }
    }

    @discardableResult
    public func receive(
        _ admitted: MacPrivateReceiverAdmittedFrame
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        guard !released else { return reject(.released) }
        guard admitted.context == context else {
            return reject(.staleContext(expected: context, actual: admitted.context))
        }
        guard configuration != nil, let mediaRuntime else {
            return reject(.configurationRequired)
        }
        guard case .video(let flags, let metadata, let bytes) = admitted.frame else {
            return reject(.nonVideoFrame)
        }
        guard !bytes.isEmpty else { return reject(.emptyAccessUnit) }
        guard metadata.sourceFrameID != 0, metadata.accessUnitSeq != 0 else {
            return reject(.invalidVideoIdentity)
        }
        guard flags & ~FrameFlags.keyframe.rawValue == 0 else {
            return reject(.invalidVideoFlags)
        }
        let flagAnchor = flags & FrameFlags.keyframe.rawValue != 0
        guard flagAnchor == metadata.isKeyframe else { return reject(.invalidVideoFlags) }

        let proposed = MacPrivateReceiverStreamScope(streamEpoch: metadata.streamEpoch)
        let transition = transitionFor(
            proposed: proposed,
            sourceFrameID: UInt64(metadata.sourceFrameID),
            anchor: metadata.isKeyframe
        )
        switch transition {
        case .failure(let reason): return reject(reason)
        case .success(let requiresReset):
            guard let unwrapped = unwrap(metadata.captureTimeMs) else {
                return reject(timestampFailure(metadata.captureTimeMs))
            }
            guard unwrapped <= UInt64(Int64.max) else {
                return reject(.captureTimestampOverflow)
            }
            if requiresReset {
                guard let next = takeDecoderGeneration() else {
                    return reject(.decoderGenerationExhausted)
                }
                do {
                    try mediaRuntime.resetFromMediaOwner(
                        generation: next.rawValue,
                        observedAtUS: observedNow()
                    )
                } catch {
                    awaitingAnchor = true
                    pendingRecoveryAnchor = nil
                    return reject(.runtimeOperationFailed)
                }
                decoderGeneration = next
            }
            guard let activeGeneration = decoderGeneration else {
                return reject(.configurationRequired)
            }
            let identity = VideoAccessUnitIdentity(
                generation: activeGeneration.rawValue,
                sourceFrameID: UInt64(metadata.sourceFrameID),
                presentationTimeStamp: CMTime(value: Int64(unwrapped), timescale: 1_000)
            )
            let result: VideoDecoderSubmitResult
            do {
                result = try mediaRuntime.submitFromMediaOwner(
                    .init(data: bytes, isAnchor: metadata.isKeyframe, identity: identity),
                    receiverCompletedAtUS: observedNow()
                )
            } catch {
                awaitingAnchor = true
                pendingRecoveryAnchor = nil
                reliableRecoveryStream = proposed
                return reject(.runtimeOperationFailed)
            }
            guard case .accepted = result else {
                reliableRecoveryStream = proposed
                if metadata.isKeyframe {
                    awaitingAnchor = true
                    pendingRecoveryAnchor = nil
                }
                return reject(.decoderRejected(result))
            }
            lastCaptureRaw = metadata.captureTimeMs
            lastCaptureUnwrapped = unwrapped
            if metadata.isKeyframe && (awaitingAnchor || proposed != stream) {
                stream = proposed
                awaitingAnchor = false
                configurationAuthorizesStream = false
                pendingRecoveryAnchor = nil
                reliableRecoveryStream = nil
            }
            return .frameSubmitted(identity, stream: proposed, anchor: metadata.isKeyframe)
        }
    }

    public func release() {
        guard !released else { return }
        released = true
        mediaRuntime = nil
        configuration = nil
        pendingRecoveryAnchor = nil
        reliableRecoveryStream = nil
        configurationAuthorizesStream = false
        awaitingAnchor = true
    }

    /// Flushes decoder/progress state and waits for a new IDR on the current sender stream.
    /// The stream epoch is intentionally not reused as a local decoder generation.
    public func beginReliableRecovery() -> MacPrivateReceiverReliableRecoveryOutcome {
        guard !released else { return .rejected(.released) }
        guard configuration != nil, let mediaRuntime else {
            return .rejected(.configurationRequired)
        }
        guard let next = takeDecoderGeneration() else {
            return .rejected(.decoderGenerationExhausted)
        }
        do {
            try mediaRuntime.resetFromMediaOwner(
                generation: next.rawValue,
                observedAtUS: observedNow()
            )
        } catch {
            awaitingAnchor = true
            pendingRecoveryAnchor = nil
            return .rejected(.runtimeOperationFailed)
        }
        decoderGeneration = next
        awaitingAnchor = true
        reliableRecoveryStream = reliableRecoveryStream ?? stream
        configurationAuthorizesStream = false
        pendingRecoveryAnchor = nil
        return .armed(decoderGeneration: next)
    }

    public func snapshot() -> MacPrivateReceiverMediaOwnerSnapshot {
        .init(
            context: context,
            configuration: configuration,
            decoderGeneration: decoderGeneration,
            stream: stream,
            awaitingAnchor: awaitingAnchor,
            pendingRecoveryAnchor: pendingRecoveryAnchor,
            lastVideoEpoch: lastVideoEpoch,
            released: released
        )
    }

    /// The service may refresh its dashboard after asynchronous decoder/render callbacks. A nil
    /// result means the platform supplied no measurable progress and must remain unavailable.
    public func progressSnapshot(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        guard !released, let mediaRuntime else { return nil }
        return try mediaRuntime.progressSnapshotFromMediaOwner(
            observedAtUS: max(latestObservedAtUS, observedAtUS)
        )
    }
}

private extension MacPrivateReceiverMediaOwnerRuntime {
    func receive(
        configuration value: MacPrivateReceiverVideoConfiguration
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        guard lastConfigurationSeen != value else {
            return reject(.duplicateControl(.videoConfig))
        }
        lastConfigurationSeen = value
        guard let next = takeDecoderGeneration() else {
            mediaRuntime = nil
            configuration = nil
            awaitingAnchor = true
            return reject(.decoderGenerationExhausted)
        }
        let created: any MacPrivateReceiverMediaRuntimeDriving
        do {
            created = try factory.make(
                configuration: value,
                decoderGeneration: next.rawValue,
                startedAtUS: observedNow()
            )
        } catch {
            mediaRuntime = nil
            configuration = nil
            awaitingAnchor = true
            return reject(.runtimeFactoryFailed)
        }
        guard created.generation == next.rawValue else {
            mediaRuntime = nil
            configuration = nil
            awaitingAnchor = true
            return reject(.runtimeFactoryFailed)
        }
        created.observeProgressFromMediaOwner(progressChanged)
        mediaRuntime = created
        configuration = value
        decoderGeneration = next
        awaitingAnchor = true
        configurationAuthorizesStream = true
        pendingRecoveryAnchor = nil
        reliableRecoveryStream = nil
        return .configured(value, decoderGeneration: next)
    }

    func receive(
        videoEpoch value: MacPrivateReceiverVideoEpoch
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        guard configuration != nil else { return reject(.configurationRequired) }
        guard lastVideoEpoch != value else {
            return reject(.duplicateControl(.videoEpoch))
        }
        lastVideoEpoch = value
        return .videoEpochRecorded(value)
    }

    func receive(
        recoveryAnchor value: PortableRecoveryIdentity
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        guard configuration != nil else { return reject(.configurationRequired) }
        guard lastRecoveryAnchor != value else {
            return reject(.duplicateControl(.recoveryAnchor))
        }
        lastRecoveryAnchor = value
        pendingRecoveryAnchor = value
        awaitingAnchor = true
        configurationAuthorizesStream = false
        return .recoveryAnchorArmed(value)
    }

    /// `true` means the exact recovery anchor must first reset the existing codec generation.
    func transitionFor(
        proposed: MacPrivateReceiverStreamScope,
        sourceFrameID: UInt64,
        anchor: Bool
    ) -> Result<Bool, MacPrivateReceiverMediaOwnerFailure> {
        if let recovery = pendingRecoveryAnchor {
            guard anchor,
                  recovery.generation == proposed.wireValue,
                  recovery.sourceFrameID == sourceFrameID else {
                return .failure(.recoveryAnchorMismatch(
                    expected: recovery,
                    actualStreamEpoch: proposed.wireValue,
                    actualSourceFrameID: sourceFrameID
                ))
            }
            return .success(true)
        }
        if let recoveryStream = reliableRecoveryStream {
            guard proposed == recoveryStream else {
                return .failure(.unauthorizedStreamTransition(
                    current: recoveryStream,
                    proposed: proposed
                ))
            }
            return anchor
                ? .success(false)
                : .failure(.anchorRequired(proposed: proposed))
        }
        guard let stream else {
            return anchor && configurationAuthorizesStream
                ? .success(false)
                : .failure(.anchorRequired(proposed: proposed))
        }
        if proposed == stream {
            if awaitingAnchor && !anchor {
                return .failure(.anchorRequired(proposed: proposed))
            }
            return .success(false)
        }
        guard anchor && configurationAuthorizesStream else {
            return .failure(.unauthorizedStreamTransition(current: stream, proposed: proposed))
        }
        return .success(false)
    }

    func unwrap(_ raw: UInt32) -> UInt64? {
        guard let previousRaw = lastCaptureRaw,
              let previous = lastCaptureUnwrapped else { return UInt64(raw) }
        // RFC-1982-style half-range comparison: a small raw value after a large one is a forward
        // wrap, while a timestamp more than 2^31 ms behind is stale/ambiguous and is rejected.
        let delta = Int32(bitPattern: raw &- previousRaw)
        guard delta >= 0 else { return nil }
        return previous.addingReportingOverflow(UInt64(delta)).overflow
            ? nil
            : previous + UInt64(delta)
    }

    func timestampFailure(_ raw: UInt32) -> MacPrivateReceiverMediaOwnerFailure {
        guard let previous = lastCaptureRaw else { return .captureTimestampOverflow }
        let delta = Int32(bitPattern: raw &- previous)
        return delta < 0
            ? .captureTimestampRegressed(previous: previous, current: raw)
            : .captureTimestampOverflow
    }

    func takeDecoderGeneration() -> MacPrivateReceiverDecoderGeneration? {
        decoderGenerations.take()
    }

    func observedNow() -> UInt64 {
        let candidate = max(1, nowUS())
        latestObservedAtUS = max(latestObservedAtUS, candidate)
        return latestObservedAtUS
    }

    func reject(
        _ reason: MacPrivateReceiverMediaOwnerFailure
    ) -> MacPrivateReceiverMediaOwnerOutcome {
        .rejected(reason)
    }
}
