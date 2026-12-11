import CoreVideo
import Foundation

/// Narrow OS-driver seams used by Producer. They deliberately expose only the lifecycle operations
/// Producer owns; ScreenCaptureKit and VideoToolbox objects never enter the lifecycle state machine.
protocol ProducerCaptureDriver: AnyObject {
    var onFrame: ((CapturedFrame) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    func start() async throws
    func stop() async
}

extension ScreenCapture: ProducerCaptureDriver {}

struct ProducerEncoderConfiguration {
    let width: Int
    let height: Int
    let fps: Int
    let bitrate: Int
    let codec: VideoCodec
    let hdr: Bool
    let lowLatency: Bool
}

protocol ProducerEncoderDriver: AnyObject {
    var onOutcome: ((EncodeOutcome) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var usesHardwareEncoder: Bool? { get }
    var encoderID: String? { get }
    var configurationWarnings: [String] { get }

    func start() throws
    func encode(_ pixelBuffer: CVPixelBuffer, token: FrameToken, forceKeyframe: Bool)
    /// Must synchronously emit every pending outcome before returning. VideoEncoder implements this
    /// with VTCompressionSessionCompleteFrames(.invalid), then invalidates the session.
    func stop()
    func setBitrate(_ bps: Int)
}

extension VideoEncoder: ProducerEncoderDriver {}

protocol ProducerHeartbeatDriver: AnyObject {
    func cancel()
}

final class DispatchProducerHeartbeat: ProducerHeartbeatDriver {
    private let timer: DispatchSourceTimer

    init(queue: DispatchQueue, handler: @escaping () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler(handler: handler)
        timer.resume()
    }

    func cancel() {
        timer.cancel()
    }
}
