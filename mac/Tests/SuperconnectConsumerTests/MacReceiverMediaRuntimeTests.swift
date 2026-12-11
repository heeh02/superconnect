import XCTest
import CoreMedia
import CoreVideo
@testable import SuperconnectPrivateReverseSink
import SuperconnectCore

final class MacReceiverMediaRuntimeTests: XCTestCase {
    @MainActor
    func testAcceptedAnchorCarriesExactIdentityThroughAllHonestStages() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let decoder = ReceiverMediaFakeDecoder()
        let renderer = ReceiverMediaFakeRenderer()
        let progress = try PortableReceiverProgressRuntime(generation: 7, startedAtUS: 100)
        var now: UInt64 = 110
        let runtime = MacReceiverMediaRuntime(
            generation: 7,
            decoder: decoder,
            renderer: renderer,
            progress: progress,
            nowUS: { now += 1; return now }
        )
        let identity = VideoAccessUnitIdentity(
            generation: 7,
            sourceFrameID: 41,
            presentationTimeStamp: CMTime(value: 17, timescale: 60)
        )
        let retired = expectation(description: "render observation retired")
        runtime.onEvent = { event in
            if event == .observationEnded(identity) { retired.fulfill() }
        }

        XCTAssertEqual(try runtime.submit(.init(
            data: Data([0, 0, 0, 1, 0x65]),
            isAnchor: true,
            identity: identity
        ), receiverCompletedAtUS: 111), .accepted(identity))
        XCTAssertEqual(decoder.submissions.map(\.identity), [identity])

        decoder.emitDecoded(identity: identity)
        wait(for: [retired], timeout: 2)

        XCTAssertEqual(renderer.frames.map(\.identity), [identity])
        let snapshot = try runtime.snapshot(observedAtUS: now + 1)
        XCTAssertEqual(snapshot.stages.receiverComplete.count, 1)
        XCTAssertEqual(snapshot.stages.decoderSubmit.count, 1)
        XCTAssertEqual(snapshot.stages.decoderOutput.count, 1)
        XCTAssertEqual(snapshot.stages.renderCalled.count, 1)
        XCTAssertEqual(snapshot.stages.presented.count, 0)
        XCTAssertEqual(snapshot.trackedFrames, 0)
        XCTAssertEqual(snapshot.inFlightFrames, 0)
    }

    @MainActor
    func testStaleDecodedGenerationIsRejectedBeforeRender() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let decoder = ReceiverMediaFakeDecoder()
        let renderer = ReceiverMediaFakeRenderer()
        let progress = try PortableReceiverProgressRuntime(generation: 1, startedAtUS: 100)
        var now: UInt64 = 110
        let runtime = MacReceiverMediaRuntime(
            generation: 1,
            decoder: decoder,
            renderer: renderer,
            progress: progress,
            nowUS: { now += 1; return now }
        )
        let old = VideoAccessUnitIdentity(
            generation: 1,
            sourceFrameID: 1,
            presentationTimeStamp: .zero
        )
        XCTAssertEqual(try runtime.submit(.init(
            data: Data([0, 0, 0, 1, 0x65]), isAnchor: true, identity: old
        ), receiverCompletedAtUS: 111), .accepted(old))
        _ = try runtime.reset(generation: 2, observedAtUS: 120)

        let rejected = expectation(description: "stale callback rejected")
        runtime.onEvent = { event in
            if event == .staleDecodedFrame(old, currentGeneration: 2) { rejected.fulfill() }
        }
        decoder.emitDecoded(identity: old)
        wait(for: [rejected], timeout: 2)

        XCTAssertTrue(renderer.frames.isEmpty)
        let snapshot = try runtime.snapshot(observedAtUS: now + 1)
        XCTAssertEqual(snapshot.generation, 2)
        XCTAssertEqual(snapshot.stages.decoderOutput.count, 0)
        XCTAssertEqual(snapshot.ignoredCount(for: .staleGeneration), 1)
    }

    @MainActor
    func testNinetySixFramesWithoutPresentedDoNotExhaustProgressCapacity() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let decoder = ReceiverMediaFakeDecoder()
        let renderer = ReceiverMediaFakeRenderer()
        let progress = try PortableReceiverProgressRuntime(generation: 9, startedAtUS: 100)
        var now: UInt64 = 1_000
        let runtime = MacReceiverMediaRuntime(
            generation: 9,
            decoder: decoder,
            renderer: renderer,
            progress: progress,
            nowUS: { now += 1; return now }
        )
        for sourceFrameID in 1...96 as ClosedRange<UInt64> {
            let identity = VideoAccessUnitIdentity(
                generation: 9,
                sourceFrameID: sourceFrameID,
                presentationTimeStamp: CMTime(value: CMTimeValue(sourceFrameID), timescale: 60)
            )
            XCTAssertEqual(try runtime.submit(.init(
                data: Data([0, 0, 0, 1, sourceFrameID == 1 ? 0x65 : 0x41]),
                isAnchor: sourceFrameID == 1,
                identity: identity
            ), receiverCompletedAtUS: 100 + sourceFrameID * 5), .accepted(identity))
            let retired = expectation(description: "render observation \(sourceFrameID) retired")
            runtime.onEvent = { event in
                if event == .observationEnded(identity) { retired.fulfill() }
            }
            decoder.emitDecoded(identity: identity)
            wait(for: [retired], timeout: 1)
        }

        let snapshot = try runtime.snapshot(observedAtUS: now + 1)
        XCTAssertEqual(snapshot.stages.receiverComplete.count, 96)
        XCTAssertEqual(snapshot.stages.decoderSubmit.count, 96)
        XCTAssertEqual(snapshot.stages.decoderOutput.count, 96)
        XCTAssertEqual(snapshot.stages.renderCalled.count, 96)
        XCTAssertEqual(snapshot.stages.presented.count, 0)
        XCTAssertEqual(snapshot.ignoredCount(for: .capacity), 0)
        XCTAssertEqual(snapshot.trackedFrames, 0)
        XCTAssertEqual(snapshot.inFlightFrames, 0)
    }

    @MainActor
    func testFatalLatchesUntilStrictlyNewGenerationReset() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let decoder = ReceiverMediaFakeDecoder()
        let renderer = ReceiverMediaFakeRenderer()
        let progress = try PortableReceiverProgressRuntime(generation: 12, startedAtUS: 100)
        var now: UInt64 = 110
        let runtime = MacReceiverMediaRuntime(
            generation: 12,
            decoder: decoder,
            renderer: renderer,
            progress: progress,
            nowUS: { now += 1; return now }
        )
        let identity = VideoAccessUnitIdentity(
            generation: 12, sourceFrameID: 1, presentationTimeStamp: .zero
        )
        XCTAssertEqual(try runtime.submit(.init(
            data: Data([0, 0, 0, 1, 0x65]), isAnchor: true, identity: identity
        ), receiverCompletedAtUS: 111), .accepted(identity))

        let fatal = expectation(description: "fatal observed")
        runtime.onEvent = { event in
            if event == .fatal(generation: 12, reason: .decoder) { fatal.fulfill() }
        }
        decoder.emitFatal(identity: identity, status: -1)
        wait(for: [fatal], timeout: 2)
        XCTAssertEqual(try runtime.snapshot(observedAtUS: now + 1).phase, .fatal)

        let rejectedIdentity = VideoAccessUnitIdentity(
            generation: 12, sourceFrameID: 2, presentationTimeStamp: .zero
        )
        XCTAssertEqual(try runtime.submit(.init(
            data: Data([0, 0, 0, 1, 0x41]), isAnchor: false,
            identity: rejectedIdentity
        ), receiverCompletedAtUS: now + 2), .fatal(rejectedIdentity))

        _ = try runtime.reset(generation: 13, observedAtUS: now + 3)
        XCTAssertEqual(decoder.resetGenerations, [13])
        XCTAssertEqual(renderer.flushCount, 1)
        XCTAssertEqual(try runtime.snapshot(observedAtUS: now + 4).phase, .awaitingAnchor)
    }
}

