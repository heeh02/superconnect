import Foundation
import XCTest
@testable import SuperconnectProducer

/// These tests catch two stream-corrupting regressions: accepting a truncated length-prefixed AU
/// after emitting its valid prefix, and calling a frame key without encoded NAL proof or despite
/// contradictory sync metadata.
final class VideoAccessUnitValidationTests: XCTestCase {
    private let annexBTwoNALs = Data([
        0, 0, 0, 1, 0x41, 0xAA,
        0, 0, 0, 1, 0x06,
    ])

    func testEverySupportedLengthFieldWidthConvertsAndConsumesExactly() throws {
        let fixtures: [(width: Int, bytes: Data)] = [
            (1, Data([2, 0x41, 0xAA, 1, 0x06])),
            (2, Data([0, 2, 0x41, 0xAA, 0, 1, 0x06])),
            (3, Data([0, 0, 2, 0x41, 0xAA, 0, 0, 1, 0x06])),
            (4, Data([0, 0, 0, 2, 0x41, 0xAA, 0, 0, 0, 1, 0x06])),
        ]

        for fixture in fixtures {
            let converted = try VideoAccessUnitConverter.convert(
                fixture.bytes,
                codec: .h264,
                nalLengthFieldBytes: fixture.width,
                sampleSync: .notSync
            )
            XCTAssertEqual(converted.annexB, annexBTwoNALs, "width=\(fixture.width)")
            XCTAssertFalse(converted.isKeyframe, "width=\(fixture.width)")
        }
    }

    func testRejectsUnsupportedLengthFieldWidths() {
        for width in [0, 5] {
            assertFailure(
                Data([1, 0x41]),
                width: width,
                expected: .invalidNALLengthFieldWidth
            )
        }
    }

    func testRejectsEmptyZeroLengthTruncatedAndOutOfBoundsNALs() {
        assertFailure(Data(), width: 4, expected: .emptyAccessUnit)
        assertFailure(Data([0, 0, 0]), width: 4, expected: .truncatedNALLengthField)
        assertFailure(Data([0, 0, 0, 0]), width: 4, expected: .emptyNALUnit)
        assertFailure(Data([0, 0, 0, 2, 0x41]), width: 4, expected: .nalUnitExceedsAccessUnit)
    }

    func testRejectsTrailingBytesInsteadOfReturningPartialAnnexB() {
        // The first NAL is valid. The final byte cannot form the next four-byte length field; the
        // whole AU must fail rather than returning the already-converted first NAL.
        assertFailure(
            Data([0, 0, 0, 1, 0x41, 0xFF]),
            width: 4,
            expected: .truncatedNALLengthField
        )
    }

    func testH264IDRRequiresSyncAttachment() throws {
        let idr = Data([0, 0, 0, 2, 0x65, 0xAA])
        let converted = try VideoAccessUnitConverter.convert(
            idr,
            codec: .h264,
            nalLengthFieldBytes: 4,
            sampleSync: .sync
        )
        XCTAssertTrue(converted.isKeyframe)
        XCTAssertEqual(converted.annexB, Data([0, 0, 0, 1, 0x65, 0xAA]))
    }

    func testHEVCBLAIDRAndCRATypesAreKeyframes() throws {
        for nalType in 16...21 {
            let sample = Data([0, 0, 0, 3, UInt8(nalType << 1), 0x01, 0xAA])
            let converted = try VideoAccessUnitConverter.convert(
                sample,
                codec: .hevc,
                nalLengthFieldBytes: 4,
                sampleSync: .sync
            )
            XCTAssertTrue(converted.isKeyframe, "HEVC NAL type \(nalType)")
        }
    }

    func testNonKeyNALRemainsNonKeyWhenAttachmentIsMissing() throws {
        let delta = Data([0, 0, 0, 2, 0x41, 0xAA])
        let converted = try VideoAccessUnitConverter.convert(
            delta,
            codec: .h264,
            nalLengthFieldBytes: 4,
            sampleSync: .missing
        )
        XCTAssertFalse(converted.isKeyframe)
    }

    func testActualIDRRemainsKeyframeWhenAttachmentIsMissing() throws {
        let idr = Data([0, 0, 0, 2, 0x65, 0xAA])
        let converted = try VideoAccessUnitConverter.convert(
            idr,
            codec: .h264,
            nalLengthFieldBytes: 4,
            sampleSync: .missing
        )
        XCTAssertTrue(converted.isKeyframe)
    }

    func testContradictoryAttachmentCannotPromoteOrHideKeyframe() {
        let idr = Data([0, 0, 0, 2, 0x65, 0xAA])
        let delta = Data([0, 0, 0, 2, 0x41, 0xAA])

        assertFailure(idr, width: 4, sampleSync: .notSync, expected: .keyframeMetadataMismatch)
        assertFailure(delta, width: 4, sampleSync: .sync, expected: .keyframeMetadataMismatch)
    }

    private func assertFailure(
        _ bytes: Data,
        width: Int,
        sampleSync: VideoSampleSync = .notSync,
        expected: VideoAccessUnitValidationError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(
            try VideoAccessUnitConverter.convert(
                bytes,
                codec: .h264,
                nalLengthFieldBytes: width,
                sampleSync: sampleSync
            ),
            file: file,
            line: line
        ) { error in
            XCTAssertEqual(error as? VideoAccessUnitValidationError, expected, file: file, line: line)
        }
    }
}
