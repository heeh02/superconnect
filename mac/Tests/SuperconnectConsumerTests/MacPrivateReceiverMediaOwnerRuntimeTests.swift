import CoreMedia
import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverMediaOwnerRuntimeTests: XCTestCase {
    @MainActor
    func testContextAndReleaseFenceOwnersWithoutAffectingReconnect() throws {
        let firstFactory = MediaOwnerFakeFactory()
        let first = owner(context: context(owner: 1), firstGeneration: 100, factory: firstFactory)

        XCTAssertEqual(
            first.receive(control(.videoConfig(config()), context: context(owner: 2))),
            .rejected(.staleContext(
                expected: context(owner: 1), actual: context(owner: 2)
            ))
        )
        XCTAssertEqual(
            first.receive(frame(context: context(owner: 1), anchor: true, epoch: 9)),
            .rejected(.configurationRequired)
        )
        XCTAssertEqual(first.receive(control(.videoConfig(config()), context: context(owner: 1))),
                       .configured(config(), decoderGeneration: generation(100)))
        XCTAssertEqual(
            first.receive(frame(context: context(owner: 2), anchor: true, epoch: 9)),
            .rejected(.staleContext(
                expected: context(owner: 1), actual: context(owner: 2)
            ))
        )
        XCTAssertTrue(firstFactory.runtimes[0].submissions.isEmpty)
        first.release()
        XCTAssertEqual(
            first.receive(frame(context: context(owner: 1), anchor: true, epoch: 9)),
            .rejected(.released)
        )

        let reconnectFactory = MediaOwnerFakeFactory()
        let reconnect = owner(
            context: context(owner: 2, wire: 80, session: 42),
            firstGeneration: 101,
            factory: reconnectFactory
        )
        XCTAssertEqual(
            reconnect.receive(control(
                .videoConfig(config()), context: context(owner: 2, wire: 80, session: 42)
            )),
            .configured(config(), decoderGeneration: generation(101))
        )
    }

    @MainActor
    func testLegacyV1IsSessionScopedAndRequiresAnAnchor() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(
            context: context(session: 999), firstGeneration: 17, factory: factory
        )
        _ = runtime.receive(control(.videoConfig(config()), context: context(session: 999)))

        XCTAssertEqual(runtime.receive(frame(
            context: context(session: 999), anchor: false, epoch: 0, sourceFrameID: 77
        )), .rejected(.anchorRequired(proposed: .legacySession)))
        XCTAssertEqual(runtime.receive(frame(
            context: context(session: 999), anchor: true, epoch: 0,
            sourceFrameID: 0x89AB_CDEF, captureTimeMs: 800
        )), .frameSubmitted(
            .init(
                generation: 17,
                sourceFrameID: 0x89AB_CDEF,
                presentationTimeStamp: CMTime(value: 800, timescale: 1_000)
            ),
            stream: .legacySession,
            anchor: true
        ))
        XCTAssertEqual(runtime.receive(frame(
            context: context(session: 999), anchor: false, epoch: 0,
            sourceFrameID: 0x89AB_CDF0, captureTimeMs: 816
        )), .frameSubmitted(
            .init(
                generation: 17,
                sourceFrameID: 0x89AB_CDF0,
                presentationTimeStamp: CMTime(value: 816, timescale: 1_000)
            ),
            stream: .legacySession,
            anchor: false
        ))
        XCTAssertEqual(factory.runtimes[0].submissions.map(\.identity.sourceFrameID), [
            0x89AB_CDEF, 0x89AB_CDF0,
        ])
        XCTAssertNotEqual(factory.runtimes[0].submissions[0].identity.generation, 999)
    }

    @MainActor
    func testConfigurationRebuildAuthorizesOnlyAnAnchoredStreamTransition() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 5, factory: factory)
        XCTAssertEqual(runtime.receive(control(.videoConfig(config()))),
                       .configured(config(), decoderGeneration: generation(5)))
        _ = runtime.receive(frame(anchor: true, epoch: 100, sourceFrameID: 1))

        XCTAssertEqual(runtime.receive(frame(anchor: true, epoch: 101, sourceFrameID: 2)),
                       .rejected(.unauthorizedStreamTransition(
                        current: .epoch(100), proposed: .epoch(101)
                       )))
        let changed = config(codec: .h264, lowLatency: false)
        XCTAssertEqual(runtime.receive(control(.videoConfig(changed))),
                       .configured(changed, decoderGeneration: generation(6)))
        XCTAssertEqual(runtime.receive(frame(
            anchor: false, epoch: 101, sourceFrameID: 2
        )), .rejected(.unauthorizedStreamTransition(
            current: .epoch(100), proposed: .epoch(101)
        )))
        XCTAssertEqual(runtime.receive(frame(
            anchor: true, epoch: 101, sourceFrameID: 2
        )), .frameSubmitted(
            .init(generation: 6, sourceFrameID: 2,
                  presentationTimeStamp: CMTime(value: 100, timescale: 1_000)),
            stream: .epoch(101), anchor: true
        ))
        XCTAssertEqual(factory.configurations, [config(), changed])
        XCTAssertEqual(runtime.snapshot().decoderGeneration, generation(6))
        XCTAssertEqual(runtime.snapshot().stream, .epoch(101))
    }

    @MainActor
    func testSameEpochGeometryConfigRebuildsDecoderAndPreservesStreamScope() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 40, factory: factory)
        let initial = config(width: 1_920, height: 1_080)
        let portrait = config(width: 1_080, height: 1_920)

        XCTAssertEqual(runtime.receive(control(.videoConfig(initial))),
                       .configured(initial, decoderGeneration: generation(40)))
        XCTAssertTrue(runtime.receive(frame(anchor: true, epoch: 17, sourceFrameID: 1)).isFrameSubmitted)
        XCTAssertEqual(runtime.receive(control(.videoConfig(portrait))),
                       .configured(portrait, decoderGeneration: generation(41)))
        XCTAssertEqual(runtime.snapshot().stream, .epoch(17))
        XCTAssertTrue(runtime.snapshot().awaitingAnchor)
        XCTAssertEqual(factory.configurations, [initial, portrait])

        XCTAssertEqual(runtime.receive(frame(anchor: false, epoch: 17, sourceFrameID: 2)),
                       .rejected(.anchorRequired(proposed: .epoch(17))))
        guard case .frameSubmitted(let identity, .epoch(17), anchor: true) = runtime.receive(
            frame(anchor: true, epoch: 17, sourceFrameID: 2)
        ) else {
            return XCTFail("same-epoch geometry change must accept the next anchor")
        }
        XCTAssertEqual(identity.generation, 41)
        XCTAssertFalse(runtime.snapshot().awaitingAnchor)
    }

    @MainActor
    func testRecoveryControlOnlyArmsExactAnchorAndNeverActsAsDecoderAck() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 20, factory: factory)
        _ = runtime.receive(control(.videoConfig(config())))
        _ = runtime.receive(frame(anchor: true, epoch: 55, sourceFrameID: 1))
        let recovery = PortableRecoveryIdentity(
            generation: 56, recoveryID: 7, sourceFrameID: 9
        )

        XCTAssertEqual(runtime.receive(control(.recoveryAnchor(recovery))),
                       .recoveryAnchorArmed(recovery))
        XCTAssertEqual(factory.runtimes[0].submissions.count, 1,
                       "CONTROL must not fabricate decoder acceptance/output")
        XCTAssertTrue(factory.runtimes[0].resets.isEmpty)
        XCTAssertEqual(runtime.receive(frame(
            anchor: true, epoch: 56, sourceFrameID: 8
        )), .rejected(.recoveryAnchorMismatch(
            expected: recovery, actualStreamEpoch: 56, actualSourceFrameID: 8
        )))
        XCTAssertEqual(runtime.receive(frame(
            anchor: true, epoch: 56, sourceFrameID: 9
        )), .frameSubmitted(
            .init(generation: 21, sourceFrameID: 9,
                  presentationTimeStamp: CMTime(value: 100, timescale: 1_000)),
            stream: .epoch(56), anchor: true
        ))
        XCTAssertEqual(factory.runtimes[0].resets, [21])
        XCTAssertEqual(runtime.snapshot().decoderGeneration, generation(21))
        XCTAssertEqual(runtime.snapshot().stream, .epoch(56))
        XCTAssertEqual(runtime.receive(control(.recoveryAnchor(recovery))),
                       .rejected(.duplicateControl(.recoveryAnchor)))
    }

    @MainActor
    func testDuplicateControlsFailClosedWithoutRebuildOrReset() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 1, factory: factory)
        let epoch = MacPrivateReceiverVideoEpoch(epoch: 4, firstFrameSequence: 19)
        let recovery = PortableRecoveryIdentity(
            generation: 88, recoveryID: 5, sourceFrameID: 3
        )

        _ = runtime.receive(control(.videoConfig(config())))
        XCTAssertEqual(runtime.receive(control(.videoConfig(config()))),
                       .rejected(.duplicateControl(.videoConfig)))
        XCTAssertEqual(runtime.receive(control(.videoEpoch(epoch))), .videoEpochRecorded(epoch))
        XCTAssertEqual(runtime.receive(control(.videoEpoch(epoch))),
                       .rejected(.duplicateControl(.videoEpoch)))
        XCTAssertEqual(runtime.receive(control(.recoveryAnchor(recovery))),
                       .recoveryAnchorArmed(recovery))
        XCTAssertEqual(runtime.receive(control(.recoveryAnchor(recovery))),
                       .rejected(.duplicateControl(.recoveryAnchor)))
        XCTAssertEqual(factory.runtimes.count, 1)
        XCTAssertTrue(factory.runtimes[0].resets.isEmpty)
        XCTAssertTrue(factory.runtimes[0].submissions.isEmpty)
    }

    @MainActor
    func testCaptureTimestampUnwrapsUInt32AndRejectsRegression() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 70, factory: factory)
        _ = runtime.receive(control(.videoConfig(config())))
        _ = runtime.receive(frame(
            anchor: true, epoch: 7, sourceFrameID: 40,
            captureTimeMs: 0xFFFF_FFF0
        ))
        _ = runtime.receive(frame(
            anchor: false, epoch: 7, sourceFrameID: 41,
            captureTimeMs: 0x0000_0010
        ))

        XCTAssertEqual(factory.runtimes[0].submissions.map {
            $0.identity.presentationTimeStamp.value
        }, [4_294_967_280, 4_294_967_312])
        XCTAssertEqual(factory.runtimes[0].submissions.map(\.identity.sourceFrameID), [40, 41])
        XCTAssertEqual(runtime.receive(frame(
            anchor: false, epoch: 7, sourceFrameID: 42,
            captureTimeMs: 0x0000_0008
        )), .rejected(.captureTimestampRegressed(
            previous: 0x0000_0010, current: 0x0000_0008
        )))
        XCTAssertEqual(factory.runtimes[0].submissions.count, 2)
    }

    @MainActor
    func testRejectedAnchorDoesNotOpenDeltaGateOrAdvanceTimestamp() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: UInt64.max, factory: factory)
        _ = runtime.receive(control(.videoConfig(config())))
        factory.runtimes[0].rejectNext = true

        let rejected = runtime.receive(frame(
            anchor: true, epoch: 90, sourceFrameID: 5, captureTimeMs: 900
        ))
        guard case .rejected(.decoderRejected(.invalid(let identity, .malformedAnnexB))) = rejected
        else { return XCTFail("expected exact decoder rejection, got \(rejected)") }
        XCTAssertEqual(identity.sourceFrameID, 5)
        XCTAssertTrue(runtime.snapshot().awaitingAnchor)
        XCTAssertEqual(runtime.receive(frame(
            anchor: false, epoch: 90, sourceFrameID: 6, captureTimeMs: 800
        )), .rejected(.anchorRequired(proposed: .epoch(90))))

        let recovery = PortableRecoveryIdentity(
            generation: 90, recoveryID: 2, sourceFrameID: 7
        )
        _ = runtime.receive(control(.recoveryAnchor(recovery)))
        XCTAssertEqual(runtime.receive(frame(
            anchor: true, epoch: 90, sourceFrameID: 7, captureTimeMs: 800
        )), .rejected(.decoderGenerationExhausted))
    }

    @MainActor
    func testReliableRecoveryUsesNewLocalGenerationAndDropsDeltasUntilAcceptedAnchor() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 30, factory: factory)
        _ = runtime.receive(control(.videoConfig(config())))
        _ = runtime.receive(frame(anchor: true, epoch: 700, sourceFrameID: 1))
        factory.runtimes[0].nextResult = { identity in
            .inputFailure(identity, stage: .decodeSubmit, status: -1)
        }

        let failed = runtime.receive(frame(
            anchor: false, epoch: 700, sourceFrameID: 2, captureTimeMs: 116
        ))
        guard case .rejected(.decoderRejected(.inputFailure)) = failed else {
            return XCTFail("expected synchronous decoder input failure, got \(failed)")
        }
        XCTAssertEqual(
            runtime.beginReliableRecovery(),
            .armed(decoderGeneration: generation(31))
        )
        XCTAssertEqual(runtime.snapshot().decoderGeneration, generation(31))
        XCTAssertEqual(runtime.snapshot().stream, .epoch(700))
        XCTAssertTrue(runtime.snapshot().awaitingAnchor)
        XCTAssertEqual(factory.runtimes[0].resets, [31])

        XCTAssertEqual(runtime.receive(frame(
            anchor: false, epoch: 700, sourceFrameID: 3, captureTimeMs: 132
        )), .rejected(.anchorRequired(proposed: .epoch(700))))
        XCTAssertEqual(factory.runtimes[0].submissions.count, 2)

        let recovered = runtime.receive(frame(
            anchor: true, epoch: 700, sourceFrameID: 4, captureTimeMs: 148
        ))
        guard case .frameSubmitted(let identity, .epoch(700), anchor: true) = recovered else {
            return XCTFail("expected exact accepted recovery anchor, got \(recovered)")
        }
        XCTAssertEqual(identity.generation, 31)
        XCTAssertFalse(runtime.snapshot().awaitingAnchor)
    }

    @MainActor
    func testFailedFirstIDRRetainsOneRecoveryAnchorAuthorization() throws {
        let factory = MediaOwnerFakeFactory()
        let runtime = owner(firstGeneration: 50, factory: factory)
        _ = runtime.receive(control(.videoConfig(config())))
        factory.runtimes[0].nextResult = { identity in
            .inputFailure(identity, stage: .decodeSubmit, status: -1)
        }

        guard case .rejected(.decoderRejected(.inputFailure)) = runtime.receive(frame(
            anchor: true, epoch: 800, sourceFrameID: 1
        )) else { return XCTFail("first IDR must report the decoder input failure") }
        XCTAssertNil(runtime.snapshot().stream)
        XCTAssertEqual(runtime.beginReliableRecovery(),
                       .armed(decoderGeneration: generation(51)))

        let recovered = runtime.receive(frame(
            anchor: true, epoch: 800, sourceFrameID: 2, captureTimeMs: 116
        ))
        guard case .frameSubmitted(let identity, .epoch(800), anchor: true) = recovered else {
            return XCTFail("next IDR must recover an unestablished stream, got \(recovered)")
        }
        XCTAssertEqual(identity.generation, 51)
        XCTAssertFalse(runtime.snapshot().awaitingAnchor)
    }
}

