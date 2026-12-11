import Foundation
import CoreMedia
import SuperconnectCore

public enum MacReceiverMediaRuntimeEvent: Equatable {
    case observationEnded(VideoAccessUnitIdentity)
    case staleDecodedFrame(VideoAccessUnitIdentity, currentGeneration: UInt64)
    case fatal(generation: UInt64, reason: PortableReceiverProgressFatalReason)
}

protocol ReceiverProgressDriving: AnyObject {
    func apply(
        _ input: PortableReceiverProgressEvent
    ) throws -> PortableReceiverProgressEffect
    func snapshot(observedAtUS: UInt64) throws -> PortableReceiverProgressSnapshot
}

extension PortableReceiverProgressRuntime: ReceiverProgressDriving {}

/// Single-owner coordinator for the private Mac reverse-sink media slice.
///
/// The main actor is the sole state owner and the AppKit render executor. VideoToolbox callbacks hop
/// here before touching generation, progress or rendering. This runtime deliberately has no Session,
/// socket, listener, window or app dependency; a future receiver may feed complete typed AUs into it.
@MainActor
public final class MacReceiverMediaRuntime {
    public private(set) var generation: UInt64
    public var onEvent: ((MacReceiverMediaRuntimeEvent) -> Void)?

    private let decoder: ReceiverVideoDecoding
    private let renderer: ReceiverDecodedFrameRendering
    private let progress: ReceiverProgressDriving
    private let nowUS: () -> UInt64
    private var latestObservedAtUS: UInt64
    private var fatal = false

    public convenience init(
        codec: ConsumerCodec,
        generation: UInt64,
        startedAtUS: UInt64,
        videoView: ReceiverVideoView,
        maxTrackedFrames: UInt32 = 64
    ) throws {
        let decoder = VideoDecoder(codec: codec, generation: generation)
        let progress = try PortableReceiverProgressRuntime(
            maxTrackedFrames: maxTrackedFrames,
            generation: generation,
            startedAtUS: startedAtUS
        )
        self.init(
            generation: generation,
            decoder: decoder,
            renderer: videoView,
            progress: progress,
            nowUS: Self.monotonicNowUS,
            startedAtUS: startedAtUS
        )
    }

    init(
        generation: UInt64,
        decoder: ReceiverVideoDecoding,
        renderer: ReceiverDecodedFrameRendering,
        progress: ReceiverProgressDriving,
        nowUS: @escaping () -> UInt64,
        startedAtUS: UInt64 = 1
    ) {
        self.generation = generation
        self.decoder = decoder
        self.renderer = renderer
        self.progress = progress
        self.nowUS = nowUS
        self.latestObservedAtUS = max(1, startedAtUS)
        bindDecoderCallbacks()
    }

    /// Admit one complete AU. `receiverComplete` is recorded before the decode call and
    /// `decoderSubmit` only after VideoToolbox has synchronously accepted it.
    public func submit(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        let identity = accessUnit.identity
        guard identity.generation != 0, identity.sourceFrameID != 0,
              identity.presentationTimeStamp.isNumeric else {
            return .invalid(identity, reason: .invalidIdentity)
        }
        let receivedAt = advanceTime(receiverCompletedAtUS)
        if identity.generation != generation {
            _ = try progress.apply(.receiverComplete(
                generation: identity.generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: receivedAt,
                anchor: accessUnit.isAnchor
            ))
            return .staleGeneration(identity, currentGeneration: generation)
        }
        if fatal { return .fatal(identity) }

        let received = try progress.apply(.receiverComplete(
            generation: generation,
            sourceFrameID: identity.sourceFrameID,
            observedAtUS: receivedAt,
            anchor: accessUnit.isAnchor
        ))
        guard case .stageRecorded = received else {
            return .invalid(identity, reason: .progressRejected)
        }

        let result = decoder.submit(accessUnit)
        switch result {
        case .accepted:
            _ = try progress.apply(.decoderSubmit(
                generation: generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: nextTime()
            ))
        case .awaitingAnchor:
            break // Non-anchor frames are deliberately untracked while awaiting an anchor.
        case .invalid:
            if accessUnit.isAnchor { try reenterAwaitingAnchor() }
        case .inputFailure:
            try latchFatal(.decoder)
        case .staleGeneration:
            break
        case .fatal:
            try latchFatal(.decoder)
        }
        return result
    }

