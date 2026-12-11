import XCTest
@testable import SuperconnectCore

final class PortableReceiverProgressRuntimeTests: XCTestCase {
    func testFourReceiverStagesDoNotClaimPresentedUntilExplicitFact() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let runtime = try PortableReceiverProgressRuntime(
            maxTrackedFrames: 64,
            generation: 7,
            startedAtUS: 100
        )

        XCTAssertEqual(try runtime.apply(.receiverComplete(
            generation: 7,
            sourceFrameID: 41,
            observedAtUS: 110,
            anchor: true
        )), .stageRecorded(
            generation: 7,
            stage: .receiverComplete,
            sourceFrameID: 41,
            tracked: true,
            anchorActivated: false
        ))
        XCTAssertEqual(try runtime.apply(.decoderSubmit(
            generation: 7, sourceFrameID: 41, observedAtUS: 120
        )), .stageRecorded(
            generation: 7,
            stage: .decoderSubmit,
            sourceFrameID: 41,
            tracked: true,
            anchorActivated: false
        ))
        XCTAssertEqual(try runtime.apply(.decoderOutput(
            generation: 7, sourceFrameID: 41, observedAtUS: 130
        )), .stageRecorded(
            generation: 7,
            stage: .decoderOutput,
            sourceFrameID: 41,
            tracked: true,
            anchorActivated: true
        ))
        XCTAssertEqual(try runtime.apply(.renderCalled(
            generation: 7, sourceFrameID: 41, observedAtUS: 140
        )), .stageRecorded(
            generation: 7,
            stage: .renderCalled,
            sourceFrameID: 41,
            tracked: true,
            anchorActivated: false
        ))

        let rendered = try runtime.snapshot(observedAtUS: 145)
        XCTAssertEqual(rendered.phase, .active)
        XCTAssertEqual(rendered.stages.renderCalled.count, 1)
        XCTAssertEqual(rendered.stages.presented.count, 0)
        XCTAssertEqual(rendered.bottleneck, PortableReceiverProgressBottleneck(
            stage: .presented,
            sourceFrameID: 41,
            sinceUS: 140,
            ageUS: 5
        ))

