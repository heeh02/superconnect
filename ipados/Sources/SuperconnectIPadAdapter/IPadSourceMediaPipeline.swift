import CoreMedia
import Foundation

/// Owns ScreenCaptureKit sample admission and VideoToolbox encoding before handing encoded units
/// to the canonical source-session consumer.
@available(iOS 27.0, *)
public final class IPadSourceMediaPipeline: @unchecked Sendable {
    public typealias EncodedUnitHandler = @Sendable (IPadSourceEncodedUnit) -> Void
    public typealias ErrorHandler = @Sendable (Error) -> Void
    public typealias CancellationHandler = @Sendable () -> Void

    private enum State {
        case idle
        case awaitingPicker
        case capturing
        case stopping
        case terminal
    }

    private let capture: IPadSourceScreenCapture
    private let encoder: IPadSourceH264Encoder
    private let stateQueue = DispatchQueue(label: "superconnect.ipad.source.pipeline")
    private let handlerLock = NSLock()
    private var state = State.idle
    private var nextOperationID: UInt64 = 0
    private var activeOperationID: UInt64?
    private var encodedUnitHandler: EncodedUnitHandler?
    private var errorHandler: ErrorHandler?
    private var cancellationHandler: CancellationHandler?

    public var onEncodedUnit: EncodedUnitHandler? {
        get {
            handlerLock.lock()
            defer { handlerLock.unlock() }
            return encodedUnitHandler
        }
        set {
            handlerLock.lock()
            encodedUnitHandler = newValue
            handlerLock.unlock()
        }
    }

    public var onError: ErrorHandler? {
        get {
            handlerLock.lock()
            defer { handlerLock.unlock() }
            return errorHandler
        }
        set {
            handlerLock.lock()
            errorHandler = newValue
            handlerLock.unlock()
        }
    }

    public var onCancel: CancellationHandler? {
        get {
            handlerLock.lock()
            defer { handlerLock.unlock() }
            return cancellationHandler
        }
        set {
            handlerLock.lock()
            cancellationHandler = newValue
            handlerLock.unlock()
        }
    }

    public init(
        width: Int32,
        height: Int32,
        frameRate: Int32 = 60,
        bitrate: Int32 = 8_000_000,
        capture: IPadSourceScreenCapture? = nil
    ) {
        let resolvedCapture = capture ?? IPadSourceScreenCapture(width: width, height: height)
        self.capture = resolvedCapture
        self.encoder = IPadSourceH264Encoder(
            width: width,
            height: height,
            frameRate: frameRate,
            bitrate: bitrate
        )
        resolvedCapture.onSampleBuffer = { [weak self] sampleBuffer in
            self?.capture(sampleBuffer)
        }
        resolvedCapture.onError = { [weak self] error in
            self?.captureFailed(error)
        }
        resolvedCapture.onCancel = { [weak self] in
            self?.captureCancelled()
        }
        encoder.onOutput = { [weak self] result in
            self?.encoderCompleted(result)
        }
    }

    deinit {
        terminate()
    }

    /// The only pipeline entry that may present the system capture picker.
    /// It is intended to be called directly from an explicit user action.
    @MainActor
    public func userDidRequestCapture() {
        let operationID = stateQueue.sync { () -> UInt64? in
            guard state == .idle else { return nil }
            nextOperationID = nextOperationID == UInt64.max ? 1 : nextOperationID + 1
            activeOperationID = nextOperationID
            state = .awaitingPicker
            return nextOperationID
        }
        guard let operationID else { return }
        let encoder = self.encoder
        Task.detached(priority: .userInitiated) { [weak self, encoder] in
            do {
                try encoder.start()
                await MainActor.run {
                    self?.startSucceeded(operationID: operationID)
                }
            } catch {
                let message = String(describing: error)
                await MainActor.run {
                    self?.startFailed(operationID: operationID, message: message)
                }
            }
        }
    }

    public func requestKeyframe() {
        encoder.requestKeyframe()
    }

    public func stop() {
        stopToIdle(onlyIfAwaitingPicker: false)
    }

    public func terminal() {
        terminate()
    }

    private func capture(_ sampleBuffer: CMSampleBuffer) {
        let accepted = stateQueue.sync { () -> Bool in
            guard state == .awaitingPicker || state == .capturing else { return false }
            state = .capturing
            return true
        }
        guard accepted else { return }
        encoder.encode(sampleBuffer: sampleBuffer)
    }

    private func captureFailed(_ error: Error) {
        fail(error)
    }

    @MainActor
    private func startSucceeded(operationID: UInt64) {
        let decision = stateQueue.sync { () -> (shouldPresent: Bool, shouldStop: Bool) in
            guard state == .awaitingPicker, activeOperationID == operationID else {
                return (false, activeOperationID == nil)
            }
            return (true, false)
        }
        if decision.shouldStop {
            scheduleEncoderStop()
        } else if decision.shouldPresent {
            capture.presentSystemPicker()
        }
    }

    private func scheduleEncoderStop() {
        let encoder = self.encoder
        Task.detached(priority: .userInitiated) {
            encoder.stop()
        }
    }

    @MainActor
    private func startFailed(operationID: UInt64, message: String) {
        let isCurrent = stateQueue.sync { () -> Bool in
            guard state == .awaitingPicker, activeOperationID == operationID else {
                return false
            }
            state = .idle
            activeOperationID = nil
            return true
        }
        guard isCurrent else {
            if stateQueue.sync(execute: { activeOperationID == nil }) {
                scheduleEncoderStop()
            }
            return
        }
        fail(NSError(
            domain: "superconnect.ipad.source",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        ))
    }

    private func captureCancelled() {
        guard stopToIdle(onlyIfAwaitingPicker: true) else { return }
        handlerLock.lock()
        let handler = cancellationHandler
        handlerLock.unlock()
        handler?()
    }

    private func encoderCompleted(
        _ result: Result<IPadSourceEncodedUnit, IPadSourceH264EncoderError>
    ) {
        switch result {
        case .success(let unit):
            handlerLock.lock()
            let handler = encodedUnitHandler
            handlerLock.unlock()
            handler?(unit)
        case .failure(let error):
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        handlerLock.lock()
        let handler = errorHandler
        handlerLock.unlock()
        handler?(error)
        terminate()
    }

    @discardableResult
    private func stopToIdle(onlyIfAwaitingPicker: Bool) -> Bool {
        let shouldStop = stateQueue.sync { () -> Bool in
            if onlyIfAwaitingPicker {
                guard state == .awaitingPicker else { return false }
            } else {
                guard state != .terminal, state != .stopping else { return false }
            }
            state = .stopping
            activeOperationID = nil
            return true
        }
        guard shouldStop else { return false }
        let capture = self.capture
        let encoder = self.encoder
        Task { [weak self, capture, encoder] in
            await capture.stop()
            encoder.stop()
            guard let self else { return }
            self.stateQueue.async {
                guard self.state == .stopping else { return }
                self.state = .idle
            }
        }
        return true
    }

    private func terminate() {
        let shouldTerminate = stateQueue.sync { () -> Bool in
            guard state != .terminal else { return false }
            state = .terminal
            activeOperationID = nil
            return true
        }
        guard shouldTerminate else { return }
        capture.onSampleBuffer = nil
        capture.onError = nil
        capture.onCancel = nil
        encoder.onOutput = nil
        let capture = self.capture
        let encoder = self.encoder
        Task { [capture, encoder] in
            await capture.stop()
            encoder.stop()
        }
    }
}
