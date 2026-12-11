import Combine
import Foundation
import SuperconnectCore
import SuperconnectProducer

struct HostMediaTelemetrySnapshot {
    var frames = 0
    var bytes = 0
    var metrics: ProducerMetrics?
    var localSendP50Ms = 0.0
    var localSendP95Ms = 0.0
    var localSendMaxMs = 0.0
    var sendGateHeld = false
    var hasProducer = false
    var activation = OptionalVideoActivation.inactive
    var adaptiveMbps = 0
    var bitrateCeilingMbps = 0
}

/// Owns every telemetry value, counter and timer. Callers feed facts; this object is the only
/// writer of `SessionTelemetry`, keeping UI publication off the transport and encoder callbacks.
final class HostTelemetryRuntime: @unchecked Sendable {
    static let receiverProgressFreshnessNs: UInt64 = 3_000_000_000

    struct TimerHooks: @unchecked Sendable {
        let dispatchLife: (@escaping @Sendable () -> Void) -> Void
        let mediaSnapshot: () -> HostMediaTelemetrySnapshot
        let adaptiveTick: () -> Void
        let isHandshaked: () -> Bool
        let sendPing: () -> Void
        let diag: (String) -> Void
    }

    private let subject = CurrentValueSubject<SessionTelemetry, Never>(SessionTelemetry())
    private let frameLock: NSLock
    private var tele = SessionTelemetry()
    private var receiverProgressRates = ReceiverProgressRateTracker()
    private var lastReceiverProgressAt: UInt64?
    private var fpsTimer: DispatchSourceTimer?
    private var lastFrames = 0
    private var inputEvents: UInt64 = 0
    private var lastInputEvents: UInt64 = 0

    init(frameLock: NSLock) {
        self.frameLock = frameLock
    }

    var publisher: AnyPublisher<SessionTelemetry, Never> { subject.eraseToAnyPublisher() }

    func begin(bitrateMbps: Int) {
        receiverProgressRates.reset()
        lastReceiverProgressAt = nil
        tele = SessionTelemetry()
        tele.bitrateMbps = bitrateMbps
    }

    func stopTimer() {
        fpsTimer?.cancel()
        fpsTimer = nil
    }

    func setBitrate(_ mbps: Int) {
        tele.bitrateMbps = mbps
        subject.send(tele)
    }

    func setPeer(name: String?, peerID: String?) {
        tele.deviceName = name
        tele.peerId = peerID
    }

    func markSessionAttemptStarted() {
        tele.sessionAttemptStarted = true
        subject.send(tele)
    }

    func markAuthenticated() {
        tele.sessionAuthenticated = true
        subject.send(tele)
    }

    func markSenderProducing() {
        guard !tele.senderProducing else { return }
        tele.senderProducing = true
        subject.send(tele)
    }

    func setOptionalRoute(_ route: SessionOptionalRouteObservation) {
        guard tele.optionalRoute != route else { return }
        tele.optionalRoute = route
        subject.send(tele)
    }

    func setStream(resolution: String, codec: String) {
        tele.resolution = resolution
        tele.codec = codec
        subject.send(tele)
    }

    func setRTT(_ rttMs: Double) {
        tele.rttMs = max(0, Int(rttMs.rounded()))
        subject.send(tele)
    }

    func recordInput() {
        frameLock.lock()
        inputEvents &+= 1
        frameLock.unlock()
    }

    func resetReceiverProgress() {
        receiverProgressRates.reset()
        tele.clearReceiverProgress()
        subject.send(tele)
    }

    func resetSessionObservation() {
        receiverProgressRates.reset()
        lastReceiverProgressAt = nil
        tele.clearSessionObservation()
        subject.send(tele)
    }

    func consumeReceiverProgress(_ progress: ReceiverProgress, now: UInt64) {
        let rates = receiverProgressRates.consume(progress, atNanoseconds: now)
        lastReceiverProgressAt = now
        tele.receiverProgressFreshness = .fresh
        tele.receiverCompleteFPS = rates.receiverCompleteFPS
        tele.decoderSubmitFPS = rates.decoderSubmitFPS
        tele.decoderOutputFPS = rates.decoderOutputFPS
        tele.renderCalledFPS = rates.renderCalledFPS
        tele.receiverSessionGeneration = progress.sessionGeneration
        tele.decoderGeneration = progress.decoderGeneration
        tele.receiverComplete = progress.receiverComplete
        tele.decoderSubmitted = progress.decoderSubmitted
        tele.decoderOutput = progress.decoderOutput
        tele.renderCalled = progress.renderCalled
        tele.lastReceiverCompleteFrameId = progress.lastReceiverCompleteFrameId
        tele.lastDecoderSubmittedFrameId = progress.lastDecoderSubmittedFrameId
        tele.lastDecoderOutputFrameId = progress.lastDecoderOutputFrameId
        tele.lastRenderCalledFrameId = progress.lastRenderCalledFrameId
        tele.receiverAwaitingKeyframe = progress.awaitingKeyframe
        subject.send(tele)
    }

