import CoreGraphics
import CoreMedia
import CoreVideo
import XCTest
@testable import SuperconnectProducer

final class ProducerLifecycleTests: XCTestCase {
    private final class FakeSource: DisplayCaptureSource {
        let displayID: CGDirectDisplayID = 42
        func backingPixelSize() -> (width: Int, height: Int) { (64, 64) }
        func bounds() -> CGRect { CGRect(x: 0, y: 0, width: 64, height: 64) }
    }

    private final class ControlledCapture: ProducerCaptureDriver {
        private let lock = NSLock()
        private var frameCallback: ((CapturedFrame) -> Void)?
        private var errorCallback: ((String) -> Void)?
        private var starts = 0
        private var stops = 0
        private var disconnectedBeforeStop = false

        var onFrame: ((CapturedFrame) -> Void)? {
            get { withLock { frameCallback } }
            set { withLock { frameCallback = newValue } }
        }
        var onError: ((String) -> Void)? {
            get { withLock { errorCallback } }
            set { withLock { errorCallback = newValue } }
        }
        var startCount: Int { withLock { starts } }
        var stopCount: Int { withLock { stops } }
        var callbacksWereDisconnectedBeforeStop: Bool { withLock { disconnectedBeforeStop } }

        func start() async throws { withLock { starts += 1 } }
        func stop() async {
            withLock {
                stops += 1
                disconnectedBeforeStop = frameCallback == nil && errorCallback == nil
            }
        }

        func savedCallbacks() -> (((CapturedFrame) -> Void)?, ((String) -> Void)?) {
            withLock { (frameCallback, errorCallback) }
        }

        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }

    private final class ControlledHeartbeat: ProducerHeartbeatDriver {
        private let handler: () -> Void
        private(set) var cancelCount = 0

        init(handler: @escaping () -> Void) { self.handler = handler }
        func fire() { handler() }
        func cancel() { cancelCount += 1 }
    }

    private final class HeartbeatStore {
        let queueKey = DispatchSpecificKey<UInt8>()
        var values: [ControlledHeartbeat] = []
    }

    private final class ControlledEncoder: ProducerEncoderDriver {
        var onOutcome: ((EncodeOutcome) -> Void)?
        var onError: ((String) -> Void)?
        let usesHardwareEncoder: Bool? = true
        let encoderID: String? = "controlled"
        let configurationWarnings: [String] = []
        private(set) var startCount = 0
        private(set) var stopCount = 0
        private(set) var tokens: [FrameToken] = []
        private(set) var encodedOnOwnerQueue = false
        private(set) var stoppedOnOwnerQueue = false
        var queueKey: DispatchSpecificKey<UInt8>?
        var onStop: (() -> Void)?

        func start() throws { startCount += 1 }
        func encode(_ pixelBuffer: CVPixelBuffer, token: FrameToken, forceKeyframe: Bool) {
            if let queueKey { encodedOnOwnerQueue = DispatchQueue.getSpecific(key: queueKey) == 1 }
            tokens.append(token)
        }
        func stop() {
            if let queueKey { stoppedOnOwnerQueue = DispatchQueue.getSpecific(key: queueKey) == 1 }
            stopCount += 1
            onStop?()
        }
        func setBitrate(_ bps: Int) {}

        func complete(_ outcome: EncodeOutcome) { onOutcome?(outcome) }
        func fail(_ message: String) { onError?(message) }
    }

