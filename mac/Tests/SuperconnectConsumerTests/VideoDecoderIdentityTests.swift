import XCTest
import CoreMedia
import CoreVideo
@testable import SuperconnectPrivateReverseSink
import SuperconnectProducer

final class VideoDecoderIdentityTests: XCTestCase {
    func testDeltaBeforeAnchorReturnsTypedAwaitingAnchor() {
        let decoder = VideoDecoder(codec: .h264, generation: 3)
        let identity = VideoAccessUnitIdentity(
            generation: 3,
            sourceFrameID: 8,
            presentationTimeStamp: CMTime(value: 1, timescale: 60)
        )
        let result = decoder.submit(EncodedVideoAccessUnit(
            data: Data([0, 0, 0, 1, 0x41, 0x9A, 0xBB]),
            isAnchor: false,
            identity: identity
        ))
        XCTAssertEqual(result, .awaitingAnchor(identity))
    }

    func testPrimarySubmitRejectsInvalidIdentityAndMalformedAccessUnit() {
        let decoder = VideoDecoder(codec: .h264, generation: 4)
        let invalidIdentity = VideoAccessUnitIdentity(
            generation: 0, sourceFrameID: 1, presentationTimeStamp: .zero
        )
        XCTAssertEqual(decoder.submit(.init(
            data: Data([0, 0, 0, 1, 0x65]), isAnchor: true, identity: invalidIdentity
        )), .invalid(invalidIdentity, reason: .invalidIdentity))

        let identity = VideoAccessUnitIdentity(
            generation: 4, sourceFrameID: 2, presentationTimeStamp: .zero
        )
        XCTAssertEqual(decoder.submit(.init(
            data: Data([0x65, 0x01]), isAnchor: true, identity: identity
        )), .invalid(identity, reason: .malformedAnnexB))
    }

    func testH264IdentityRoundTripAndSingleDecode() throws {
        try roundTrip(codec: .h264)
    }

    func testHEVCIdentityRoundTripAndSingleDecode() throws {
        try roundTrip(codec: .hevc)
    }

    private func roundTrip(codec: VideoCodec) throws {
        let width = 320, height = 240
        let encoder = VideoEncoder(
            width: width, height: height, fps: 30, bitrate: 4_000_000, codec: codec
        )
        let decoder = VideoDecoder(codec: ConsumerCodec.from(codec.rawValue), generation: 17)
        let pts = CMTime(value: 7, timescale: 30)
        let identity = VideoAccessUnitIdentity(
            generation: 17, sourceFrameID: 81, presentationTimeStamp: pts
        )
        try startRoundTripEncoderOrSkip(encoder)
        let decoded = expectation(description: "typed decode \(codec.rawValue)")
        decoded.assertForOverFulfill = true
        var received: DecodedVideoFrame?
        var compatibilitySampleCount = 0
        decoder.onDecoded = { frame in
            received = frame
            decoded.fulfill()
        }
        decoder.onSampleBuffer = { _ in compatibilitySampleCount += 1 }
        decoder.onError = { XCTFail("decoder error: \($0)") }
        encoder.onError = { XCTFail("encoder error: \($0)") }
        encoder.onOutcome = { outcome in
            guard case .encoded(let accessUnit) = outcome else { return }
            XCTAssertEqual(decoder.submit(.init(
                data: accessUnit.data,
                isAnchor: accessUnit.isKeyframe,
                identity: identity
            )), .accepted(identity))
        }

        encoder.encode(
            try VideoDecoderTests.makeBGRAPixelBuffer(width: width, height: height),
            token: FrameToken(
                sourceFrameID: identity.sourceFrameID,
                accessUnitSeq: 1,
                submittedPTSSec: CMTimeGetSeconds(pts),
                isSynthetic: false
            ),
            forceKeyframe: true
        )
        wait(for: [decoded], timeout: 10)
        encoder.stop()

        XCTAssertEqual(received?.identity, identity)
        XCTAssertEqual(received.map { CVPixelBufferGetWidth($0.pixelBuffer) }, width)
        XCTAssertEqual(received.map { CVPixelBufferGetHeight($0.pixelBuffer) }, height)
        XCTAssertEqual(compatibilitySampleCount, 0,
                       "primary submit must not feed the compressed display/decode compatibility path")
    }
}
