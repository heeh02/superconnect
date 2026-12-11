import Foundation

enum ReceiverProgressFreshness: Equatable {
    case unobserved
    case fresh
    case stale
}

/// Per-device, read-only session observations. Typed lifecycle and receiver facts feed the calm
/// collaboration inspector; detailed timing and encoder statistics remain quarantined in the
/// optional "高级" disclosure. No value in this model is written back into runtime policy.
struct SessionTelemetry: Equatable {
    // Session facts are observation-only. `sessionAttemptStarted` means the existing Session driver
    // has started a connection/authentication attempt; `sessionAuthenticated` is set only after its
    // authenticated onConnected callback. Neither value drives lifecycle decisions.
    var sessionAttemptStarted = false
    var sessionAuthenticated = false
    var senderProducing = false       // first local encoded AU; never interpreted as remote playback
    var optionalRoute: SessionOptionalRouteObservation = .reliable
    var receiverProgressFreshness: ReceiverProgressFreshness = .unobserved
    var fps: Int = 0
    var resolution: String = "—"
    var codec: String = "—"
    var bitrateMbps: Int = 0        // target (set) bitrate
    var actualMbps: Int = 0         // measured output bitrate (encoded bytes/sec over the last window)
    var rttMs: Int = 0              // latest TCP ping/pong round trip; 0 until the first pong
    var captureQueueP50Ms: Double = 0
    var captureQueueP95Ms: Double = 0
    var captureQueueP99Ms: Double = 0
    var captureQueueMaxMs: Double = 0
    var encodeP50Ms: Double = 0
    var encodeP95Ms: Double = 0
    var encodeP99Ms: Double = 0
    var encodeMaxMs: Double = 0
    var droppedBeforeEncode: UInt64 = 0
    var droppedByEncoder: UInt64 = 0
    var encodeInFlight: Int = 0
    // TCP video send-gate: how long the LOCAL network stack held each admitted frame before
    // `.contentProcessed` fired. ⚠️ This is a LOCAL-BACKPRESSURE metric ONLY — Apple defines that
    // completion as "the local stack processed the data", NOT that the peer received/decoded/
    // presented anything. Never read these as network or end-to-end latency.
    var localSendProcessP50Ms: Double = 0
    var localSendProcessP95Ms: Double = 0
    var localSendProcessMaxMs: Double = 0
    var sendGateHeld: Bool = false    // send-gate holding the producer (in-flight bytes ≥ EWMA budget)
    // Receiver-reported cumulative facts and independently derived stage rates. `renderCalled` is
    // the decoder Surface render call, not proof of DisplaySync/panel scanout.
    var receiverCompleteFPS: Int = 0
    var decoderSubmitFPS: Int = 0
    var decoderOutputFPS: Int = 0
    var renderCalledFPS: Int = 0
    var receiverSessionGeneration: UInt32 = 0
    var decoderGeneration: UInt64 = 0
    var receiverComplete: UInt64 = 0
    var decoderSubmitted: UInt64 = 0
    var decoderOutput: UInt64 = 0
    var renderCalled: UInt64 = 0
    var lastReceiverCompleteFrameId: UInt32 = 0
    var lastDecoderSubmittedFrameId: UInt32 = 0
    var lastDecoderOutputFrameId: UInt32 = 0
    var lastRenderCalledFrameId: UInt32 = 0
    var receiverAwaitingKeyframe = false
    var deviceName: String?         // peer's real name from hello_ack — overrides a serial-based card name
    var peerId: String?             // peer's stable cross-transport id from hello_ack — used to reconcile
                                    // the same physical tablet reached over two transports (see CONFLICTS.md)

    mutating func clearReceiverProgress() {
        receiverCompleteFPS = 0
        decoderSubmitFPS = 0
        decoderOutputFPS = 0
        renderCalledFPS = 0
        receiverSessionGeneration = 0
        decoderGeneration = 0
        receiverComplete = 0
        decoderSubmitted = 0
        decoderOutput = 0
        renderCalled = 0
        lastReceiverCompleteFrameId = 0
        lastDecoderSubmittedFrameId = 0
        lastDecoderOutputFrameId = 0
        lastRenderCalledFrameId = 0
        receiverAwaitingKeyframe = false
    }

    mutating func clearSessionObservation() {
        sessionAttemptStarted = false
        sessionAuthenticated = false
        senderProducing = false
        optionalRoute = .reliable
        receiverProgressFreshness = .unobserved
        clearReceiverProgress()
    }
}
