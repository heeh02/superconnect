import Foundation
import CoreMedia
import CoreVideo

/// L4 producer: DisplayCaptureSource → ScreenCapture → VideoEncoder → Annex-B H.264/HEVC.
///
/// Robustness behaviors for screen-sharing a mostly-static desktop:
///  • periodic keyframes (~1s) within a short sync window after motion, so a
///    late/just-started decoder can sync and active use recovers from smear;
///  • an idle heartbeat that re-submits the last frame while the screen is static
///    (ScreenCaptureKit delivers nothing when idle). After the sync window these
///    resends are P-frames, not keyframes: the encoder refines the static image to
///    full quality and holds it sharp. Re-sending keyframes — each clamped soft by
///    the low-latency rate controller, with no P-frames to refine it — is what made
///    a long-static screen degrade.
public final class Producer {
    public let captureSource: DisplayCaptureSource
    /// Compatibility view for callers that need the owned virtual display. Producers backed by an
    /// existing physical display intentionally return nil.
    public var virtualDisplay: VirtualDisplay? { captureSource as? VirtualDisplay }
    let capture: ProducerCaptureDriver
    var encoder: ProducerEncoderDriver?
    let fps: Int
    var bitrate: Int
    let codec: VideoCodec
    let hdr: Bool
    let lowLatency: Bool
    /// Default-off, single-use physical-evidence stage. The ordinary product graph passes nil.
    let opticalWatermarkStage: OpticalWatermarkPreEncodeStage
    let encoderFactory: (ProducerEncoderConfiguration) -> ProducerEncoderDriver
    let heartbeatFactory: (DispatchQueue, @escaping () -> Void) -> ProducerHeartbeatDriver

    // All encode submission is serialized here (capture callback + heartbeat).
    let encodeQueue = DispatchQueue(label: "superconnect.encode")
    var lastBuffer: CVPixelBuffer?
    var lastEncodeNs: UInt64 = 0
    var lastKeyframeNs: UInt64 = 0
    var lastRealFrameNs: UInt64 = 0   // last frame delivered by capture (motion), not a heartbeat resend
    var lastRealFrameID: UInt64 = 0   // the source frame a heartbeat resend duplicates (FrameToken)
    var heartbeat: ProducerHeartbeatDriver?
    var lifecycle = ProducerLifecycle()
    // Owned by encodeQueue. A stop must drain an in-flight OS start before the next generation
    // can install callbacks or begin capture; cancelling a Swift caller cannot cancel SCK itself.
    var captureStartTask: Task<Void, Error>?
    var captureStopTask: Task<Void, Never>?
    /// Strictly-increasing encoder timeline (FR120): VideoToolbox requires monotonic PTS; the REAL
    /// SCK capture timestamp is used whenever present and only clamped forward by ONE TICK (1 ns at
    /// the 1e9 timeline) when a resend or a missing PTS would otherwise go backwards. Replaces the
    /// old artificial `frameIndex/fps` PTS — and the Stage-0a 1 ms clamp, which smeared the timeline
    /// by up to a millisecond per duplicate.
    var lastSubmittedPtsSec: Double = 0
    /// Monotonic per-submission sequence (heartbeats included) — the wire's accessUnitSeq.
    var nextAccessUnitSeq: UInt64 = 0

    let keyframeIntervalNs: UInt64                   // force a keyframe at least this often while active (fast smear/late-join recovery)
    let idleResendNs: UInt64 = 800_000_000           // if idle >0.8s, resend last frame
    let idleSyncWindowNs: UInt64 = 2_000_000_000     // stop forcing keyframes after 2s static; P-frame resends then refine+hold the image
    var forceNextKeyframe = false   // set by forceKeyframe() (UDP loss recovery); consumed next submit
    /// External admission gate consulted by pumpLatest() BEFORE encoding (nil = always open, original
    /// behavior). The TCP video path uses it to extend the 1-in-flight bound across the network link:
    /// while the previous frame's send hasn't drained, the newest capture keeps coalescing in
    /// `pendingFrame` instead of piling encoded frames into the socket buffer — the bufferbloat that
    /// made wired/wireless TCP latency grow without bound. Dropped frames are dropped BEFORE encoding,
    /// so the GOP chain on the wire stays intact and the decoder never sees a gap. Called on encodeQueue.
    public var sendGate: (() -> Bool)?
    // Latest-frame-wins coalescing. Caps the capture→encode→send pipeline at ONE in-flight frame so a
    // consumer slower than capture (encode time, or Wi-Fi backpressure) can't accumulate an unbounded
    // backlog — the bufferbloat that made wireless latency grow without bound and never recover. Capture
    // stores the newest frame in `pendingFrame`; pumpLatest() encodes it only when idle, dropping every
    // stale intermediate (so a displayed frame is always FRESH). All three touched ONLY on encodeQueue.
    var pendingFrame: CapturedFrame?
    var encoding = false
    var droppedBeforeEncode: UInt64 = 0
    var droppedByEncoder: UInt64 = 0
    // FrameToken drop split (real vs heartbeat) comes straight from the token carried by the outcome —
    // no submitted-order FIFO (the Stage-0a shortcut that silently broke past one in-flight frame).
    var droppedRealByEncoder: UInt64 = 0
    var droppedSyntheticByEncoder: UInt64 = 0
    var queueAgeSamplesNs: [UInt64] = []
    var encodeSamplesNs: [UInt64] = []
    let maxMetricSamples = 512