    @discardableResult
    public func reset(
        generation newGeneration: UInt64,
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressEffect {
        let effect = try progress.apply(.reset(
            generation: newGeneration,
            observedAtUS: advanceTime(observedAtUS)
        ))
        guard case .phaseChanged(let acceptedGeneration, _, .awaitingAnchor, _) = effect,
              acceptedGeneration == newGeneration else { return effect }
        generation = newGeneration
        fatal = false
        decoder.reset(generation: newGeneration)
        renderer.flush()
        return effect
    }

    public func snapshot(observedAtUS: UInt64) throws -> PortableReceiverProgressSnapshot {
        try progress.snapshot(observedAtUS: max(latestObservedAtUS, observedAtUS))
    }

    private func bindDecoderCallbacks() {
        decoder.onDecoded = { [weak self] frame in
            Task { @MainActor [weak self] in self?.handleDecoded(frame) }
        }
        decoder.onFatal = { [weak self] event in
            Task { @MainActor [weak self] in self?.handleDecoderFatal(event) }
        }
    }

    private func handleDecoded(_ frame: DecodedVideoFrame) {
        let identity = frame.identity
        guard identity.generation == generation else {
            _ = try? progress.apply(.decoderOutput(
                generation: identity.generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: nextTime()
            ))
            onEvent?(.staleDecodedFrame(identity, currentGeneration: generation))
            return
        }
        guard !fatal else { return }
        do {
            let output = try progress.apply(.decoderOutput(
                generation: generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: nextTime()
            ))
            guard case .stageRecorded = output else { return }
            guard renderer.render(frame) == .submitted else {
                try latchFatal(.renderer)
                return
            }
            let rendered = try progress.apply(.renderCalled(
                generation: generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: nextTime()
            ))
            guard case .stageRecorded = rendered else { return }

            // AVSampleBufferDisplayLayer has no trustworthy presentation callback on our macOS 14
            // deployment path. Retire the observation instead of fabricating a Presented fact.
            let ended = try progress.apply(.observationEnded(
                generation: generation,
                sourceFrameID: identity.sourceFrameID,
                observedAtUS: nextTime()
            ))
            guard case .observationEnded = ended else { return }
            onEvent?(.observationEnded(identity))
        } catch {
            try? latchFatal(.internal)
        }
    }

    private func handleDecoderFatal(_ event: VideoDecoderFatalEvent) {
        guard event.identity.generation == generation else {
            _ = try? progress.apply(.fatal(
                generation: event.identity.generation,
                observedAtUS: nextTime(),
                reason: .decoder
            ))
            onEvent?(.staleDecodedFrame(event.identity, currentGeneration: generation))
            return
        }
        try? latchFatal(.decoder)
    }

    private func latchFatal(_ reason: PortableReceiverProgressFatalReason) throws {
        if fatal { return }
        let effect = try progress.apply(.fatal(
            generation: generation,
            observedAtUS: nextTime(),
            reason: reason
        ))
        if case .fatalLatched = effect {
            fatal = true
            onEvent?(.fatal(generation: generation, reason: reason))
        }
    }

    private func reenterAwaitingAnchor() throws {
        _ = try progress.apply(.recoveryStarted(
            generation: generation,
            observedAtUS: nextTime()
        ))
        _ = try progress.apply(.awaitingAnchor(
            generation: generation,
            observedAtUS: nextTime()
        ))
    }

    private func advanceTime(_ candidate: UInt64) -> UInt64 {
        latestObservedAtUS = max(latestObservedAtUS, max(1, candidate))
        return latestObservedAtUS
    }

    private func nextTime() -> UInt64 { advanceTime(nowUS()) }

    private static func monotonicNowUS() -> UInt64 {
        max(1, DispatchTime.now().uptimeNanoseconds / 1_000)
    }
}