    func refreshReceiverProgressFreshness(now: UInt64) {
        guard let lastReceiverProgressAt, now >= lastReceiverProgressAt else { return }
        let freshness: ReceiverProgressFreshness = now - lastReceiverProgressAt
            >= Self.receiverProgressFreshnessNs ? .stale : .fresh
        guard tele.receiverProgressFreshness != freshness else { return }
        tele.receiverProgressFreshness = freshness
        subject.send(tele)
    }

    func startTimer(hooks: TimerHooks) {
        guard fpsTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            hooks.dispatchLife { [weak self] in
                guard let self else { return }
                let media = hooks.mediaSnapshot()
                self.refreshReceiverProgressFreshness(now: DispatchTime.now().uptimeNanoseconds)
                let delta = media.frames - self.lastFrames
                self.lastFrames = media.frames
                self.frameLock.lock()
                let currentInputEvents = self.inputEvents
                self.frameLock.unlock()
                let inputDelta = currentInputEvents &- self.lastInputEvents
                self.lastInputEvents = currentInputEvents

                self.tele.fps = max(0, delta / 2)
                self.tele.actualMbps = Int((Double(media.bytes) * 4.0 / 1_000_000.0).rounded())
                if let metrics = media.metrics {
                    self.tele.captureQueueP50Ms = metrics.queueAgeP50Ms
                    self.tele.captureQueueP95Ms = metrics.queueAgeP95Ms
                    self.tele.captureQueueP99Ms = metrics.queueAgeP99Ms
                    self.tele.captureQueueMaxMs = metrics.queueAgeMaxMs
                    self.tele.encodeP50Ms = metrics.encodeP50Ms
                    self.tele.encodeP95Ms = metrics.encodeP95Ms
                    self.tele.encodeP99Ms = metrics.encodeP99Ms
                    self.tele.encodeMaxMs = metrics.encodeMaxMs
                    self.tele.droppedBeforeEncode = metrics.droppedBeforeEncode
                    self.tele.droppedByEncoder = metrics.droppedByEncoder
                    self.tele.encodeInFlight = metrics.encodeInFlight
                }
                self.tele.localSendProcessP50Ms = media.localSendP50Ms
                self.tele.localSendProcessP95Ms = media.localSendP95Ms
                self.tele.localSendProcessMaxMs = media.localSendMaxMs
                self.tele.sendGateHeld = media.sendGateHeld
                self.subject.send(self.tele)

                if media.hasProducer, hooks.isHandshaked() {
                    let metrics = media.metrics
                    hooks.diag(String(format: "tele fps=%d in=%llu qP50=%.1f qP95=%.1f encP50=%.1f encP95=%.1f encMax=%.1f dropB=%llu dropE=%llu(r%llu/s%llu) localSendP95=%.1f gate=%d mbps=%d/%d codec=%@ udp=%@ realAge=%.1fs",
                        self.tele.fps, inputDelta, self.tele.captureQueueP50Ms,
                        self.tele.captureQueueP95Ms, self.tele.encodeP50Ms, self.tele.encodeP95Ms,
                        self.tele.encodeMaxMs, self.tele.droppedBeforeEncode,
                        self.tele.droppedByEncoder, metrics?.droppedRealByEncoder ?? 0,
                        metrics?.droppedSyntheticByEncoder ?? 0, self.tele.localSendProcessP95Ms,
                        self.tele.sendGateHeld ? 1 : 0, media.adaptiveMbps,
                        media.bitrateCeilingMbps, self.tele.codec, String(describing: media.activation),
                        metrics?.lastRealFrameAgeSec ?? -1))
                }
                hooks.adaptiveTick()
                if hooks.isHandshaked() { hooks.sendPing() }
            }
        }
        timer.resume()
        fpsTimer = timer
    }
}