    public private(set) var encodedResolution: (width: Int, height: Int)?
    public var onEncoded: ((EncodedAccessUnit) -> Void)?
    public var onResolution: ((Int, Int) -> Void)?
    public var onError: ((String) -> Void)?

    func updateEncodedResolution(_ resolution: (width: Int, height: Int)?) {
        encodedResolution = resolution
    }

    public convenience init(captureSource: DisplayCaptureSource, fps: Int = 60, captureFps: Int? = nil,
                            bitrate: Int = 50_000_000,
                            codec: VideoCodec = .h264, hdr: Bool = false, lowLatency: Bool = false,
                            keyframeIntervalNs: UInt64 = 1_000_000_000,
                            opticalEvidenceSession: OpticalWatermarkSessionConfiguration? = nil) {
        let effectiveHDR = hdr && codec == .hevc
        let backing = captureSource.backingPixelSize()
        // FR120 frequency decoupling: `fps` is the ENCODE target (encoder hint/LLRC/negotiated stream
        // rate); `captureFps` is the SCK delivery ceiling, which follows the DISPLAY refresh so the
        // coalescing stage always picks the freshest desktop state (a 120 Hz display feeding a 60 fps
        // encoder still shaves ~4 ms average capture age vs capturing at 60).
        let capture = ScreenCapture(displayID: captureSource.displayID,
                                    width: backing.width, height: backing.height,
                                    fps: captureFps ?? fps, hdr: effectiveHDR)
        self.init(captureSource: captureSource, captureDriver: capture, fps: fps, bitrate: bitrate,
                  codec: codec, hdr: effectiveHDR, lowLatency: lowLatency,
                  keyframeIntervalNs: keyframeIntervalNs,
                  opticalEvidenceSession: opticalEvidenceSession)
    }

    init(captureSource: DisplayCaptureSource,
         captureDriver: ProducerCaptureDriver,
         fps: Int = 60,
         bitrate: Int = 50_000_000,
         codec: VideoCodec = .h264,
         hdr: Bool = false,
         lowLatency: Bool = false,
         keyframeIntervalNs: UInt64 = 1_000_000_000,
         opticalEvidenceSession: OpticalWatermarkSessionConfiguration? = nil,
         encoderFactory: @escaping (ProducerEncoderConfiguration) -> ProducerEncoderDriver = {
             VideoEncoder(width: $0.width, height: $0.height, fps: $0.fps, bitrate: $0.bitrate,
                          codec: $0.codec, hdr: $0.hdr, lowLatency: $0.lowLatency)
         },
         heartbeatFactory: @escaping (DispatchQueue, @escaping () -> Void) -> ProducerHeartbeatDriver = {
             DispatchProducerHeartbeat(queue: $0, handler: $1)
         }) {
        self.captureSource = captureSource
        self.capture = captureDriver
        self.fps = fps
        self.bitrate = bitrate
        self.codec = codec
        self.hdr = hdr && codec == .hevc
        self.lowLatency = lowLatency
        self.keyframeIntervalNs = keyframeIntervalNs
        self.opticalWatermarkStage = OpticalWatermarkPreEncodeStage(
            configuration: opticalEvidenceSession
        )
        self.encoderFactory = encoderFactory
        self.heartbeatFactory = heartbeatFactory
    }

    /// Existing extension-screen call sites stay source-compatible while new mirror paths use the
    /// protocol-based designated initializer above.
    public convenience init(virtualDisplay: VirtualDisplay, fps: Int = 60, captureFps: Int? = nil,
                            bitrate: Int = 50_000_000,
                            codec: VideoCodec = .h264, hdr: Bool = false, lowLatency: Bool = false,
                            keyframeIntervalNs: UInt64 = 1_000_000_000,
                            opticalEvidenceSession: OpticalWatermarkSessionConfiguration? = nil) {
        self.init(captureSource: virtualDisplay, fps: fps, captureFps: captureFps, bitrate: bitrate,
                  codec: codec, hdr: hdr, lowLatency: lowLatency,
                  keyframeIntervalNs: keyframeIntervalNs,
                  opticalEvidenceSession: opticalEvidenceSession)
    }
}
