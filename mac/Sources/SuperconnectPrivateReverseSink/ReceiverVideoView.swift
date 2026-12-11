import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import SuperconnectCore

public enum ReceiverVideoRenderResult: Equatable {
    case submitted
    case invalidPixelBuffer
    case formatDescriptionFailure(OSStatus)
    case sampleBufferFailure(OSStatus)
}

@MainActor
protocol ReceiverDecodedFrameRendering: AnyObject {
    func render(_ frame: DecodedVideoFrame) -> ReceiverVideoRenderResult
    func flush()
}

/// AppKit surface for already-decoded receiver frames.
///
/// The primary `render(_:)` path wraps a `CVPixelBuffer` in an uncompressed `CMSampleBuffer` and lets
/// `AVSampleBufferDisplayLayer` present it. It never receives the compressed AU, so VideoToolbox is the
/// sole decoder. `enqueue(_:)` is retained only for callers of the original compressed-sample API.
@MainActor
public final class ReceiverVideoView: NSView, ReceiverDecodedFrameRendering {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pending: [CMSampleBuffer] = []
    private var requesting = false
    private var contentSize = CGSize.zero
    private var pointerIsDown = false
    private var lastPointerPoint: (x: Float, y: Float)?
    private var windowObservers = [NSObjectProtocol]()
    private static let maxPending = 3
    private(set) var flushCountForTesting = 0

