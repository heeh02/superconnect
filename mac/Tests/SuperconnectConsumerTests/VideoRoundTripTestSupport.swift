import Foundation
import XCTest
import SuperconnectProducer

/// Attempts a real VideoToolbox encoder. Sandboxed/virtualized CI hosts may deny every encoder with
/// `kVTVideoEncoderMalfunctionErr`; those hosts skip codec evidence unless the strict gate explicitly
/// sets `SC_REQUIRE_VT_ROUNDTRIP=1`. A real Mac release gate sets that variable and therefore fails
/// closed instead of turning unavailable hardware into claimed evidence.
func startRoundTripEncoderOrSkip(
    _ encoder: VideoEncoder,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    do {
        try encoder.start()
    } catch {
        if ProcessInfo.processInfo.environment["SC_REQUIRE_VT_ROUNDTRIP"] == "1" {
            XCTFail("strict VideoToolbox round-trip unavailable: \(error)", file: file, line: line)
            throw error
        }
        throw XCTSkip("VideoToolbox encoder unavailable in this execution environment: \(error)")
    }
}