        XCTAssertEqual(try runtime.apply(.presented(
            generation: 7, sourceFrameID: 41, observedAtUS: 150
        )), .stageRecorded(
            generation: 7,
            stage: .presented,
            sourceFrameID: 41,
            tracked: true,
            anchorActivated: false
        ))
        let presented = try runtime.snapshot(observedAtUS: 151)
        XCTAssertEqual(presented.stages.presented.count, 1)
        XCTAssertEqual(presented.stages.presented.latestSourceFrameID, 41)
        XCTAssertEqual(presented.transitions.renderCalledToPresented.lastUS, 10)
        XCTAssertEqual(presented.bottleneck.stage, .none)
    }

    func testObservationEndedRecyclesMoreThanSixtyFourFramesWithoutFakingPresentation() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let runtime = try PortableReceiverProgressRuntime(
            maxTrackedFrames: 64,
            generation: 9,
            startedAtUS: 100
        )

        for sourceFrameID in 1...96 as ClosedRange<UInt64> {
            let start = 100 + sourceFrameID * 50
            _ = try runtime.apply(.receiverComplete(
                generation: 9,
                sourceFrameID: sourceFrameID,
                observedAtUS: start,
                anchor: sourceFrameID == 1
            ))
            _ = try runtime.apply(.decoderSubmit(
                generation: 9, sourceFrameID: sourceFrameID, observedAtUS: start + 10
            ))
            _ = try runtime.apply(.decoderOutput(
                generation: 9, sourceFrameID: sourceFrameID, observedAtUS: start + 20
            ))
            _ = try runtime.apply(.renderCalled(
                generation: 9, sourceFrameID: sourceFrameID, observedAtUS: start + 30
            ))
            XCTAssertEqual(try runtime.apply(.observationEnded(
                generation: 9, sourceFrameID: sourceFrameID, observedAtUS: start + 31
            )), .observationEnded(generation: 9, sourceFrameID: sourceFrameID))
        }

        let snapshot = try runtime.snapshot(observedAtUS: 5_000)
        XCTAssertEqual(snapshot.stages.receiverComplete.count, 96)
        XCTAssertEqual(snapshot.stages.decoderSubmit.count, 96)
        XCTAssertEqual(snapshot.stages.decoderOutput.count, 96)
        XCTAssertEqual(snapshot.stages.renderCalled.count, 96)
        XCTAssertEqual(snapshot.stages.presented.count, 0)
        XCTAssertEqual(snapshot.trackedFrames, 0)
        XCTAssertEqual(snapshot.inFlightFrames, 0)
        XCTAssertEqual(snapshot.bottleneck.stage, .none)
    }

    func testStaleGenerationFatalAndResetRemainTypedAndNonAdvancing() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let runtime = try PortableReceiverProgressRuntime(generation: 12, startedAtUS: 100)
        _ = try runtime.apply(.receiverComplete(
            generation: 12, sourceFrameID: 1, observedAtUS: 110, anchor: true
        ))

        XCTAssertEqual(try runtime.apply(.decoderSubmit(
            generation: 11, sourceFrameID: 1, observedAtUS: 120
        )), .ignored(
            generation: 12,
            reason: .staleGeneration,
            stage: .decoderSubmit,
            sourceFrameID: 1
        ))
        XCTAssertEqual(try runtime.apply(.fatal(
            generation: 12, observedAtUS: 130, reason: .decoder
        )), .fatalLatched(
            generation: 12,
            previous: .awaitingAnchor,
            reason: .decoder,
            flushedFrames: 1
        ))
        XCTAssertEqual(try runtime.snapshot(observedAtUS: 140).phase, .fatal)

        XCTAssertEqual(try runtime.apply(.reset(
            generation: 13, observedAtUS: 150
        )), .phaseChanged(
            generation: 13,
            previous: .fatal,
            current: .awaitingAnchor,
            flushedFrames: 0
        ))
        let reset = try runtime.snapshot(observedAtUS: 160)
        XCTAssertEqual(reset.generation, 13)
        XCTAssertEqual(reset.phase, .awaitingAnchor)
        XCTAssertNil(reset.fatalReason)
        XCTAssertEqual(reset.resetCount, 1)
        XCTAssertEqual(reset.fatalCount, 1)

        XCTAssertEqual(try runtime.apply(.recoveryStarted(
            generation: 13, observedAtUS: 170
        )), .phaseChanged(
            generation: 13,
            previous: .awaitingAnchor,
            current: .recovering,
            flushedFrames: 0
        ))
        XCTAssertEqual(try runtime.apply(.awaitingAnchor(
            generation: 13, observedAtUS: 180
        )), .phaseChanged(
            generation: 13,
            previous: .recovering,
            current: .awaitingAnchor,
            flushedFrames: 0
        ))
        XCTAssertEqual(try runtime.snapshot(observedAtUS: 190).recoveryCount, 1)
    }

    func testInvalidConfigurationAndABIVersionFailClosed() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        for configuration in [
            (UInt32(0), UInt64(1), UInt64(1)),
            (UInt32(65), UInt64(1), UInt64(1)),
            (UInt32(1), UInt64(0), UInt64(1)),
            (UInt32(1), UInt64(1), UInt64(0)),
        ] {
            XCTAssertThrowsError(try PortableReceiverProgressRuntime(
                maxTrackedFrames: configuration.0,
                generation: configuration.1,
                startedAtUS: configuration.2
            )) { error in
                XCTAssertEqual(error as? PortableReceiverProgressError, .invalidConfiguration)
            }
        }

        XCTAssertThrowsError(try PortableReceiverProgressRuntime(
            maxTrackedFrames: 1,
            generation: 1,
            startedAtUS: 1,
            activeABIVersionForTesting: 99
        )) { error in
            XCTAssertEqual(
                error as? PortableReceiverProgressError,
                .unsupportedABI(expected: 1, actual: 99)
            )
        }
    }

    func testInvalidTypedFactReturnsCoreFailureWithoutMutatingSnapshot() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        let runtime = try PortableReceiverProgressRuntime(generation: 3, startedAtUS: 100)
        let before = try runtime.snapshot(observedAtUS: 110)
        XCTAssertThrowsError(try runtime.apply(.receiverComplete(
            generation: 0, sourceFrameID: 1, observedAtUS: 120, anchor: true
        ))) { error in
            XCTAssertEqual(error as? PortableReceiverProgressError, .coreFailure(1))
        }
        XCTAssertEqual(try runtime.snapshot(observedAtUS: 110), before)
    }

    func testSingleOwnerHandleReleasesCleanlyAcrossRepeatedLifetimes() throws {
        guard PortableReceiverProgressRuntime.usesPortableCore else { return }
        for generation in 1...128 as ClosedRange<UInt64> {
            do {
                let runtime = try PortableReceiverProgressRuntime(
                    maxTrackedFrames: 1,
                    generation: generation,
                    startedAtUS: generation
                )
                XCTAssertEqual(
                    try runtime.snapshot(observedAtUS: generation).generation,
                    generation
                )
            }
        }
    }
}
