import XCTest
import CoreVideo
@testable import SuperconnectPrivateReverseSink
import SuperconnectProducer
import SuperconnectCore

/// The full Mac-receiver media path, end to end and on-Mac: encode → wire-frame with the SAME FrameCodec
/// the host uses → de-frame with FrameDecoder → decode → pixels. Proves the new decoder composes correctly
/// with the existing, conformance-tested wire framing — and, by splitting each frame's wire bytes across
/// two `push`es, that partial-frame reassembly feeds the decoder intact. No device, no Session/composition.
final class ReceivePipelineTests: XCTestCase {

    func testFramedReceivePipeline() throws {
        let width = 320, height = 240
        let encoder = VideoEncoder(width: width, height: height, fps: 30,
                                   bitrate: 4_000_000, codec: .h264)
        let decoder = VideoDecoder(codec: .h264)
        let frameDecoder = FrameDecoder()

        let decoded = expectation(description: "decoded a framed frame")
        decoded.assertForOverFulfill = false
        var decodedW = 0, decodedH = 0
        decoder.onDecoded = { frame in
            decodedW = CVPixelBufferGetWidth(frame.pixelBuffer)
            decodedH = CVPixelBufferGetHeight(frame.pixelBuffer)
            decoded.fulfill()
        }
        decoder.onError = { XCTFail("decoder error: \($0)") }
        encoder.onError = { XCTFail("encoder error: \($0)") }

        encoder.onOutcome = { outcome in
            guard case .encoded(let au) = outcome else { return }
            // Host side: wrap the Annex-B access unit as a VIDEO channel frame on the wire.
            let flags: FrameFlags = au.isKeyframe ? .keyframe : []
            let wire = FrameCodec.encode(channel: .video, flags: flags, payload: au.data)
            // Receiver side: feed the wire bytes in TWO chunks to exercise partial-frame reassembly.
            let mid = max(1, wire.count / 2)
            do {
                for chunk in [Data(wire.prefix(mid)), Data(wire.suffix(from: mid))] {
                    let frames = try frameDecoder.push(chunk)
                    for f in frames where f.channel == Channel.video.rawValue {
                        let identity = VideoAccessUnitIdentity(
                            generation: 1,
                            sourceFrameID: 1,
                            presentationTimeStamp: .zero
                        )
                        XCTAssertEqual(decoder.submit(.init(
                            data: f.payload,
                            isAnchor: (f.flags & FrameFlags.keyframe.rawValue) != 0,
                            identity: identity
                        )), .accepted(identity))
                    }
                }
            } catch { XCTFail("frame de-frame error: \(error)") }
        }

        try startRoundTripEncoderOrSkip(encoder)
        let pb = try VideoDecoderTests.makeBGRAPixelBuffer(width: width, height: height)
        encoder.encode(pb, token: FrameToken(sourceFrameID: 1, accessUnitSeq: 1, submittedPTSSec: 0,
                                             isSynthetic: false), forceKeyframe: true)

        wait(for: [decoded], timeout: 10)
        encoder.stop()
        XCTAssertEqual(decodedW, width, "framed→deframed→decoded width should survive the round-trip")
        XCTAssertEqual(decodedH, height)
    }
}
