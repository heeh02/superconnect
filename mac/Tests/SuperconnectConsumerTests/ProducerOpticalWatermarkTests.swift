import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import XCTest
@testable import SuperconnectProducer

final class ProducerOpticalWatermarkTests: XCTestCase {
    private final class Source: DisplayCaptureSource {
        let displayID: CGDirectDisplayID = 71
        func backingPixelSize() -> (width: Int, height: Int) { (320, 192) }
        func bounds() -> CGRect { CGRect(x: 0, y: 0, width: 320, height: 192) }
    }

    private final class Capture: ProducerCaptureDriver {
        var onFrame: ((CapturedFrame) -> Void)?
        var onError: ((String) -> Void)?
        private(set) var startCount = 0
        private(set) var stopCount = 0

        func start() async throws { startCount += 1 }
        func stop() async { stopCount += 1 }
    }

    private final class Encoder: ProducerEncoderDriver {
        var onOutcome: ((EncodeOutcome) -> Void)?
        var onError: ((String) -> Void)?
        let usesHardwareEncoder: Bool? = true
        let encoderID: String? = "optical-test"
        let configurationWarnings: [String] = []
        private(set) var buffers: [CVPixelBuffer] = []
        private(set) var tokens: [FrameToken] = []
        private(set) var startCount = 0
        private(set) var stopCount = 0

        func start() throws { startCount += 1 }
        func encode(_ pixelBuffer: CVPixelBuffer, token: FrameToken, forceKeyframe: Bool) {
            buffers.append(pixelBuffer)
            tokens.append(token)
        }
        func stop() { stopCount += 1 }
        func setBitrate(_ bps: Int) {}

        func releaseLast() {
            guard let token = tokens.last else { return }
            onOutcome?(.dropped(token, .encoderDropped))
        }
    }

    private final class Heartbeat: ProducerHeartbeatDriver {
        let handler: () -> Void
        private(set) var cancelled = false

        init(handler: @escaping () -> Void) { self.handler = handler }
        func fire() { handler() }
        func cancel() { cancelled = true }
    }

    private final class DriverStore {
        let encoder: Encoder
        private(set) var encoderFactoryCount = 0
        private(set) var heartbeats: [Heartbeat] = []

        init(encoder: Encoder = Encoder()) { self.encoder = encoder }

        func makeEncoder(_ configuration: ProducerEncoderConfiguration) -> ProducerEncoderDriver {
            encoderFactoryCount += 1
            return encoder
        }

        func makeHeartbeat(queue: DispatchQueue, handler: @escaping () -> Void) -> ProducerHeartbeatDriver {
            let heartbeat = Heartbeat(handler: handler)
            heartbeats.append(heartbeat)
            return heartbeat
        }
    }

