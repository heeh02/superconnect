import XCTest
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverPresentationRuntimeTests: XCTestCase {
    @MainActor
    func testRustRuntimeOwnsListenerAdmissionCapabilityMediaAndInputProjection() throws {
        XCTAssertTrue(MacPrivateReceiverPresentationRuntime.hasActiveABI)
        let runtime = try MacPrivateReceiverPresentationRuntime(inputReturnSupported: true)

        XCTAssertEqual(runtime.snapshot.phase, .idle)
        XCTAssertAccepted(runtime.apply(.listenerStarting), phase: .listening)
        XCTAssertFalse(runtime.snapshot.listenerReady)
        XCTAssertAccepted(runtime.apply(.listenerListening), phase: .listening)
        XCTAssertTrue(runtime.snapshot.listenerReady)

        XCTAssertAccepted(runtime.apply(.admissionAccepted(generation: 41)), phase: .authenticating)
        XCTAssertAccepted(
            runtime.apply(.admissionAwaitingApproval(generation: 41)),
            phase: .awaitingApproval
        )
        XCTAssertAccepted(
            runtime.apply(.admissionAuthenticated(generation: 41)),
            phase: .authenticating
        )
        XCTAssertAccepted(
            runtime.apply(.capabilityCommitted(generation: 41, projection: .extend)),
            phase: .preparingMedia
        )
        XCTAssertAccepted(runtime.apply(.sessionReady(generation: 41)), phase: .preparingMedia)
        XCTAssertAccepted(
            runtime.apply(.mediaConfigured(generation: 41, width: 2_880, height: 1_920)),
            phase: .awaitingAnchor
        )
        XCTAssertAccepted(
            runtime.apply(.mediaProgress(
                generation: 41,
                revision: 1,
                phase: .active,
                bottleneck: .none,
                fatalReason: .none
            )),
            phase: .streaming
        )
        XCTAssertAccepted(runtime.apply(.inputLocal(generation: 41)), phase: .streaming)
        XCTAssertAccepted(runtime.apply(.inputRemote(generation: 41)), phase: .streaming)
        XCTAssertEqual(runtime.snapshot.control, .remote)

        let beforeStale = runtime.snapshot
        let stale = runtime.apply(.sessionFailed(generation: 40))
        XCTAssertFalse(stale.accepted)
        XCTAssertEqual(stale.rejection, .staleGeneration)
        XCTAssertEqual(runtime.snapshot, beforeStale)

        XCTAssertAccepted(runtime.apply(.sessionClosed(generation: 41)), phase: .listening)
        XCTAssertEqual(runtime.snapshot.generation, 0)
    }

    @MainActor
    func testDecodedAnchorNeverManufacturesPresentedEvidence() throws {
        let runtime = try MacPrivateReceiverPresentationRuntime(inputReturnSupported: false)
        _ = runtime.apply(.listenerListening)
        _ = runtime.apply(.admissionAccepted(generation: 7))
        _ = runtime.apply(.mediaConfigured(generation: 7, width: 1_920, height: 1_080))
        _ = runtime.apply(.mediaAnchorDecoded(generation: 7))

        XCTAssertTrue(runtime.snapshot.anchorDecoded)
        XCTAssertTrue(runtime.snapshot.showsVideo)
        XCTAssertFalse(runtime.snapshot.anchorPresented)
        XCTAssertEqual(runtime.snapshot.control, .unavailable)
    }

    @MainActor
    func testProgressRevisionsFailClosedPerGenerationWithoutMutatingSnapshot() throws {
        let runtime = try MacPrivateReceiverPresentationRuntime(inputReturnSupported: true)
        _ = runtime.apply(.listenerListening)
        _ = runtime.apply(.admissionAccepted(generation: 9))
        _ = runtime.apply(.mediaProgress(
            generation: 9,
            revision: 1,
            phase: .recovering,
            bottleneck: .decoderOutput,
            fatalReason: .none
        ))
        let before = runtime.snapshot

        let stale = runtime.apply(.mediaProgress(
            generation: 9,
            revision: 1,
            phase: .active,
            bottleneck: .none,
            fatalReason: .none
        ))

        XCTAssertFalse(stale.accepted)
        XCTAssertEqual(stale.rejection, .staleProgressRevision)
        XCTAssertEqual(runtime.snapshot, before)
        XCTAssertFalse(runtime.failedClosed)
    }
}

@MainActor
private func XCTAssertAccepted(
    _ update: MacPrivateReceiverPresentationUpdate,
    phase: MacPrivateReceiverPresentationPhase,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertTrue(update.accepted, file: file, line: line)
    XCTAssertEqual(update.rejection, .none, file: file, line: line)
    XCTAssertEqual(update.snapshot.phase, phase, file: file, line: line)
}