    /// The compact internal mirror installs these callbacks only after its explicit policy gate
    /// opens. Standard receiver preview remains view-only because this defaults to false.
    public var interactiveInputEnabled = false
    public var onInputEvent: ((InputEvent) -> Void)?
    public var onInputReset: ((String) -> Void)?
    /// The local AppKit input driver is the installed callback pair on the caller-owned view. A
    /// Rust ownership effect never counts as installation; the service may only acknowledge the
    /// driver after this native seam is actually wired.
    public var nativeInputDriverReady: Bool {
        onInputEvent != nil && onInputReset != nil
    }
    /// SwiftUI has no observable property for the last decoded buffer. This callback lets the
    /// compact mirror invalidate its gate when the decoder presents a new geometry or flushes it.
    public var onGeometryChanged: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer = displayLayer
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resetInteractiveInput(reason: "window_changed")
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll(keepingCapacity: true)
        guard let window else { return }
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetInteractiveInput(reason: "focus_lost") }
        }
        windowObservers.append(observer)
    }

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }

    public var isHealthy: Bool { displayLayer.status != .failed }

    /// Submit a decoded image for immediate display. Success means a render call was accepted, not that
    /// the panel scanned it out; this class exposes no trustworthy presentation callback.
    public func render(_ frame: DecodedVideoFrame) -> ReceiverVideoRenderResult {
        let imageBuffer = frame.pixelBuffer
        let width = CVPixelBufferGetWidth(imageBuffer)
        let height = CVPixelBufferGetHeight(imageBuffer)
        guard width > 0, height > 0 else { return .invalidPixelBuffer }
        let nextContentSize = CGSize(width: width, height: height)
        let geometryChanged = contentSize != nextContentSize
        if geometryChanged, contentSize != .zero, pointerIsDown {
            resetInteractiveInput(reason: "geometry_changed")
        }

        var formatDescription: CMVideoFormatDescription?
        var status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: imageBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard status == noErr, let formatDescription else {
            return .formatDescriptionFailure(status)
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: frame.identity.presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: imageBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else {
            return .sampleBufferFailure(status)
        }
        contentSize = nextContentSize
        if geometryChanged { onGeometryChanged?() }
        enqueue(sampleBuffer)
        return .submitted
    }

    /// Compatibility surface for an already-created sample. New receiver media code calls `render(_:)`.
    public func enqueue(_ sampleBuffer: CMSampleBuffer) {
        if displayLayer.status == .failed {
            displayLayer.flush()
            pending.removeAll(keepingCapacity: true)
        }
        Self.tagDisplayImmediately(sampleBuffer)
        pending.append(sampleBuffer)
        if pending.count > Self.maxPending {
            pending.removeFirst(pending.count - Self.maxPending)
        }
        drain()
    }

    private func drain() {
        while displayLayer.isReadyForMoreMediaData, !pending.isEmpty {
            displayLayer.enqueue(pending.removeFirst())
        }
        if pending.isEmpty {
            if requesting {
                displayLayer.stopRequestingMediaData()
                requesting = false
            }
            return
        }
        if !requesting {
            requesting = true
            displayLayer.requestMediaDataWhenReady(on: .main) { [weak self] in
                MainActor.assumeIsolated { self?.drain() }
            }
        }
    }

    public func flush() {
        resetInteractiveInput(reason: "geometry_invalid")
        flushCountForTesting += 1
        let hadContent = contentSize != .zero
        contentSize = .zero
        if hadContent { onGeometryChanged?() }
        pending.removeAll(keepingCapacity: true)
        if requesting {
            displayLayer.stopRequestingMediaData()
            requesting = false
        }
        // `flush()` only discards queued samples. Owner/session replacement must also remove the
        // image currently held by AVSampleBufferDisplayLayer, otherwise a retired peer remains
        // visible while the shared surface waits for the next owner's IDR.
        displayLayer.flushAndRemoveImage()
    }

    /// Enables/disables the native pointer seam without changing receiver Session state. Disabling
    /// always clears the peer-side ownership before the next event can be admitted.
    public func setInteractiveInputEnabled(_ enabled: Bool) {
        guard interactiveInputEnabled != enabled else { return }
        interactiveInputEnabled = enabled
        if !enabled { resetInteractiveInput(reason: "interactive_disabled") }
    }

    /// Fullscreen is a view-only presentation of this decoded surface. Clear the compact AppKit
    /// callbacks when it takes over so stale pointer events cannot reach the old UI gate or lease.
    public func disableInteractiveInput() {
        setInteractiveInputEnabled(false)
        onInputEvent = nil
        onInputReset = nil
        onGeometryChanged = nil
    }

    public var presentedGeometryValid: Bool {
        contentRect(in: bounds) != nil
    }

    /// True only after a decoded buffer with the advertised video-config dimensions was accepted
    /// by this view. During a same-session geometry transition this stays false, so pointer input
    /// cannot target the previous phone coordinate space.
    public func renderedContentMatches(width: UInt32, height: UInt32) -> Bool {
        guard width >= 16, height >= 16 else { return false }
        return contentSize == CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    /// Actual decoded-content rectangle after aspect-fit letterboxing. Both render and input use
    /// this same geometry; black bars never become synthetic phone coordinates.
    public func contentRect(in bounds: CGRect) -> CGRect? {
        Self.aspectFitRect(
            contentSize: contentSize,
            bounds: bounds
        )
    }

    public override func mouseDown(with event: NSEvent) {
        guard window?.isKeyWindow == true,
              emitPointer(type: .touchDown, buttons: .primary, event: event) else { return }
        pointerIsDown = true
        _ = window?.makeFirstResponder(self)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard window?.isKeyWindow == true, pointerIsDown else { return }
        _ = emitPointer(type: .touchMove, buttons: .primary, event: event, allowOutside: true)
    }

    public override func mouseUp(with event: NSEvent) {
        guard pointerIsDown else { return }
        let emitted = emitPointer(type: .touchUp, buttons: [], event: event, allowOutside: true)
        pointerIsDown = false
        if !emitted { onInputReset?("geometry_invalid") }
        lastPointerPoint = nil
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard window?.isKeyWindow == true,
              emitPointer(type: .touchDown, buttons: .secondary, event: event) else { return }
        pointerIsDown = true
        _ = window?.makeFirstResponder(self)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        guard window?.isKeyWindow == true, pointerIsDown else { return }
        _ = emitPointer(type: .touchMove, buttons: .secondary, event: event, allowOutside: true)
    }

    public override func rightMouseUp(with event: NSEvent) {
        guard pointerIsDown else { return }
        let emitted = emitPointer(type: .touchUp, buttons: [], event: event, allowOutside: true)
        pointerIsDown = false
        if !emitted { onInputReset?("geometry_invalid") }
        lastPointerPoint = nil
    }

    public override func scrollWheel(with event: NSEvent) {
        guard window?.isKeyWindow == true,
              interactiveInputEnabled,
              let point = normalizedPoint(event.locationInWindow, clampToContent: false) else { return }
        onInputEvent?(.init(
            type: InputType.scroll.rawValue,
            tool: InputTool.mouse.rawValue,
            timestampMs: Self.monotonicMilliseconds(),
            x: point.x,
            y: point.y,
            scrollX: Float(event.scrollingDeltaX),
            scrollY: Float(event.scrollingDeltaY),
            pointerId: 1
        ))
    }

    public override func resignFirstResponder() -> Bool {
        resetInteractiveInput(reason: "focus_lost")
        return super.resignFirstResponder()
    }

    private func emitPointer(
        type: InputType,
        buttons: InputButtons,
        event: NSEvent,
        allowOutside: Bool = false
    ) -> Bool {
        guard window?.isKeyWindow == true,
              interactiveInputEnabled,
              let point = normalizedPoint(event.locationInWindow, clampToContent: allowOutside)
        else { return false }
        lastPointerPoint = point
        onInputEvent?(.init(
            type: type.rawValue,
            tool: InputTool.mouse.rawValue,
            buttons: buttons.rawValue,
            timestampMs: Self.monotonicMilliseconds(),
            x: point.x,
            y: point.y,
            pressure: Float(min(1, max(0, event.pressure))),
            pointerId: 1
        ))
        return true
    }

    private func normalizedPoint(
        _ windowPoint: NSPoint,
        clampToContent: Bool
    ) -> (x: Float, y: Float)? {
        guard let content = contentRect(in: bounds) else { return nil }
        let converted = convert(windowPoint, from: nil)
        guard content.width > 0, content.height > 0 else { return nil }
        let point: NSPoint
        if clampToContent {
            point = NSPoint(
                x: min(content.maxX, max(content.minX, converted.x)),
                y: min(content.maxY, max(content.minY, converted.y))
            )
        } else {
            guard content.contains(converted) else { return nil }
            point = converted
        }
        return (
            x: Float((point.x - content.minX) / content.width),
            y: Float(1 - (point.y - content.minY) / content.height)
        )
    }

    private func resetInteractiveInput(reason: String) {
        guard pointerIsDown || interactiveInputEnabled else { return }
        pointerIsDown = false
        lastPointerPoint = nil
        onInputReset?(reason)
    }

    private static func monotonicMilliseconds() -> UInt64 {
        max(1, DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    private static func aspectFitRect(contentSize: CGSize, bounds: CGRect) -> CGRect? {
        guard contentSize.width >= 16, contentSize.height >= 16,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / contentSize.width, bounds.height / contentSize.height)
        guard scale.isFinite, scale > 0 else { return nil }
        let size = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private static func tagDisplayImmediately(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: true
        ), CFArrayGetCount(attachments) > 0 else { return }
        let dictionary = unsafeBitCast(
            CFArrayGetValueAtIndex(attachments, 0),
            to: CFMutableDictionary.self
        )
        CFDictionarySetValue(
            dictionary,
            Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
            Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
        )
    }
}
