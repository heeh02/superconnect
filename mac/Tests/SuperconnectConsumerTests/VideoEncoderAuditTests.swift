import XCTest
@testable import SuperconnectProducer

/// FR120 encoder audit: every real-time mode must REQUIRE the hardware encoder — with NO silent
/// software fallback (a creation failure now fails the stream loudly instead of landing on
/// 2880×1920 software HEVC) — and the selected encoder must be identifiable FROM THE LIVE SESSION,
/// so throughput experiments compare encoders, not just codec names.
final class VideoEncoderAuditTests: XCTestCase {
    private func startSession(codec: VideoCodec, lowLatency: Bool) throws -> VideoEncoder {
        let enc = VideoEncoder(width: 320, height: 192, fps: 60, bitrate: 8_000_000,
                               codec: codec, lowLatency: lowLatency)
        try enc.start()
        return enc
    }

    func testHardwareRequiredOnBothModes() throws {
        for codec in [VideoCodec.h264, .hevc] {
            for lowLatency in [false, true] {
                let enc = try startSession(codec: codec, lowLatency: lowLatency)
                defer { enc.stop() }
                // Creation succeeded → it succeeded WITH the requirement → hardware by contract.
                // (On a platform genuinely lacking HW encode, start() now throws instead.)
                XCTAssertEqual(enc.usesHardwareEncoder, true, "\(codec) ll=\(lowLatency)")
            }
        }
    }

    func testEncoderIDIsReported() throws {
        let enc = try startSession(codec: .hevc, lowLatency: false)
        defer { enc.stop() }
        XCTAssertNotNil(enc.encoderID)
        XCTAssertFalse(enc.encoderID?.isEmpty ?? true)
    }

    /// FrameIdentityV1: a submission that the encoder completes must surface EXACTLY ONE outcome
    /// carrying the SAME token — this is the guarantee the Producer's latch and drop accounting
    /// stand on (no FIFO ordering assumption).
    func testOutcomeCarriesSubmissionToken() throws {
        let enc = try startSession(codec: .hevc, lowLatency: false)
        defer { enc.stop() }
        let exp = expectation(description: "one outcome")
        var outcomes: [EncodeOutcome] = []
        enc.onOutcome = { outcome in
            outcomes.append(outcome)
            exp.fulfill()
        }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 320, 192, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            nil, &pb)
        XCTAssertNotNil(pb)
        let token = FrameToken(sourceFrameID: 42, accessUnitSeq: 7, submittedPTSSec: 100.0,
                               isSynthetic: false)
        enc.encode(pb!, token: token, forceKeyframe: true)
        wait(for: [exp], timeout: 5)
        XCTAssertEqual(outcomes.count, 1)
        switch outcomes[0] {
        case .encoded(let au):
            XCTAssertEqual(au.token, token)
            XCTAssertTrue(au.isKeyframe)
            XCTAssertFalse(au.data.isEmpty)
        case .dropped(let droppedToken, _):
            // A drop is acceptable on a constrained CI encoder — but it must still carry the SAME
            // token (identity is preserved either way; exactly-once is what the Producer stands on).
            XCTAssertEqual(droppedToken, token)
        }
    }
}
