import XCTest
import SuperconnectCore
@testable import superconnect_app_standard

final class ReceiverProgressRateTrackerTests: XCTestCase {
    private func report(
        session: UInt32 = 1,
        decoder: UInt64 = 1,
        complete: UInt64,
        submitted: UInt64,
        output: UInt64,
        render: UInt64
    ) -> ReceiverProgress {
        ReceiverProgress(
            sessionGeneration: session,
            decoderGeneration: decoder,
            receiverComplete: complete,
            decoderSubmitted: submitted,
            decoderOutput: output,
            renderCalled: render,
            lastReceiverCompleteFrameId: UInt32(complete),
            lastDecoderSubmittedFrameId: UInt32(submitted),
            lastDecoderOutputFrameId: UInt32(output),
            lastRenderCalledFrameId: UInt32(render),
            awaitingKeyframe: false
        )
    }

    func testRatesKeepReceiverAndDecoderStagesDistinct() {
        var tracker = ReceiverProgressRateTracker()
        XCTAssertEqual(tracker.consume(
            report(complete: 10, submitted: 9, output: 8, render: 7), atNanoseconds: 1_000_000_000),
            ReceiverProgressRates())

        let rates = tracker.consume(
            report(complete: 70, submitted: 59, output: 56, render: 53), atNanoseconds: 2_000_000_000)
        XCTAssertEqual(rates.receiverCompleteFPS, 60)
        XCTAssertEqual(rates.decoderSubmitFPS, 50)
        XCTAssertEqual(rates.decoderOutputFPS, 48)
        XCTAssertEqual(rates.renderCalledFPS, 46)
    }

    func testGenerationChangesResetOnlyComparableWindows() {
        var tracker = ReceiverProgressRateTracker()
        _ = tracker.consume(
            report(complete: 100, submitted: 90, output: 80, render: 70), atNanoseconds: 1_000_000_000)

        let decoderRebuilt = tracker.consume(
            report(decoder: 2, complete: 160, submitted: 2, output: 1, render: 1),
            atNanoseconds: 2_000_000_000)
        XCTAssertEqual(decoderRebuilt.receiverCompleteFPS, 60)
        XCTAssertEqual(decoderRebuilt.decoderSubmitFPS, 0)
        XCTAssertEqual(decoderRebuilt.decoderOutputFPS, 0)
        XCTAssertEqual(decoderRebuilt.renderCalledFPS, 0)

        let newSession = tracker.consume(
            report(session: 2, decoder: 3, complete: 1, submitted: 1, output: 0, render: 0),
            atNanoseconds: 3_000_000_000)
        XCTAssertEqual(newSession, ReceiverProgressRates())
    }

    func testDuplicateOrRegressedSamplesFailClosed() {
        var tracker = ReceiverProgressRateTracker()
        _ = tracker.consume(
            report(complete: 10, submitted: 10, output: 10, render: 10), atNanoseconds: 10)
        XCTAssertEqual(tracker.consume(
            report(complete: 11, submitted: 11, output: 11, render: 11), atNanoseconds: 10),
            ReceiverProgressRates())
        XCTAssertEqual(tracker.consume(
            report(complete: 1, submitted: 1, output: 1, render: 1), atNanoseconds: 20),
            ReceiverProgressRates())
    }
}
