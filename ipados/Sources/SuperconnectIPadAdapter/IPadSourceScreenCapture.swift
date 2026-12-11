import CoreMedia
import ScreenCaptureKit

/// Xcode 27 imports SCStream without Sendable and the picker callback without actor isolation.
/// The filter is consumed synchronously; this immutable boundary transfers only prepared streams.
@available(iOS 27.0, *)
private final class IPadPreparedStreamTransfer: @unchecked Sendable {
    let stream: SCStream
    let replacing: SCStream?

    init(stream: SCStream, replacing: SCStream?) {
        self.stream = stream
        self.replacing = replacing
    }
}

/// Foreground iPad screen source selected exclusively through the system picker.
/// `stateLock` guards stream, generation, and handlers; samples arrive only on `outputQueue`.
@available(iOS 27.0, *)
public final class IPadSourceScreenCapture: NSObject, @unchecked Sendable,
    SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate
{
    private let captureWidth: Int
    private let captureHeight: Int
    private let outputQueue = DispatchQueue(label: "superconnect.ipad.capture")
    private let stateLock = NSLock()
    private var stream: SCStream?
    private var startGeneration: UInt64 = 0
    private var sampleHandler: ((CMSampleBuffer) -> Void)?
    private var errorHandler: ((Error) -> Void)?
    private var cancellationHandler: (() -> Void)?

    public var onSampleBuffer: ((CMSampleBuffer) -> Void)? {
        get { withState { sampleHandler } }
        set { withState { sampleHandler = newValue } }
    }

    public var onError: ((Error) -> Void)? {
        get { withState { errorHandler } }
        set { withState { errorHandler = newValue } }
    }

    public var onCancel: (() -> Void)? {
        get { withState { cancellationHandler } }
        set { withState { cancellationHandler = newValue } }
    }

    public init(width: Int32, height: Int32) {
        precondition(width > 0 && height > 0)
        captureWidth = Int(width)
        captureHeight = Int(height)
        super.init()
        let picker = SCContentSharingPicker.shared
        var configuration = picker.defaultConfiguration
        configuration.showsMicrophoneControl = false
        configuration.showsCameraControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
    }

    deinit {
        let picker = SCContentSharingPicker.shared
        picker.isActive = false
        picker.remove(self)
    }

    @MainActor
    public func presentSystemPicker() {
        SCContentSharingPicker.shared.present()
    }

    public func stop() async {
        let current = withState {
            startGeneration = nextGeneration(startGeneration)
            let value = stream
            stream = nil
            return value
        }
        try? await current?.stopCapture()
    }

    public func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didCancelFor stream: SCStream?
    ) {
        withState { cancellationHandler }?()
    }

    public func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        let generation = withState {
            startGeneration = nextGeneration(startGeneration)
            return startGeneration
        }
        let configuration = SCStreamConfiguration()
        configuration.width = captureWidth
        configuration.height = captureHeight
        configuration.capturesAudio = false
        configuration.excludesCurrentProcessAudio = true
        let created = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try created.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        } catch {
            publishStartError(error, generation: generation)
            return
        }
        let transfer = IPadPreparedStreamTransfer(stream: created, replacing: stream)
        Task { [weak self, transfer] in
            await self?.start(transfer, generation: generation)
        }
    }

    public func contentSharingPickerStartDidFailWithError(_ error: Error) {
        withState { errorHandler }?(error)
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid else { return }
        withState { sampleHandler }?(sampleBuffer)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        withState { errorHandler }?(error)
    }

    private func start(_ transfer: IPadPreparedStreamTransfer, generation: UInt64) async {
        let created = transfer.stream
        do {
            if let existing = transfer.replacing { try? await existing.stopCapture() }
            guard isCurrentStart(generation) else {
                try? await created.stopCapture()
                return
            }
            try await created.startCapture()
            let published = withState { () -> Bool in
                guard startGeneration == generation else { return false }
                stream = created
                return true
            }
            if !published {
                try? await created.stopCapture()
            }
        } catch {
            if !isCurrentStart(generation) {
                try? await created.stopCapture()
            }
            publishStartError(error, generation: generation)
        }
    }

    private func publishStartError(_ error: Error, generation: UInt64) {
        let handler = withState { () -> ((Error) -> Void)? in
            guard startGeneration == generation else { return nil }
            return errorHandler
        }
        handler?(error)
    }

    private func isCurrentStart(_ generation: UInt64) -> Bool {
        withState { startGeneration == generation }
    }

    private func nextGeneration(_ value: UInt64) -> UInt64 {
        value == UInt64.max ? 1 : value + 1
    }

    private func withState<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }
}