private final class ReceiverMediaFakeDecoder: ReceiverVideoDecoding {
    var onDecoded: ((DecodedVideoFrame) -> Void)?
    var onFatal: ((VideoDecoderFatalEvent) -> Void)?
    var submissions: [EncodedVideoAccessUnit] = []
    var resetGenerations: [UInt64] = []

    func submit(_ accessUnit: EncodedVideoAccessUnit) -> VideoDecoderSubmitResult {
        submissions.append(accessUnit)
        return .accepted(accessUnit.identity)
    }

    func reset(generation: UInt64) { resetGenerations.append(generation) }

    func emitDecoded(identity: VideoAccessUnitIdentity) {
        onDecoded?(DecodedVideoFrame(
            pixelBuffer: Self.pixelBuffer(), identity: identity
        ))
    }

    func emitFatal(identity: VideoAccessUnitIdentity, status: OSStatus) {
        onFatal?(VideoDecoderFatalEvent(identity: identity, status: status))
    }

    private static func pixelBuffer() -> CVPixelBuffer {
        var value: CVPixelBuffer?
        precondition(CVPixelBufferCreate(
            kCFAllocatorDefault, 2, 2, kCVPixelFormatType_32BGRA, nil, &value
        ) == kCVReturnSuccess)
        return value!
    }
}

@MainActor
private final class ReceiverMediaFakeRenderer: ReceiverDecodedFrameRendering {
    var frames: [DecodedVideoFrame] = []
    var flushCount = 0

    func render(_ frame: DecodedVideoFrame) -> ReceiverVideoRenderResult {
        frames.append(frame)
        return .submitted
    }

    func flush() { flushCount += 1 }
}
