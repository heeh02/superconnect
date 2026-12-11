import XCTest
import AppKit
import CoreVideo
import CoreMedia
@testable import SuperconnectPrivateReverseSink
import SuperconnectProducer

/// Producer→Consumer codec round-trip: prove the consumer `VideoDecoder` is a correct inverse of the
/// producer `VideoEncoder` WITHOUT a tablet or a device — encode a synthetic frame, feed the Annex-B
/// straight into the decoder, and assert a decoded pixel buffer of the right size comes out. This is the
/// "testable in isolation against a loopback" gate from the symmetric-roles design (P1, Tier 1).
final class VideoDecoderTests: XCTestCase {

    // MARK: - Pure Annex-B parser (deterministic, no VideoToolbox)

    func testAnnexBSplit4ByteStartCodes() {
        // Two NALs delimited by 4-byte start codes, with a leading start code.
        let data = Data([0,0,0,1, 0x67, 0xAA, 0xBB, 0,0,0,1, 0x68, 0xCC])
        let nals = VideoDecoder.splitAnnexB(data)
        XCTAssertEqual(nals.count, 2)
        XCTAssertEqual(nals[0], [0x67, 0xAA, 0xBB])
        XCTAssertEqual(nals[1], [0x68, 0xCC])
    }

    func testAnnexBSplitMixed3And4Byte() {
        // 3-byte start code then a 4-byte one — both must be recognized.
        let data = Data([0,0,1, 0x67, 0x01, 0,0,0,1, 0x65, 0x02, 0x03])
        let nals = VideoDecoder.splitAnnexB(data)
        XCTAssertEqual(nals.count, 2)
        XCTAssertEqual(nals[0], [0x67, 0x01])
        XCTAssertEqual(nals[1], [0x65, 0x02, 0x03])
    }

    func testAnnexBSplitEmptyOrNoStartCode() {
        XCTAssertTrue(VideoDecoder.splitAnnexB(Data()).isEmpty)
        XCTAssertTrue(VideoDecoder.splitAnnexB(Data([0x01, 0x02, 0x03])).isEmpty)
    }

    // MARK: - Full encode → decode round-trip (VideoToolbox)

    func testH264RoundTrip() throws { try roundTrip(codec: .h264) }
    func testHEVCRoundTrip() throws { try roundTrip(codec: .hevc) }

    private func roundTrip(codec: VideoCodec) throws {
        let width = 320, height = 240
        let encoder = VideoEncoder(width: width, height: height, fps: 30,
                                   bitrate: 4_000_000, codec: codec)
        let decoder = VideoDecoder(codec: ConsumerCodec.from(codec.rawValue))

        try startRoundTripEncoderOrSkip(encoder)
        let decoded = expectation(description: "decoded a frame (\(codec.rawValue))")
        decoded.assertForOverFulfill = false
        var decodedW = 0, decodedH = 0
        var decoderError: String?

        decoder.onDecoded = { frame in
            decodedW = CVPixelBufferGetWidth(frame.pixelBuffer)
            decodedH = CVPixelBufferGetHeight(frame.pixelBuffer)
            decoded.fulfill()
        }
        decoder.onError = { decoderError = $0 }
        encoder.onError = { XCTFail("encoder error: \($0)") }
        encoder.onOutcome = { outcome in
            guard case .encoded(let au) = outcome else { return }
            XCTAssertFalse(au.data.isEmpty, "encoder emitted empty Annex-B")
            decoder.decode(au.data, isKeyframe: au.isKeyframe)
        }

        let pb = try Self.makeBGRAPixelBuffer(width: width, height: height)
        // Force a keyframe so the parameter sets are prepended — the decoder needs them to init.
        encoder.encode(pb, token: FrameToken(sourceFrameID: 1, accessUnitSeq: 1, submittedPTSSec: 0,
                                             isSynthetic: false), forceKeyframe: true)

        wait(for: [decoded], timeout: 10)
        encoder.stop()

        XCTAssertNil(decoderError, "decoder error: \(decoderError ?? "")")
        XCTAssertEqual(decodedW, width, "decoded width should match the encoded width")
        XCTAssertEqual(decodedH, height, "decoded height should match the encoded height")
    }

    // MARK: - Robustness: delta frame before any keyframe

    /// Joining a stream mid-GOP (a delta frame arrives before any keyframe carrying the parameter sets) must
    /// be a clean no-op — no decode, no error, no crash — until the next keyframe initializes the decoder.
    func testDeltaBeforeKeyframeIsSilentlyDropped() {
        let decoder = VideoDecoder(codec: .h264)
        var decoded = 0
        var errored = false
        decoder.onDecoded = { _ in decoded += 1 }
        decoder.onError = { _ in errored = true }
        // A plausible delta access unit (NAL type 1 = non-IDR slice) with NO SPS/PPS, fed as a keyframe-less
        // unit. The decoder has no format description yet → it must drop it quietly.
        let delta = Data([0,0,0,1, 0x41, 0x9A, 0xBB, 0xCC])
        decoder.decode(delta, isKeyframe: false)
        XCTAssertEqual(decoded, 0, "no frame should decode before a keyframe initializes the decoder")
        XCTAssertFalse(errored, "a pre-keyframe delta is expected, not an error")
    }

    // MARK: - Multi-frame stream (keyframe + delta frames)