    func testProducerBurnsRecoverablePayloadBeforePassingExactBufferToEncoder() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 44)
        var errors: [String] = []
        producer.onError = { errors.append($0) }
        try await producer.start()
        errors.removeAll() // discard the one-shot encoder diagnostic after the first frame below

        let frame = try makeFrame(id: 12)
        let before = bytes(frame.pixelBuffer)
        capture.onFrame?(frame)
        _ = producer.metricsSnapshot()

        XCTAssertEqual(store.encoder.buffers.count, 1)
        let encodedBuffer = try XCTUnwrap(store.encoder.buffers.first)
        XCTAssertTrue(encodedBuffer === frame.pixelBuffer)
        XCTAssertNotEqual(before, bytes(encodedBuffer))
        let payload = try XCTUnwrap(OpticalWatermarkPixelObserver.decode(from: encodedBuffer))
        XCTAssertEqual(payload.contract, "superconnect.frame-watermark.v1")
        XCTAssertEqual(payload.sessionIDHashHex, String(repeating: "4d", count: 32))
        XCTAssertEqual(payload.generation, 44)
        XCTAssertEqual(payload.sourceFrameID, 12)
        XCTAssertGreaterThan(payload.senderMonotonicUs, 0)
        XCTAssertEqual(store.encoder.tokens.map(\.sourceFrameID), [12])

        store.encoder.releaseLast()
        await producer.stop()
    }

    func testUnsupportedHDRNeverBuildsOrCallsEncoderAndLeavesPixelsUntouched() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 45)
        var errors: [String] = []
        producer.onError = { errors.append($0) }
        try await producer.start()

        let frame = try makeFrame(
            id: 1,
            format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        )
        fill(frame.pixelBuffer, seed: 31)
        let before = bytes(frame.pixelBuffer)
        capture.onFrame?(frame)
        _ = producer.metricsSnapshot()

        XCTAssertEqual(store.encoderFactoryCount, 0)
        XCTAssertTrue(store.encoder.buffers.isEmpty)
        XCTAssertEqual(before, bytes(frame.pixelBuffer))
        XCTAssertTrue(errors.contains { $0.contains("fatal: optical evidence watermark") && $0.contains("x420") })
        await producer.stop()
    }

    func testRegressedSourceFrameNeverReachesEncoderOrMutatesSecondBuffer() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 46)
        var errors: [String] = []
        producer.onError = { errors.append($0) }
        try await producer.start()

        capture.onFrame?(try makeFrame(id: 9))
        _ = producer.metricsSnapshot()
        store.encoder.releaseLast()
        _ = producer.metricsSnapshot()
        errors.removeAll()

        let regressed = try makeFrame(id: 8)
        fill(regressed.pixelBuffer, seed: 53)
        let before = bytes(regressed.pixelBuffer)
        capture.onFrame?(regressed)
        _ = producer.metricsSnapshot()

        XCTAssertEqual(store.encoder.tokens.map(\.sourceFrameID), [9])
        XCTAssertEqual(before, bytes(regressed.pixelBuffer))
        XCTAssertTrue(errors.contains { $0.contains("source frame id did not increase") })
        await producer.stop()
    }

    func testSyntheticHeartbeatCannotReuseWatermarkIdentity() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 47)
        var errors: [String] = []
        producer.onError = { errors.append($0) }
        try await producer.start()

        capture.onFrame?(try makeFrame(id: 1))
        _ = producer.metricsSnapshot()
        store.encoder.releaseLast()
        _ = producer.metricsSnapshot()
        errors.removeAll()

        producer.encodeQueue.sync { producer.lastEncodeNs = 0 }
        try XCTUnwrap(store.heartbeats.first).fire()
        _ = producer.metricsSnapshot()

        XCTAssertEqual(store.encoder.tokens.map(\.sourceFrameID), [1])
        XCTAssertTrue(errors.contains { $0.contains("synthetic frame") })
        await producer.stop()
    }

    func testStoppedGenerationCallbackCannotBurnPixels() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 48)
        try await producer.start()
        let oldCallback = try XCTUnwrap(capture.onFrame)
        await producer.stop()

        let late = try makeFrame(id: 1)
        fill(late.pixelBuffer, seed: 61)
        let before = bytes(late.pixelBuffer)
        oldCallback(late)
        _ = producer.metricsSnapshot()

        XCTAssertEqual(before, bytes(late.pixelBuffer))
        XCTAssertTrue(store.encoder.buffers.isEmpty)
        XCTAssertNil(OpticalWatermarkPixelObserver.decode(from: late.pixelBuffer))
    }

    func testEvidenceConfigurationCannotBeReusedAcrossProducerRestart() async throws {
        let capture = Capture()
        let store = DriverStore()
        let producer = try makeProducer(capture: capture, store: store, evidenceGeneration: 49)
        try await producer.start()
        await producer.stop()

        do {
            try await producer.start()
            XCTFail("an evidence identity must be single-use")
        } catch {
            XCTAssertEqual(error as? OpticalWatermarkError, .configurationAlreadyConsumed)
        }
        XCTAssertEqual(capture.startCount, 1)
    }

    private func makeProducer(
        capture: Capture,
        store: DriverStore,
        evidenceGeneration: UInt64
    ) throws -> Producer {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: String(repeating: "4d", count: 32),
            generation: evidenceGeneration
        )
        return Producer(
            captureSource: Source(),
            captureDriver: capture,
            opticalEvidenceSession: configuration,
            encoderFactory: store.makeEncoder,
            heartbeatFactory: store.makeHeartbeat
        )
    }

    private func makeFrame(
        id: UInt64,
        format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    ) throws -> CapturedFrame {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            320,
            192,
            format,
            attributes,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "ProducerOpticalWatermarkTests", code: Int(status))
        }
        fill(buffer, seed: UInt8(truncatingIfNeeded: id))
        return CapturedFrame(
            pixelBuffer: buffer,
            frameID: id,
            capturePTS: CMTime(value: CMTimeValue(id), timescale: 60),
            displayTimeTicks: id,
            dirtyRects: [],
            receivedHostNs: DispatchTime.now().uptimeNanoseconds,
            isSynthetic: false
        )
    }

    private func fill(_ buffer: CVPixelBuffer, seed: UInt8) {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                * CVPixelBufferGetHeightOfPlane(buffer, plane)
            for index in 0..<count {
                base.storeBytes(of: seed &+ UInt8(truncatingIfNeeded: index), toByteOffset: index, as: UInt8.self)
            }
        }
    }

    private func bytes(_ buffer: CVPixelBuffer) -> Data {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        var data = Data()
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            data.append(
                base.assumingMemoryBound(to: UInt8.self),
                count: CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                    * CVPixelBufferGetHeightOfPlane(buffer, plane)
            )
        }
        return data
    }
}
