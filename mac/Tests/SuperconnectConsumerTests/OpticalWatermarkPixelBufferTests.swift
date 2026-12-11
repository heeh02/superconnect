import CoreVideo
import Foundation
import XCTest
@testable import SuperconnectProducer
@testable import SuperconnectPrivateReverseSink

final class OpticalWatermarkPixelBufferTests: XCTestCase {
    private let sessionHash = String(repeating: "ab", count: 32)

    func testTypedConfigurationRequiresCanonicalSha256AndNonzeroGeneration() throws {
        XCTAssertThrowsError(
            try OpticalWatermarkSessionConfiguration(sessionIDHashHex: "abc", generation: 1)
        )
        XCTAssertThrowsError(
            try OpticalWatermarkSessionConfiguration(
                sessionIDHashHex: String(repeating: "AB", count: 32), generation: 1)
        )
        XCTAssertThrowsError(
            try OpticalWatermarkSessionConfiguration(sessionIDHashHex: sessionHash, generation: 0)
        )

        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 91
        )
        XCTAssertEqual(configuration.sessionIDHashHex, sessionHash)
        XCTAssertEqual(configuration.generation, 91)
    }

    func testDisabledStageIsByteIdenticalAndKeepsBufferIdentity() throws {
        let buffer = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(buffer, seed: 37)
        let before = bytes(buffer)
        let stage = OpticalWatermarkPreEncodeStage(configuration: nil)

        try stage.begin(ownerGeneration: 1)
        let result = try stage.apply(
            to: buffer,
            sourceFrameID: 1,
            senderMonotonicUs: 1_000,
            isSynthetic: false,
            ownerGeneration: 1
        )

        XCTAssertEqual(result, .disabled)
        XCTAssertEqual(before, bytes(buffer))
        XCTAssertNil(OpticalWatermarkPixelObserver.decode(from: buffer))
    }

    func testEnabledStageBurnsRecoverablePayloadIntoSame420fBuffer() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 92
        )
        let buffer = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(buffer, seed: 19)
        let before = bytes(buffer)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)

        try stage.begin(ownerGeneration: 17)
        let result = try stage.apply(
            to: buffer,
            sourceFrameID: 123,
            senderMonotonicUs: 4_567_890,
            isSynthetic: false,
            ownerGeneration: 17
        )

        guard case .applied(let output, let payload) = result else {
            return XCTFail("expected an applied watermark")
        }
        XCTAssertTrue(output === buffer, "the exact mutated buffer must enter VideoToolbox")
        XCTAssertNotEqual(before, bytes(buffer), "evidence mode must change real pixels")
        XCTAssertEqual(payload.contract, "superconnect.frame-watermark.v1")
        XCTAssertEqual(payload.sessionIDHashHex, sessionHash)
        XCTAssertEqual(payload.generation, 92)
        XCTAssertEqual(payload.sourceFrameID, 123)
        XCTAssertEqual(payload.senderMonotonicUs, 4_567_890)
        XCTAssertEqual(OpticalWatermarkPixelObserver.decode(from: buffer), payload)
    }

    func testHDRX420FailsClosedWithoutTouchingPixels() throws {
        try assertUnsupportedFormat(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
    }

    func testBGRAFailsClosedWithoutTouchingPixels() throws {
        try assertUnsupportedFormat(kCVPixelFormatType_32BGRA)
    }

    func testVideoRange420vFailsClosedWithoutTouchingPixels() throws {
        try assertUnsupportedFormat(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    func testTooSmall420fFailsClosedWithoutTouchingPixels() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 93
        )
        let buffer = try makePixelBuffer(
            width: 160,
            height: 96,
            format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        )
        fill(buffer, seed: 7)
        let before = bytes(buffer)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 1)

        XCTAssertThrowsError(
            try stage.apply(
                to: buffer,
                sourceFrameID: 1,
                senderMonotonicUs: 10,
                isSynthetic: false,
                ownerGeneration: 1
            )
        ) { error in
            XCTAssertEqual(
                error as? OpticalWatermarkError,
                .frameTooSmall(width: 160, height: 96)
            )
        }
        XCTAssertEqual(before, bytes(buffer))
    }

    func testNonIOSurface420fFailsClosedInsteadOfCopying() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 93
        )
        let buffer = try makePixelBuffer(
            format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            iosurface: false
        )
        fill(buffer, seed: 17)
        let before = bytes(buffer)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 1)

        XCTAssertThrowsError(
            try stage.apply(
                to: buffer,
                sourceFrameID: 1,
                senderMonotonicUs: 10,
                isSynthetic: false,
                ownerGeneration: 1
            )
        ) { error in
            XCTAssertEqual(error as? OpticalWatermarkError, .unsupportedPixelLayout)
        }
        XCTAssertEqual(before, bytes(buffer))
    }

    func testRegressedFrameAndClockFailBeforeAnyPixelMutation() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 94
        )
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 7)
        let first = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        _ = try stage.apply(
            to: first,
            sourceFrameID: 9,
            senderMonotonicUs: 200,
            isSynthetic: false,
            ownerGeneration: 7
        )

        let regressedFrame = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(regressedFrame, seed: 23)
        let frameBefore = bytes(regressedFrame)
        XCTAssertThrowsError(
            try stage.apply(
                to: regressedFrame,
                sourceFrameID: 9,
                senderMonotonicUs: 201,
                isSynthetic: false,
                ownerGeneration: 7
            )
        ) { error in
            XCTAssertEqual(
                error as? OpticalWatermarkError,
                .sourceFrameIDNotIncreasing(previous: 9, current: 9)
            )
        }
        XCTAssertEqual(frameBefore, bytes(regressedFrame))

        let regressedClock = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(regressedClock, seed: 29)
        let clockBefore = bytes(regressedClock)
        XCTAssertThrowsError(
            try stage.apply(
                to: regressedClock,
                sourceFrameID: 10,
                senderMonotonicUs: 200,
                isSynthetic: false,
                ownerGeneration: 7
            )
        ) { error in
            XCTAssertEqual(
                error as? OpticalWatermarkError,
                .senderMonotonicTimeNotIncreasing(previous: 200, current: 200)
            )
        }
        XCTAssertEqual(clockBefore, bytes(regressedClock))
    }

    func testSyntheticOldGenerationAndStoppedStageFailBeforeMutation() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 95
        )
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 70)

        try assertRejectedWithoutMutation(stage: stage, ownerGeneration: 69) { error in
            XCTAssertEqual(
                error as? OpticalWatermarkError,
                .ownerGenerationMismatch(expected: 70, actual: 69)
            )
        }
        let synthetic = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(synthetic, seed: 43)
        let syntheticBefore = bytes(synthetic)
        XCTAssertThrowsError(
            try stage.apply(
                to: synthetic,
                sourceFrameID: 1,
                senderMonotonicUs: 100,
                isSynthetic: true,
                ownerGeneration: 70
            )
        ) { error in
            XCTAssertEqual(error as? OpticalWatermarkError, .syntheticFrameUnsupported)
        }
        XCTAssertEqual(syntheticBefore, bytes(synthetic))

        stage.stop(ownerGeneration: 70)
        try assertRejectedWithoutMutation(stage: stage, ownerGeneration: 70) { error in
            XCTAssertEqual(error as? OpticalWatermarkError, .inactive)
        }
        XCTAssertThrowsError(try stage.begin(ownerGeneration: 71)) { error in
            XCTAssertEqual(error as? OpticalWatermarkError, .configurationAlreadyConsumed)
        }
    }

    func testObserverRejectsOnePayloadBitCorruptedPastMajority() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 96
        )
        let buffer = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 1)
        _ = try stage.apply(
            to: buffer,
            sourceFrameID: 2,
            senderMonotonicUs: 300,
            isSynthetic: false,
            ownerGeneration: 1
        )
        XCTAssertNotNil(OpticalWatermarkPixelObserver.decode(from: buffer))

        OpticalWatermarkPixelObserver.corruptPayloadBitForTesting(0, copies: 2, in: buffer)
        XCTAssertNil(OpticalWatermarkPixelObserver.decode(from: buffer), "CRC must reject corrupted payload")
    }

    func testH264EncodeDecodeRoundTripKeepsPayloadRecoverableFromDecodedPixels() throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 98
        )
        let input = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(input, seed: 71)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 3)
        let applied = try stage.apply(
            to: input,
            sourceFrameID: 5,
            senderMonotonicUs: 800,
            isSynthetic: false,
            ownerGeneration: 3
        )
        guard case .applied(_, let expectedPayload) = applied else {
            return XCTFail("expected applied watermark")
        }

        let encoder = VideoEncoder(
            width: 320,
            height: 192,
            fps: 30,
            bitrate: 12_000_000,
            codec: .h264
        )
        let decoder = VideoDecoder(codec: .h264)
        try startRoundTripEncoderOrSkip(encoder)
        let decoded = expectation(description: "decoded optical grid")
        var recovered: OpticalWatermarkPayload?
        decoder.onDecoded = { frame in
            recovered = OpticalWatermarkPixelObserver.decode(from: frame.pixelBuffer)
            decoded.fulfill()
        }
        decoder.onError = { XCTFail("decoder error: \($0)") }
        encoder.onError = { XCTFail("encoder error: \($0)") }
        encoder.onOutcome = { outcome in
            switch outcome {
            case .encoded(let accessUnit):
                decoder.decode(accessUnit.data, isKeyframe: accessUnit.isKeyframe)
            case .dropped(_, let reason):
                XCTFail("watermarked frame dropped: \(reason)")
                decoded.fulfill()
            }
        }
        encoder.encode(
            input,
            token: FrameToken(
                sourceFrameID: 5,
                accessUnitSeq: 1,
                submittedPTSSec: 1,
                isSynthetic: false
            ),
            forceKeyframe: true
        )
        wait(for: [decoded], timeout: 10)
        encoder.stop()
        XCTAssertEqual(recovered, expectedPayload)
    }

    private func assertUnsupportedFormat(_ format: OSType) throws {
        let configuration = try OpticalWatermarkSessionConfiguration(
            sessionIDHashHex: sessionHash,
            generation: 97
        )
        let buffer = try makePixelBuffer(format: format)
        fill(buffer, seed: 11)
        let before = bytes(buffer)
        let stage = OpticalWatermarkPreEncodeStage(configuration: configuration)
        try stage.begin(ownerGeneration: 2)

        XCTAssertThrowsError(
            try stage.apply(
                to: buffer,
                sourceFrameID: 1,
                senderMonotonicUs: 1,
                isSynthetic: false,
                ownerGeneration: 2
            )
        ) { error in
            XCTAssertEqual(error as? OpticalWatermarkError, .unsupportedPixelFormat(format))
        }
        XCTAssertEqual(before, bytes(buffer))
    }

    private func assertRejectedWithoutMutation(
        stage: OpticalWatermarkPreEncodeStage,
        ownerGeneration: UInt64,
        verify: (Error) -> Void
    ) throws {
        let buffer = try makePixelBuffer(format: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        fill(buffer, seed: 41)
        let before = bytes(buffer)
        XCTAssertThrowsError(
            try stage.apply(
                to: buffer,
                sourceFrameID: 1,
                senderMonotonicUs: 100,
                isSynthetic: false,
                ownerGeneration: ownerGeneration
            )
        ) { error in
            verify(error)
        }
        XCTAssertEqual(before, bytes(buffer))
    }

    private func makePixelBuffer(
        width: Int = 320,
        height: Int = 192,
        format: OSType,
        iosurface: Bool = true
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: CFDictionary? = iosurface ? [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary : nil
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            format,
            attributes,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "OpticalWatermarkPixelBufferTests", code: Int(status))
        }
        return buffer
    }

    private func fill(_ buffer: CVPixelBuffer, seed: UInt8) {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if CVPixelBufferIsPlanar(buffer) {
            for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
                let byteCount = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                    * CVPixelBufferGetHeightOfPlane(buffer, plane)
                for index in 0..<byteCount {
                    base.storeBytes(of: seed &+ UInt8(truncatingIfNeeded: index), toByteOffset: index, as: UInt8.self)
                }
            }
        } else if let base = CVPixelBufferGetBaseAddress(buffer) {
            let byteCount = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
            for index in 0..<byteCount {
                base.storeBytes(of: seed &+ UInt8(truncatingIfNeeded: index), toByteOffset: index, as: UInt8.self)
            }
        }
    }

    private func bytes(_ buffer: CVPixelBuffer) -> Data {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        var result = Data()
        if CVPixelBufferIsPlanar(buffer) {
            for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
                result.append(
                    base.assumingMemoryBound(to: UInt8.self),
                    count: CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                        * CVPixelBufferGetHeightOfPlane(buffer, plane)
                )
            }
        } else if let base = CVPixelBufferGetBaseAddress(buffer) {
            result.append(
                base.assumingMemoryBound(to: UInt8.self),
                count: CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
            )
        }
        return result
    }
}
