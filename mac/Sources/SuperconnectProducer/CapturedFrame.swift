import Foundation
import CoreMedia
import CoreVideo
import CoreGraphics

/// One captured desktop frame with its REAL timing identity — the currency of the FR120 time
/// contract (docs/FR120.md). Before this type existed, the encoder received an artificial
/// `frameIndex/fps` timestamp, so no stage downstream could ever know which desktop state an
/// output frame corresponds to (no honest capture→encode→present accounting, no future
/// frameID-correlated stats channel).
///
/// `capturePTS` is the ScreenCaptureKit presentation time (host-clock domain, what macOS actually
/// composited); `receivedHostNs` is when the callback reached us. The two differ by the SCK
/// internal queue wait — both are kept so queue age can be measured from either edge.
public struct CapturedFrame {
    /// The IOSurface-backed pixel content (420f/x420, encoder-ready).
    public let pixelBuffer: CVPixelBuffer
    /// Monotonic id per capture stream, assigned by ScreenCapture to REAL frames (1...).
    /// A heartbeat resend reuses the id of the REAL frame whose pixels it duplicates — 0 only
    /// means "no real frame has ever arrived" (the resend never happens before one does).
    public let frameID: UInt64
    /// Real SCK presentation timestamp of this desktop state. `.invalid` for synthetic resends
    /// (the Producer stamps those from the host time clock at submit).
    public let capturePTS: CMTime
    /// Raw `SCStreamFrameInfo.displayTime` (0 = unavailable). ⚠️ NOT nanoseconds despite SCK's
    /// misleading name — the clock domain is undocumented, so the value is kept as OPAQUE TICKS.
    /// Do not mix with mach-ns without an explicit, verified conversion step.
    public let displayTimeTicks: UInt64
    /// FR120 (dirty-tile delta layer): the regions whose content changed, in output pixel space,
    /// straight from `SCStreamFrameInfo.dirtyRects`. Empty = unknown (treat as full-frame).
    /// Carried today, consumed by the future tile encoder — the capture seam won't need to change.
    public let dirtyRects: [CGRect]
    /// Callback arrival on the capture output queue (mach absolute ns).
    public let receivedHostNs: UInt64
    /// True for heartbeat resends (idle desktop: SCK delivers nothing, we re-submit the last
    /// buffer to keep the receiver painted). Never counted as new source content.
    public let isSynthetic: Bool

    public init(pixelBuffer: CVPixelBuffer, frameID: UInt64, capturePTS: CMTime,
                displayTimeTicks: UInt64, dirtyRects: [CGRect], receivedHostNs: UInt64,
                isSynthetic: Bool) {
        self.pixelBuffer = pixelBuffer
        self.frameID = frameID
        self.capturePTS = capturePTS
        self.displayTimeTicks = displayTimeTicks
        self.dirtyRects = dirtyRects
        self.receivedHostNs = receivedHostNs
        self.isSynthetic = isSynthetic
    }

    /// `capturePTS` in seconds (host-clock domain), or nil when invalid/synthetic.
    public var capturePTSSeconds: Double? {
        capturePTS.isNumeric ? CMTimeGetSeconds(capturePTS) : nil
    }
}

/// The identity of ONE encode submission, carried end-to-end: Producer → VideoToolbox → encoded
/// access unit → wire (VideoFrameMeta) → tablet decoder → present stats. Created by the Producer
/// per submission; the encoder's completion closure captures it, so NO global FIFO ordering
/// assumption is ever made (the old submittedFrames queue broke the moment >1 frame was in flight).
public struct FrameToken: Equatable, Sendable {
    /// The desktop state this AU encodes. For a synthetic heartbeat resend this is the id of the
    /// REAL frame being duplicated (the `isSynthetic` flag distinguishes the resend).
    public let sourceFrameID: UInt64
    /// Strictly increasing per encode submission, heartbeats included — two submissions are never
    /// indistinguishable, even when they resend the same source frame.
    public let accessUnitSeq: UInt64
    /// The PTS actually handed to VideoToolbox (seconds, host-clock domain, strictly increasing).
    public let submittedPTSSec: Double
    /// Low 32 bits of the submitted PTS in milliseconds — the wire field (VideoFrameMeta).
    public var captureTimeMs: UInt32 { UInt32(truncatingIfNeeded: UInt64(submittedPTSSec * 1000.0)) }
    /// True for heartbeat resends of previously captured content.
    public let isSynthetic: Bool

    public init(sourceFrameID: UInt64, accessUnitSeq: UInt64, submittedPTSSec: Double, isSynthetic: Bool) {
        self.sourceFrameID = sourceFrameID
        self.accessUnitSeq = accessUnitSeq
        self.submittedPTSSec = submittedPTSSec
        self.isSynthetic = isSynthetic
    }
}

/// One encoded access unit with its full identity — the Producer/HostConnection currency.
public struct EncodedAccessUnit {
    public let token: FrameToken
    /// Annex-B elementary stream (parameter sets prepended on keyframes), WITHOUT the wire meta
    /// prefix — the transport layer prepends VideoFrameMeta.
    public let data: Data
    public let isKeyframe: Bool
    /// Wall-clock bounds of the VT encode (mach absolute ns), for encode-latency accounting.
    public let encodeStartedNs: UInt64
    public let encodeCompletedNs: UInt64
}

/// Why a submitted frame never produced an access unit. Every submission ends in EXACTLY ONE
/// callback — `.encoded`, or `.dropped` with one of these reasons — so the pipeline's in-flight
/// accounting can never silently leak a frame.
public enum EncodeDropReason: String, Sendable {
    /// No compression session exists (encoder stopped between submit and encode).
    case noSession
    /// VTCompressionSessionEncodeFrame returned an error synchronously (the completion never runs).
    case rejectedSynchronously
    /// VideoToolbox reported the frame dropped (infoFlags contains .frameDropped).
    case encoderDropped
    /// The completion fired with status != noErr.
    case encodeFailed
    /// noErr but a nil sample buffer without the drop flag (RealTime + MaxFrameDelayCount:0 path).
    case noSampleBuffer
    /// The sample buffer failed complete Annex-B/NAL/keyframe validation; no partial AU was emitted.
    case annexBConversionFailed
}

/// The single per-submission outcome the encoder reports.
public enum EncodeOutcome {
    case encoded(EncodedAccessUnit)
    case dropped(FrameToken, EncodeDropReason)
}
