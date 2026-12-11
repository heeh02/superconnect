import AVFoundation
import CoreMedia
import UIKit

@available(iOS 27.0, *)
@MainActor
private final class IPadModernVideoRenderer {
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let receiver: AVSampleBufferVideoRenderer.Receiver

    init(renderer: AVSampleBufferVideoRenderer) {
        receiver = synchronizer.sampleBufferReceiver(adding: renderer)
        synchronizer.rate = 1.0
    }

    func enqueue(_ sampleBuffer: sending CMSampleBuffer) -> Bool {
        let ready = CMReadySampleBuffer(unsafeBuffer: sampleBuffer)
        switch receiver.enqueueImmediately(ready) {
        case .enqueued: return true
        case .cancelledDueToFlushRequiredToResume:
            receiver.flush(); return false
        case .enqueuedWithDecodeFailures, .cancelledDueToFlush, .cancelledDueToError:
            return false
        @unknown default: return false
        }
    }

    func flush() {
        receiver.flush()
        Task { await receiver.flush(removingDisplayedImage: true) }
    }
}

/// Low-buffer receiver surface for already-decoded video samples.
@MainActor
public final class IPadReceiverDisplayView: UIView {
    private var modernRenderer: AnyObject?

    public override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    private var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }

    @discardableResult
    public func enqueue(_ sampleBuffer: sending CMSampleBuffer) -> Bool {
        guard sampleBuffer.isValid else { return false }
        Self.markForImmediateDisplay(sampleBuffer)
        if #available(iOS 27.0, *) {
            return modern().enqueue(sampleBuffer)
        }
        return enqueueLegacy(sampleBuffer)
    }

    @available(iOS, introduced: 17.0, obsoleted: 27.0)
    private func enqueueLegacy(_ sampleBuffer: CMSampleBuffer) -> Bool {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            return false
        }
        renderer.enqueue(sampleBuffer)
        if renderer.status == .failed {
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            return false
        }
        return true
    }

    public func flush() {
        if #available(iOS 27.0, *) {
            modern().flush()
        } else {
            displayLayer.sampleBufferRenderer.flush(
                removingDisplayedImage: true, completionHandler: nil)
        }
    }

    @available(iOS 27.0, *)
    private func modern() -> IPadModernVideoRenderer {
        if let value = modernRenderer as? IPadModernVideoRenderer { return value }
        let value = IPadModernVideoRenderer(renderer: displayLayer.sampleBufferRenderer)
        modernRenderer = value
        return value
    }

    private static func markForImmediateDisplay(_ sampleBuffer: CMSampleBuffer) {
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