@MainActor
private final class MediaOwnerFakeFactory {
    var configurations: [MacPrivateReceiverVideoConfiguration] = []
    var runtimes: [MediaOwnerFakeRuntime] = []

    var value: MacPrivateReceiverMediaRuntimeFactory {
        .init { [unowned self] configuration, generation, _ in
            configurations.append(configuration)
            let runtime = MediaOwnerFakeRuntime(generation: generation)
            runtimes.append(runtime)
            return runtime
        }
    }
}

@MainActor
private final class MediaOwnerFakeRuntime: MacPrivateReceiverMediaRuntimeDriving {
    var generation: UInt64
    var submissions: [EncodedVideoAccessUnit] = []
    var resets: [UInt64] = []
    var rejectNext = false
    var nextResult: ((VideoAccessUnitIdentity) -> VideoDecoderSubmitResult)?

    init(generation: UInt64) { self.generation = generation }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        submissions.append(accessUnit)
        if let nextResult {
            self.nextResult = nil
            return nextResult(accessUnit.identity)
        }
        if rejectNext {
            rejectNext = false
            return .invalid(accessUnit.identity, reason: .malformedAnnexB)
        }
        return .accepted(accessUnit.identity)
    }

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        self.generation = generation
        resets.append(generation)
    }
}

@MainActor
private func owner(
    context: MacPrivateSessionControlWireContext = context(),
    firstGeneration: UInt64,
    factory: MediaOwnerFakeFactory
) -> MacPrivateReceiverMediaOwnerRuntime {
    var time: UInt64 = 1_000
    return .init(
        context: context,
        firstDecoderGeneration: generation(firstGeneration),
        factory: factory.value,
        nowUS: { time += 1; return time }
    )
}

