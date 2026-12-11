@available(iOS 27.0, *)
public final class IPadSourceCaptureOwner: @unchecked Sendable {
    private let pipeline: IPadSourceMediaPipeline

    public init(
        width: Int32,
        height: Int32,
        frameRate: Int32 = 60,
        bitrate: Int32 = 8_000_000,
        capture: IPadSourceScreenCapture? = nil
    ) {
        pipeline = IPadSourceMediaPipeline(
            width: width,
            height: height,
            frameRate: frameRate,
            bitrate: bitrate,
            capture: capture
        )
    }

    public var onEncodedUnit: IPadSourceMediaPipeline.EncodedUnitHandler? {
        get { pipeline.onEncodedUnit }
        set { pipeline.onEncodedUnit = newValue }
    }

    public var onError: IPadSourceMediaPipeline.ErrorHandler? {
        get { pipeline.onError }
        set { pipeline.onError = newValue }
    }

    public var onCancel: IPadSourceMediaPipeline.CancellationHandler? {
        get { pipeline.onCancel }
        set { pipeline.onCancel = newValue }
    }

    /// UI code calls this after an explicit capture action; the owner never presents a picker itself.
    @MainActor
    public func userDidRequestCapture() {
        pipeline.userDidRequestCapture()
    }

    public func requestKeyframe() {
        pipeline.requestKeyframe()
    }

    public func stop() {
        pipeline.stop()
    }

    public func terminal() {
        pipeline.terminal()
    }
}