    /// A real stream is one keyframe (carries the parameter sets) followed by many DELTA frames that carry
    /// no parameter sets and reference the keyframe. Assert the decoder decodes a whole short sequence —
    /// i.e. it caches the format description from the keyframe and keeps decoding deltas against it.
    func testMultiFrameStreamDecodes() throws {
        let width = 320, height = 240
        let encoder = VideoEncoder(width: width, height: height, fps: 30,
                                   bitrate: 4_000_000, codec: .h264)
        let decoder = VideoDecoder(codec: .h264)

        try startRoundTripEncoderOrSkip(encoder)
        let gotThree = expectation(description: "decoded at least 3 frames of the stream")
        gotThree.assertForOverFulfill = false
        var decodedCount = 0
        decoder.onDecoded = { _ in
            decodedCount += 1
            if decodedCount == 3 { gotThree.fulfill() }
        }
        decoder.onError = { XCTFail("decoder error: \($0)") }
        encoder.onError = { XCTFail("encoder error: \($0)") }
        encoder.onOutcome = { outcome in
            guard case .encoded(let au) = outcome else { return }
            decoder.decode(au.data, isKeyframe: au.isKeyframe)
        }

        // 6 frames: frame 0 forced keyframe, 1–5 deltas. Vary the content per frame so the encoder produces
        // real (non-skip) deltas.
        for i in 0..<6 {
            let pb = try Self.makeBGRAPixelBuffer(width: width, height: height, shift: i * 17)
            encoder.encode(pb, token: FrameToken(sourceFrameID: UInt64(i + 1), accessUnitSeq: UInt64(i + 1),
                                                 submittedPTSSec: Double(i) / 30.0, isSynthetic: false),
                           forceKeyframe: i == 0)
        }
        wait(for: [gotThree], timeout: 10)
        encoder.stop()
        XCTAssertGreaterThanOrEqual(decodedCount, 3, "keyframe + delta frames should decode")
    }

    // MARK: - Display surface accepts decoded frames

    @MainActor
    func testDisplayViewAcceptsDecodedFrames() throws {
        let width = 320, height = 240
        let encoder = VideoEncoder(width: width, height: height, fps: 30,
                                   bitrate: 4_000_000, codec: .h264)
        let decoder = VideoDecoder(codec: .h264)
        let view = ReceiverVideoView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        try startRoundTripEncoderOrSkip(encoder)
        let displayed = expectation(description: "view enqueued a decoded frame")
        displayed.assertForOverFulfill = false
        // Decode callbacks land off the main thread; AppKit view mutation must hop to main. The view
        // receives decoded pixels, not the compressed AU, so the frame is decoded exactly once.
        decoder.onDecoded = { frame in
            DispatchQueue.main.async {
                XCTAssertEqual(view.render(frame), .submitted)
                displayed.fulfill()
            }
        }
        decoder.onError = { XCTFail("decoder error: \($0)") }
        encoder.onError = { XCTFail("encoder error: \($0)") }
        encoder.onOutcome = { outcome in
            guard case .encoded(let au) = outcome else { return }
            decoder.decode(au.data, isKeyframe: au.isKeyframe)
        }

        let pb = try Self.makeBGRAPixelBuffer(width: width, height: height)
        encoder.encode(pb, token: FrameToken(sourceFrameID: 1, accessUnitSeq: 1, submittedPTSSec: 0,
                                             isSynthetic: false), forceKeyframe: true)

        wait(for: [displayed], timeout: 10)
        encoder.stop()
        XCTAssertTrue(view.isHealthy, "display layer must not be in a failed state after a valid frame")
        XCTAssertTrue(view.renderedContentMatches(width: 320, height: 240))
        XCTAssertFalse(view.renderedContentMatches(width: 640, height: 480),
                       "a new video-config geometry must remain gated until its decoded buffer arrives")
    }

    @MainActor
    func testDisablingInteractiveInputClearsCompactCallbacks() {
        let view = ReceiverVideoView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        view.onInputEvent = { _ in }
        view.onInputReset = { _ in }
        view.onGeometryChanged = {}
        view.setInteractiveInputEnabled(true)

        view.disableInteractiveInput()

        XCTAssertFalse(view.interactiveInputEnabled)
        XCTAssertFalse(view.nativeInputDriverReady)
        XCTAssertNil(view.onInputEvent)
        XCTAssertNil(view.onInputReset)
        XCTAssertNil(view.onGeometryChanged)
    }

    // MARK: - Helpers

    /// An IOSurface-backed BGRA pixel buffer (VideoToolbox requires IOSurface backing) filled with a
    /// deterministic gradient so the encode actually has content.
    static func makeBGRAPixelBuffer(width: Int, height: Int, shift: Int = 0) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard status == kCVReturnSuccess, let buffer = pb else {
            throw NSError(domain: "test", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "CVPixelBufferCreate failed (\(status))"])
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let bpr = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    row[x*4 + 0] = UInt8((x + shift) & 0xFF)   // B (shift varies content per frame → real deltas)
                    row[x*4 + 1] = UInt8((y + shift) & 0xFF)   // G
                    row[x*4 + 2] = UInt8(128 + (shift & 0x3F)) // R
                    row[x*4 + 3] = 255                         // A
                }
            }
        }
        return buffer
    }
}
