import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreGraphics

/// Captures a single display (by CGDirectDisplayID) via ScreenCaptureKit and
/// delivers encoder-ready, IOSurface-backed pixel buffers (420f / NV12) wrapped
/// in `CapturedFrame` (real PTS + displayTime + dirtyRects — the FR120 time contract).
public final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let displayID: CGDirectDisplayID
    private let width: Int
    private let height: Int
    private let fps: Int
    private let hdr: Bool
    private let outputQueue = DispatchQueue(label: "superconnect.capture.output")
    private let streamLock = NSLock()
    private var stream: SCStream?
    private var nextFrameID: UInt64 = 0
    private let callbackLock = NSLock()
    private var frameCallback: ((CapturedFrame) -> Void)?
    private var errorCallback: ((String) -> Void)?
    /// Diagnostic latch: log ONCE if a frame ever arrives without SCStreamFrameInfo.status (treated as
    /// .complete below). If a future macOS omits the key routinely we want it in the diag log, not a
    /// silently black stream (which requiring the key would risk).
    private var loggedMissingStatus = false

    /// Callback access crosses the SCK output queue and Producer teardown task. Copying under this
    /// lock removes the property data race; Producer's generation check handles a callback copied
    /// immediately before teardown clears the slot.
    public var onFrame: ((CapturedFrame) -> Void)? {
        get { withCallbackLock { frameCallback } }
        set { withCallbackLock { frameCallback = newValue } }
    }
    public var onError: ((String) -> Void)? {
        get { withCallbackLock { errorCallback } }
        set { withCallbackLock { errorCallback = newValue } }
    }

    public init(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int = 60, hdr: Bool = false) {
        self.displayID = displayID
        self.width = width
        self.height = height
        self.fps = fps
        self.hdr = hdr
    }

    private func withCallbackLock<T>(_ body: () -> T) -> T {
        callbackLock.lock()
        defer { callbackLock.unlock() }
        return body()
    }

    private func withStreamLock<T>(_ body: () -> T) -> T {
        streamLock.lock()
        defer { streamLock.unlock() }
        return body()
    }

    // MARK: - TCC (Screen Recording) permission

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Diagnostic: which display IDs ScreenCaptureKit currently exposes.
    public static func shareableDisplayIDs() async throws -> [CGDirectDisplayID] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        return content.displays.map { $0.displayID }
    }

    // MARK: - Lifecycle

    public func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            let available = content.displays.map { $0.displayID }
            throw NSError(domain: "superconnect.capture", code: 1, userInfo: [
                NSLocalizedDescriptionKey:
                    "display \(displayID) not found in SCShareableContent.displays (available: \(available))"
            ])
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        if hdr, #available(macOS 15.0, *) {
            // 10-bit HDR capture from the virtual display. PQ is used (not HLG): SCK was
            // verified to silently drop HLG tagging on this path while tagging PQ correctly.
            config.captureDynamicRange = .hdrLocalDisplay
            config.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange // 'x420', 10-bit
            config.colorSpaceName = CGColorSpace.itur_2100_PQ
        } else {
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange // '420f', encoder-ready
        }
        config.queueDepth = 3   // 3 = one filling / one ready / one slack: avoids SCK stalls while cutting worst-case in-ring buffering (~42ms→~25ms @120fps) vs the prior 5
        config.showsCursor = true

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        // Producer serializes start/stop completion. Publish this identity before SCK can deliver
        // its first output, then use it to reject queued output from a stopped/replaced stream.
        withStreamLock { self.stream = stream }
        do {
            try await stream.startCapture()
        } catch {
            withStreamLock {
                if self.stream === stream { self.stream = nil }
            }
            try? stream.removeStreamOutput(self, type: .screen)
            try? await stream.stopCapture()
            throw error
        }
    }

    public func stop() async {
        let stream = withStreamLock {
            let active = self.stream
            self.stream = nil
            return active
        }
        if let stream {
            try? await stream.stopCapture()
            try? stream.removeStreamOutput(self, type: .screen)
        }
    }

    /// Snapshot identity and callback together: an old output queued before stop must not pick up
    /// a newly installed callback after restart. No callback is invoked while either lock is held.
    private func callbacks(for stream: SCStream) -> (((CapturedFrame) -> Void)?, ((String) -> Void)?)? {
        withStreamLock {
            guard self.stream === stream else { return nil }
            return withCallbackLock { (frameCallback, errorCallback) }
        }
    }

    // MARK: - SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let callbacks = callbacks(for: stream) else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        // Only forward frames with new, complete pixel content. Per Apple, `.complete` is the ONLY
        // status carrying fresh pixels (.idle = nothing changed, .blank/.suspended = no content). A
        // MISSING status key is treated as complete (pre-Stage-0 behavior) but logged once — never
        // silently required, so an OS change can't black the stream without a trace.
        if let statusRaw = attachments?.first?[.status] as? Int {
            guard let status = SCFrameStatus(rawValue: statusRaw), status == .complete else { return }
        } else if !loggedMissingStatus {
            loggedMissingStatus = true
            callbacks.1?("capture note: SCStreamFrameInfo.status missing — treating frames as complete")
        }

        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        nextFrameID += 1
        let frame = CapturedFrame(
            pixelBuffer: pixelBuffer,
            frameID: nextFrameID,
            capturePTS: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            displayTimeTicks: Self.displayTimeTicks(from: attachments),
            dirtyRects: Self.dirtyRects(from: attachments),
            receivedHostNs: DispatchTime.now().uptimeNanoseconds,
            isSynthetic: false
        )
        callbacks.0?(frame)
    }

    /// `SCStreamFrameInfo.displayTime` as a raw integer (0 = unavailable). ⚠️ OPAQUE TICKS, NOT
    /// nanoseconds: the value's clock domain is undocumented, so consumers must not mix it with
    /// mach-ns without an explicit, verified conversion step.
    private static func displayTimeTicks(from attachments: [[SCStreamFrameInfo: Any]]?) -> UInt64 {
        guard let raw = attachments?.first?[.displayTime] else { return 0 }
        if let v = raw as? UInt64 { return v }
        if let v = raw as? NSNumber { return v.uint64Value }
        return 0
    }

    /// FR120: the changed regions of this frame in output pixel space (empty = unknown ⇒ full).
    /// `dirtyRects` may bridge as [CGRect] directly or as an array of CGRect dictionary
    /// representations — accept both; anything unreadable degrades to "unknown" (full-frame).
    private static func dirtyRects(from attachments: [[SCStreamFrameInfo: Any]]?) -> [CGRect] {
        guard let raw = attachments?.first?[.dirtyRects] else { return [] }
        if let rects = raw as? [CGRect] { return rects }
        if let dicts = raw as? [CFDictionary] {
            return dicts.compactMap { CGRect(dictionaryRepresentation: $0) }
        }
        return []
    }

    // MARK: - SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        callbacks(for: stream)?.1?(error.localizedDescription)
    }
}