    private func makeFrame(id: UInt64) throws -> CapturedFrame {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            64,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            nil,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw NSError(domain: "ProducerLifecycleTests", code: Int(status))
        }
        return CapturedFrame(
            pixelBuffer: pixelBuffer,
            frameID: id,
            capturePTS: .invalid,
            displayTimeTicks: 0,
            dirtyRects: [],
            receivedHostNs: DispatchTime.now().uptimeNanoseconds,
            isSynthetic: false
        )
    }

    private func encodedOutcome(for token: FrameToken) -> EncodeOutcome {
        .encoded(EncodedAccessUnit(
            token: token,
            data: Data([0, 0, 0, 1, 0x65]),
            isKeyframe: true,
            encodeStartedNs: 10,
            encodeCompletedNs: 20
        ))
    }

    private func makeProducer(
        capture: ControlledCapture,
        encoders: [ControlledEncoder],
        heartbeats: HeartbeatStore
    ) -> Producer {
        var remainingEncoders = encoders
        encoders.forEach { $0.queueKey = heartbeats.queueKey }
        return Producer(
            captureSource: FakeSource(),
            captureDriver: capture,
            encoderFactory: { _ in remainingEncoders.removeFirst() },
            heartbeatFactory: { queue, handler in
                queue.setSpecific(key: heartbeats.queueKey, value: 1)
                let heartbeat = ControlledHeartbeat(handler: handler)
                heartbeats.values.append(heartbeat)
                return heartbeat
            }
        )
    }

    /// Break caught: stop races a queued capture/heartbeat/VT outcome, then the old outcome pumps
    /// the pending frame or escapes through onError/onEncoded after teardown.
    func testStopSuppressesInterleavedCaptureHeartbeatAndEncoderCallbacks() async throws {
        let capture = ControlledCapture()
        let encoder = ControlledEncoder()
        let heartbeats = HeartbeatStore()
        let producer = makeProducer(capture: capture, encoders: [encoder], heartbeats: heartbeats)
        var businessErrors: [String] = []
        var encodedCount = 0
        producer.onError = { businessErrors.append($0) }
        producer.onEncoded = { _ in encodedCount += 1 }

        try await producer.start()
        XCTAssertEqual(heartbeats.values.count, 1)
        let oldHeartbeat = heartbeats.values[0]
        let oldCallbacks = capture.savedCallbacks()
        oldCallbacks.0?(try makeFrame(id: 1))
        _ = producer.metricsSnapshot() // encodeQueue barrier
        XCTAssertEqual(encoder.tokens.map(\.sourceFrameID), [1])

        oldCallbacks.0?(try makeFrame(id: 2)) // pending while frame 1 is in flight
        _ = producer.metricsSnapshot()
        businessErrors.removeAll() // discard the expected one-shot encoder info message
        let interleavedFrame = try makeFrame(id: 3)

        encoder.onStop = {
            oldCallbacks.0?(interleavedFrame)
            oldHeartbeat.fire()
            encoder.fail("late drain error")
            encoder.complete(self.encodedOutcome(for: encoder.tokens[0]))
        }
        await producer.stop()

        XCTAssertNil(capture.onFrame)
        XCTAssertNil(capture.onError)
        XCTAssertTrue(capture.callbacksWereDisconnectedBeforeStop)
        XCTAssertEqual(oldHeartbeat.cancelCount, 1)
        XCTAssertEqual(encoder.stopCount, 1)
        XCTAssertEqual(encoder.tokens.map(\.sourceFrameID), [1], "stop must not pump pending work")
        XCTAssertTrue(businessErrors.isEmpty, "drain-time encoder errors must not escape teardown")
        XCTAssertEqual(encodedCount, 0)

        oldCallbacks.0?(try makeFrame(id: 4))
        oldCallbacks.1?("late capture error")
        oldHeartbeat.fire()
        encoder.fail("late encoder error")
        encoder.complete(encodedOutcome(for: encoder.tokens[0]))
        _ = producer.metricsSnapshot()

        XCTAssertEqual(encoder.tokens.map(\.sourceFrameID), [1])
        XCTAssertTrue(businessErrors.isEmpty)
        XCTAssertEqual(encodedCount, 0)
    }

    /// Break caught: two callers stopping the same producer cancel/drain the queue-owned resources
    /// twice or one caller returns while the other still permits business callbacks.
    func testConcurrentAndRepeatedStopDrainsEncoderAndHeartbeatOnce() async throws {
        let capture = ControlledCapture()
        let encoder = ControlledEncoder()
        let heartbeats = HeartbeatStore()
        let producer = makeProducer(capture: capture, encoders: [encoder], heartbeats: heartbeats)

        try await producer.start()
        capture.onFrame?(try makeFrame(id: 1))
        _ = producer.metricsSnapshot()

        async let first: Void = producer.stop()
        async let second: Void = producer.stop()
        _ = await (first, second)
        await producer.stop()

        XCTAssertEqual(encoder.stopCount, 1)
        XCTAssertEqual(heartbeats.values.first?.cancelCount, 1)
        XCTAssertTrue(encoder.encodedOnOwnerQueue)
        XCTAssertTrue(encoder.stoppedOnOwnerQueue, "encoder.stop must run on the encode owner queue")
    }

    /// Break caught: a delayed callback retained by generation N clears `encoding` and pumps work
    /// after the same producer has entered generation N+1.
    func testOldGenerationCallbacksCannotMutateRestartedProducer() async throws {
        let capture = ControlledCapture()
        let firstEncoder = ControlledEncoder()
        let secondEncoder = ControlledEncoder()
        let heartbeats = HeartbeatStore()
        let producer = makeProducer(
            capture: capture,
            encoders: [firstEncoder, secondEncoder],
            heartbeats: heartbeats
        )
        var businessErrors: [String] = []
        producer.onError = { businessErrors.append($0) }

        try await producer.start()
        let firstCallbacks = capture.savedCallbacks()
        firstCallbacks.0?(try makeFrame(id: 1))
        _ = producer.metricsSnapshot()
        let firstToken = try XCTUnwrap(firstEncoder.tokens.first)
        await producer.stop()

        try await producer.start()
        let secondCallbacks = capture.savedCallbacks()
        secondCallbacks.0?(try makeFrame(id: 2))
        _ = producer.metricsSnapshot()
        XCTAssertEqual(secondEncoder.tokens.map(\.sourceFrameID), [2])
        businessErrors.removeAll()

        firstCallbacks.0?(try makeFrame(id: 3))
        firstCallbacks.1?("old capture error")
        heartbeats.values[0].fire()
        firstEncoder.fail("old encoder error")
        firstEncoder.complete(.dropped(firstToken, .encoderDropped))
        _ = producer.metricsSnapshot()

        XCTAssertEqual(secondEncoder.tokens.map(\.sourceFrameID), [2])
        XCTAssertTrue(businessErrors.isEmpty)

        secondEncoder.complete(.dropped(secondEncoder.tokens[0], .encoderDropped))
        await producer.stop()
    }
}
