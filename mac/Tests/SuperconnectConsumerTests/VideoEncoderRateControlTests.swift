import XCTest
@testable import SuperconnectProducer

final class VideoEncoderRateControlTests: XCTestCase {
    func testShortWindowLimitTracksLiveBitrate() {
        // 0.5s window (macOS 27/M5: H.264 IDR doesn't fit a 0.25s window → the rate controller
        // drops 100% of frames; widened with the UDP pacer + TCP-IDR guards in place).
        XCTAssertEqual(VideoEncoder.dataRateLimitBytes(for: 20_000_000), 1_250_000)
        XCTAssertEqual(VideoEncoder.dataRateLimitBytes(for: 50_000_000), 3_125_000)
        XCTAssertEqual(VideoEncoder.dataRateLimitBytes(for: 100_000_000), 6_250_000)
    }

    func testShortWindowLimitNeverBecomesZero() {
        XCTAssertEqual(VideoEncoder.dataRateLimitBytes(for: 0), 1)
        XCTAssertEqual(VideoEncoder.dataRateLimitBytes(for: -1), 1)
    }
}