private func context(
    owner: UInt64 = 7,
    wire: UInt64 = 70,
    session: UInt64 = 41
) -> MacPrivateSessionControlWireContext {
    .init(
        owner: MacReceiverTransportOwnerID(rawValue: owner)!,
        wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
        sessionGeneration: PortableSessionGeneration(rawValue: session)!
    )
}

private func generation(_ value: UInt64) -> MacPrivateReceiverDecoderGeneration {
    MacPrivateReceiverDecoderGeneration(rawValue: value)!
}

private func config(
    width: UInt16 = 2_880,
    height: UInt16 = 1_920,
    codec: MacPrivateReceiverVideoCodec = .hevc,
    lowLatency: Bool = true
) -> MacPrivateReceiverVideoConfiguration {
    .init(
        width: width, height: height, codec: codec, hdr: .off,
        lowLatency: lowLatency, refreshRate: 60
    )
}

private extension MacPrivateReceiverMediaOwnerOutcome {
    var isFrameSubmitted: Bool {
        if case .frameSubmitted = self { return true }
        return false
    }
}

private func control(
    _ event: MacPrivateReceiverMediaControlEvent,
    context: MacPrivateSessionControlWireContext = context()
) -> MacPrivateReceiverTaggedMediaControlEvent {
    .init(context: context, event: event)
}

private func frame(
    context: MacPrivateSessionControlWireContext = context(),
    anchor: Bool,
    epoch: UInt64,
    sourceFrameID: UInt32 = 1,
    captureTimeMs: UInt32 = 100,
    accessUnitSequence: UInt32 = 1
) -> MacPrivateReceiverAdmittedFrame {
    .init(context: context, frame: .video(
        flags: anchor ? FrameFlags.keyframe.rawValue : 0,
        meta: .init(
            isSynthetic: false,
            isKeyframe: anchor,
            sourceFrameID: sourceFrameID,
            captureTimeMs: captureTimeMs,
            accessUnitSeq: accessUnitSequence,
            streamEpoch: epoch
        ),
        accessUnit: Data([0, 0, 0, 1, anchor ? 0x65 : 0x41])
    ))
}
