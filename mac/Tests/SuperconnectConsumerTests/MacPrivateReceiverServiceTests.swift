import AppKit
import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverServiceTests: XCTestCase {
    func testOwnerOpenInvalidatesCredentialRecoveryBeforeMainDelivery() {
        let deferred = DeferredMainActorOperations()
        let bridge = MacPrivateReceiverServiceCallbackBridge(enqueue: { operation in
            deferred.enqueue(operation)
        })
        let prior = bridge.credentialRecoveryFence.snapshot()

        bridge.connectionEvent(.ownerOpened(context(owner: 1, wire: 11, session: 21)))

        XCTAssertFalse(bridge.credentialRecoveryFence.matches(prior))
        XCTAssertEqual(deferred.count, 1)
    }

    func testCredentialRecoveryFenceLinearizesDeleteAgainstOwnerOpen() {
        let fence = MacPrivateReceiverCredentialRecoveryFence()
        fence.ownerOpened()
        let offerGeneration = fence.snapshot()
        let deletionStarted = DispatchSemaphore(value: 0)
        let allowDeletion = DispatchSemaphore(value: 0)
        let deletionFinished = DispatchSemaphore(value: 0)
        let ownerOpened = DispatchSemaphore(value: 0)
        let result = LockedBooleanResult()

        DispatchQueue(label: "test.credential-delete").async {
            result.set(fence.performIfCurrent(offerGeneration) {
                deletionStarted.signal()
                _ = allowDeletion.wait(timeout: .now() + 2)
                return true
            })
            deletionFinished.signal()
        }
        XCTAssertEqual(deletionStarted.wait(timeout: .now() + 2), .success)

        DispatchQueue(label: "test.owner-open").async {
            fence.ownerOpened()
            ownerOpened.signal()
        }
        XCTAssertEqual(
            ownerOpened.wait(timeout: .now() + 0.05),
            .timedOut,
            "new owner must not pass the destructive section before delete/readback completes"
        )

        allowDeletion.signal()
        XCTAssertEqual(deletionFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(ownerOpened.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(result.get(), true)
        XCTAssertFalse(fence.matches(offerGeneration))
    }

    @MainActor
    func testApplicationShutdownWorkIsTakenOnceAndStopsConnectionOnce() throws {
        let h = try ServiceHarness()
        XCTAssertEqual(h.service.start(), .applied)
        let a = context(owner: 1, wire: 11, session: 21)
        h.open(a, active: true, ready: true)

        let work = try XCTUnwrap(h.service.takeApplicationShutdownWork())
        XCTAssertNil(h.service.takeApplicationShutdownWork())
        XCTAssertEqual(h.service.lifecycle, .stopping)
        XCTAssertEqual(h.connection.stopCount, 0)

        work.perform()
        XCTAssertEqual(h.connection.peerCloses, [a], "application quit must send canonical Bye before transport stop")
        XCTAssertEqual(h.connection.stopCount, 1)
        XCTAssertEqual(h.service.lifecycle, .stopped)
    }

    @MainActor
    func testApplicationShutdownSendsByeToEveryReadyActiveOwner() throws {
        let h = try ServiceHarness()
        XCTAssertEqual(h.service.start(), .applied)
        let displayed = context(owner: 1, wire: 11, session: 21)
        let secondary = context(owner: 2, wire: 12, session: 22)
        h.open(displayed, active: true, ready: true)
        h.open(secondary, active: true, ready: true)

        let work = try XCTUnwrap(h.service.takeApplicationShutdownWork())
        work.perform()

        XCTAssertEqual(Set(h.connection.peerCloses), Set([displayed, secondary]))
        XCTAssertEqual(h.connection.stopCount, 1)
        XCTAssertEqual(h.service.lifecycle, .stopped)
    }

    @MainActor
    func testSingleInjectedSurfaceAndTerminalIdempotentLifecycle() throws {
        let h = try ServiceHarness()
        XCTAssertTrue(h.service.videoView === h.videoView)
        XCTAssertEqual(h.service.start(), .applied)
        XCTAssertEqual(h.service.start(), .unchanged)
        XCTAssertEqual(h.connection.startCount, 1)

        let a = context(owner: 1, wire: 11, session: 21)
        h.open(a, active: true, ready: true)
        h.sendControl(videoConfig(), to: a)
        XCTAssertEqual(h.media.runtimes.count, 1)

        var stopped = 0
        XCTAssertEqual(h.service.stop { stopped += 1 }, .applied)
        XCTAssertEqual(h.service.stop { stopped += 1 }, .unchanged)
        XCTAssertEqual(stopped, 2)
        XCTAssertEqual(h.connection.stopCount, 1)
        XCTAssertEqual(h.service.lifecycle, .stopped)
        XCTAssertEqual(h.service.start(), .terminal)
        XCTAssertEqual(h.connection.startCount, 1)
        XCTAssertEqual(h.mediaOwnerReleaseCount(a), 1)

        h.connection.emit(.ownerOpened(context(owner: 2, wire: 12, session: 22)))
        XCTAssertEqual(h.mediaOwnerCreateCount(), 1, "stopped service must ignore late callbacks")
    }

    @MainActor
    func testPreReadyMediaFailsClosedOnce() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: false, ready: false)

        h.sendControl(videoConfig(), to: a)
        h.sendVideo(to: a, sourceFrameID: 1, epoch: 7, anchor: true)

        XCTAssertEqual(h.connection.releases, [a])
        XCTAssertTrue(h.events.contains {
            guard case .routingRejected(.sessionNotReady(let value)) = $0 else { return false }
            return value == a
        })
        XCTAssertTrue(h.media.runtimes.isEmpty)
        XCTAssertEqual(h.service.presentation.stage, .failed)
    }

    @MainActor
    func testPostReadyCanonicalPingProducesPongForExactOwner() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)

        h.sendControl(Data(#"{"type":"ping","seq":7,"t0":123}"#.utf8), to: a)

        XCTAssertEqual(h.connection.pongs, [.init(context: a, sequence: 7, t0: 123)])
        XCTAssertTrue(h.connection.releases.isEmpty)
    }

    @MainActor
    func testMalformedHeartbeatReleasesOnlyItsOwner() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        let b = context(owner: 2, wire: 32, session: 42)
        h.open(a, active: true, ready: true)
        h.open(b, active: false, ready: true)

        h.sendControl(Data(#"{"type":"ping","seq":7,"t1":1}"#.utf8), to: a)

        XCTAssertEqual(h.connection.releases, [a])
        XCTAssertTrue(h.connection.pongs.isEmpty)
        XCTAssertTrue(h.events.contains {
            guard case .routingRejected(.malformedHeartbeat) = $0 else { return false }
            return true
        })
        XCTAssertNotNil(h.service.records[b.owner])
    }

    @MainActor
    func testInteractiveInputUsesRustOwnershipBeforeAuthenticatedSend() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(a, .remoteControl))

        XCTAssertTrue(h.service.beginInteractiveInput())
        XCTAssertEqual(h.service.inputOwnershipState, .remote)
        let event = InputEvent(
            type: InputType.touchDown.rawValue,
            tool: InputTool.mouse.rawValue,
            buttons: InputButtons.primary.rawValue,
            timestampMs: 1,
            x: 0.5,
            y: 0.5,
            pointerId: 1
        )
        h.service.sendInput(event)
        XCTAssertEqual(h.connection.inputEvents, [event])

        h.service.endInteractiveInput(reason: "focus_lost")
        XCTAssertEqual(h.connection.inputResetReasons, ["focus_lost"])
        XCTAssertEqual(h.service.inputOwnershipState, .local)
    }

    @MainActor
    func testInteractiveInputCanRearmAfterFocusReleaseOnSameSession() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(a, .remoteControl))

        XCTAssertTrue(h.service.beginInteractiveInput())
        h.service.endInteractiveInput(reason: "focus_lost")
        XCTAssertEqual(h.service.inputOwnershipState, .local)

        XCTAssertTrue(h.service.beginInteractiveInput(), "same-session focus regain must receive a fresh ownership generation")
    }

    @MainActor
    func testNonDisplayedOwnerPolicyCannotOverwriteDisplayedOwner() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let displayed = context(owner: 1, wire: 31, session: 41)
        let pending = context(owner: 2, wire: 32, session: 42)
        h.open(displayed, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(displayed, .remoteControl))
        XCTAssertEqual(h.service.negotiatedInputPolicy, .remoteControl)

        h.open(pending, active: false, ready: true)
        h.connection.emit(.inputPolicyResolved(pending, .viewOnly))

        XCTAssertEqual(h.service.negotiatedInputPolicy, .remoteControl)
        XCTAssertEqual(h.service.records[pending.owner]?.inputPolicy, .viewOnly)
    }

    @MainActor
    func testOwnerLossSettlesPendingResetAndDriverRelease() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(a, .remoteControl))
        XCTAssertTrue(h.service.beginInteractiveInput())

        h.connection.deferInputReset = true
        h.service.endInteractiveInput(reason: "focus_lost")
        XCTAssertEqual(h.service.inputOwnershipState, .releasing)
        h.connection.emit(.ownerReleased(a, .active))

        XCTAssertEqual(h.service.inputOwnershipState, .local)
        h.connection.completeDeferredInputReset(.applied)
        XCTAssertEqual(h.service.inputOwnershipState, .local)
    }

    @MainActor
    func testLateResetCompletionCannotReleaseReplacementLease() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let old = context(owner: 1, wire: 31, session: 41)
        h.open(old, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(old, .remoteControl))
        XCTAssertTrue(h.service.beginInteractiveInput())

        h.connection.deferInputReset = true
        h.service.endInteractiveInput(reason: "focus_lost")
        h.connection.emit(.ownerReleased(old, .active))

        let replacement = context(owner: 1, wire: 32, session: 42)
        h.open(replacement, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(replacement, .remoteControl))
        XCTAssertTrue(h.service.beginInteractiveInput())

        h.connection.completeDeferredInputReset(.applied)

        XCTAssertEqual(h.service.inputOwnershipState, .remote)
        XCTAssertEqual(h.service.inputOwnerContext, replacement)
    }

    @MainActor
    func testCommittedPeerPolicyRevocationReleasesCurrentInputLease() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)
        h.connection.emit(.inputPolicyResolved(a, .remoteControl))
        XCTAssertTrue(h.service.beginInteractiveInput())

        h.connection.emit(.inputPolicyResolved(a, .viewOnly))

        XCTAssertEqual(h.service.inputOwnershipState, .local)
        XCTAssertEqual(h.connection.inputResetReasons, ["input_policy_changed"])
    }

    @MainActor
    func testStopDisplayedPeerReleasesOnlyOwnerAndKeepsListenerRunning() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 31, session: 41)
        h.open(a, active: true, ready: true)

        h.connection.deferPeerClose = true
        h.service.stopDisplayedPeer()

        XCTAssertEqual(h.service.lifecycle, .running)
        XCTAssertEqual(h.connection.peerCloses, [a])
        XCTAssertTrue(h.connection.releases.isEmpty)
        h.connection.completeDeferredPeerClose(.applied)
        XCTAssertEqual(h.connection.releases, [a])
        XCTAssertTrue(h.connection.startCount == 1)
    }

    @MainActor
    func testActiveOwnerSurvivesFailedPendingOwner() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 1, wire: 51, session: 61)
        let b = context(owner: 2, wire: 52, session: 62)
        h.open(a, active: true, ready: true)
        h.sendControl(videoConfig(), to: a)
        h.sendVideo(to: a, sourceFrameID: 1, epoch: 77, anchor: true)
        h.completeDecode()
        XCTAssertEqual(h.service.presentation.stage, .streaming)

        h.open(b, active: false, ready: false)
        h.connection.emit(.ownerFailed(b, .connection("pending auth failed")))
        h.connection.emit(.ownerReleased(b, .pending))

        XCTAssertEqual(h.service.presentation.stage, .streaming)
        XCTAssertEqual(h.service.presentation.connection.sessionGeneration, 61)
        XCTAssertEqual(h.mediaOwnerReleaseCount(b), 1)
        XCTAssertEqual(h.mediaOwnerReleaseCount(a), 0)
        h.sendVideo(to: a, sourceFrameID: 2, epoch: 77, anchor: false)
        XCTAssertEqual(h.media.runtimes[0].submissions.count, 2)
        XCTAssertTrue(h.connection.releases.isEmpty)
    }

    @MainActor
    func testReconnectAndCodecRebuildUseUniqueDecoderGenerations() throws {
        let h = try ServiceHarness(firstDecoderGeneration: 100)
        _ = h.service.start()
        let a = context(owner: 1, wire: 71, session: 81)
        h.open(a, active: true, ready: true)
        h.sendControl(videoConfig(width: 2_880, height: 1_920), to: a)
        h.sendControl(videoConfig(width: 1_920, height: 1_080), to: a)
        XCTAssertEqual(h.media.runtimes.map(\.generation), [100, 101])
        h.connection.emit(.ownerReleased(a, .active))

        let reconnect = context(owner: 1, wire: 72, session: 82)
        h.open(reconnect, active: true, ready: true)
        h.connection.emit(.ownerReleased(a, .active))
        h.sendControl(videoConfig(width: 1_280, height: 720), to: reconnect)

        XCTAssertEqual(h.media.runtimes.map(\.generation), [100, 101, 102])
        XCTAssertEqual(h.service.presentation.connection.sessionGeneration, 82)
        XCTAssertEqual(h.mediaOwnerReleaseCount(a), 1)
        XCTAssertEqual(h.mediaOwnerReleaseCount(reconnect), 0)
    }

    @MainActor
    func testDisplayedOwnerReleaseClearsSurfaceButPendingOwnerReleaseDoesNot() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let displayed = context(owner: 1, wire: 71, session: 81)
        h.open(displayed, active: true, ready: true)
        XCTAssertEqual(h.videoView.flushCountForTesting, 0)

        h.connection.emit(.ownerReleased(displayed, .active))
        XCTAssertEqual(h.videoView.flushCountForTesting, 1)

        let reconnect = context(owner: 1, wire: 72, session: 82)
        h.open(reconnect, active: true, ready: true)
        let pending = context(owner: 2, wire: 73, session: 83)
        h.open(pending, active: false, ready: false)
        h.connection.emit(.ownerReleased(pending, .pending))
        XCTAssertEqual(h.videoView.flushCountForTesting, 1)
        XCTAssertEqual(h.service.presentation.connection.sessionGeneration, 82)
    }

    @MainActor
    func testStoppingServiceClearsDisplayedSurface() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        h.open(context(owner: 4, wire: 74, session: 84), active: true, ready: true)

        XCTAssertEqual(h.service.stop(), .applied)
        XCTAssertEqual(h.videoView.flushCountForTesting, 1)
    }

    @MainActor
    func testConfigEpochAnchorRecoveryAndHonestProgressProjection() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 3, wire: 91, session: 101)
        h.open(a, active: true, ready: true)
        XCTAssertEqual(h.service.presentation.stage, .preparingMedia)

        h.sendControl(videoConfig(), to: a)
        XCTAssertEqual(h.service.presentation.stage, .awaitingAnchor)
        h.sendControl(videoEpoch(77), to: a)
        h.sendVideo(to: a, sourceFrameID: 1, epoch: 77, anchor: true)

        XCTAssertEqual(h.service.presentation.stage, .awaitingAnchor)
        h.completeDecode()
        XCTAssertEqual(h.service.presentation.stage, .streaming)
        XCTAssertEqual(h.service.presentation.connection.streamEpoch, 77)
        if PortableReceiverProgressRuntime.usesPortableCore {
            XCTAssertEqual(h.service.presentation.progress.receiverComplete, .observed(1))
            XCTAssertEqual(h.service.presentation.progress.decoderSubmitted, .observed(1))
            XCTAssertEqual(h.service.presentation.progress.decoderOutput, .observed(1))
            XCTAssertEqual(h.service.presentation.progress.renderCalled, .observed(1))
        } else {
            XCTAssertEqual(h.service.presentation.progress.receiverComplete, .unavailable)
        }
        XCTAssertEqual(h.service.presentation.progress.presented, .unavailable)

        h.sendControl(recoveryAnchor(epoch: 78, recoveryID: 9, sourceFrameID: 2), to: a)
        XCTAssertEqual(h.service.presentation.stage, .recovering)
        h.sendVideo(to: a, sourceFrameID: 2, epoch: 78, anchor: true)
        XCTAssertEqual(h.service.presentation.stage, .recovering)
        h.completeDecode()
        XCTAssertEqual(h.service.presentation.stage, .streaming)
        XCTAssertEqual(h.service.presentation.connection.streamEpoch, 78)
        XCTAssertEqual(h.media.runtimes[0].resets, [101])
        XCTAssertTrue(h.events.contains {
            guard case .mediaControl(_, .videoEpochRecorded(let epoch)) = $0 else {
                return false
            }
            return epoch.epoch == 77
        })
    }

    @MainActor
    func testFirstRuntimeAcceptedAccessUnitStartsExactSessionOnce() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 13, wire: 213, session: 313)
        h.open(a, active: true, ready: true)
        h.sendControl(videoConfig(), to: a)

        h.sendVideo(to: a, sourceFrameID: 1, epoch: 77, anchor: false)
        XCTAssertTrue(h.connection.streamingStarts.isEmpty,
                      "anchor-rejected AU must not start Session streaming")

        h.sendVideo(to: a, sourceFrameID: 2, epoch: 77, anchor: true)
        h.sendVideo(to: a, sourceFrameID: 3, epoch: 77, anchor: false)
        XCTAssertEqual(h.connection.streamingStarts, [a],
                       "first accepted AU must notify the exact owner/generation once")

        let stale = context(owner: 13, wire: 214, session: 314)
        h.sendVideo(to: stale, sourceFrameID: 4, epoch: 78, anchor: true)
        XCTAssertEqual(h.connection.streamingStarts, [a],
                       "stale owner/generation must not notify Session streaming")
    }

    @MainActor
    func testInputIsDecodedToTypedCallbackAndMalformedInputReleasesExactOwner() throws {
        let h = try ServiceHarness()
        _ = h.service.start()
        let a = context(owner: 4, wire: 111, session: 121)
        h.open(a, active: true, ready: true)
        h.sendControl(videoConfig(), to: a)
        h.sendVideo(to: a, sourceFrameID: 1, epoch: 1, anchor: true)
        h.completeDecode()
        let input = InputEvent(
            type: InputType.touchMove.rawValue,
            tool: InputTool.pen.rawValue,
            timestampMs: 99,
            x: 0.25,
            y: 0.75,
            pressure: 0.5,
            pointerId: 7
        )

        h.connection.admit(.init(
            context: a,
            frame: .input(flags: 0, payload: InputCodec.encode(input))
        ))
        XCTAssertEqual(h.inputs, [.init(context: a, event: input)])
        XCTAssertEqual(h.service.presentation.snapshot.control, .remote)

        h.connection.admit(.init(
            context: a,
            frame: .input(flags: 1, payload: InputCodec.encode(input))
        ))
        XCTAssertEqual(h.connection.releases, [a])
        XCTAssertTrue(h.events.contains {
            guard case .routingRejected(.invalidInputFlags(1)) = $0 else { return false }
            return true
        })
    }

    @MainActor
    func testListenerApprovalAndCommittedProjectionReachOnlyRustSnapshot() throws {
        let h = try ServiceHarness(projection: .mirror)
        _ = h.service.start()
        h.connection.emit(.listener(.starting))
        XCTAssertEqual(h.service.presentation.snapshot.phase, .listening)
        XCTAssertFalse(h.service.presentation.snapshot.listenerReady)
        h.connection.emit(.listener(.listening))
        XCTAssertTrue(h.service.presentation.snapshot.listenerReady)

        let a = context(owner: 8, wire: 201, session: 301)
        h.open(a, active: false, ready: false)
        let request = approvalRequest(context: a)
        h.service.approvalRequested(request)
        XCTAssertEqual(h.service.presentation.snapshot.phase, .awaitingApproval)
        h.service.approvalCompleted(request, result: .success(false))
        XCTAssertEqual(h.service.presentation.snapshot.phase, .listening)
        XCTAssertEqual(h.service.presentation.snapshot.reason, .approvalRejected)
        h.connection.emit(.ownerReleased(a, .pending))

        let b = context(owner: 9, wire: 202, session: 302)
        h.open(b, active: true, ready: true)
        XCTAssertEqual(h.service.presentation.snapshot.projection, .mirror)
        XCTAssertEqual(h.service.presentation.snapshot.phase, .preparingMedia)
    }

    @MainActor
    func testCachedFailureForgetsOnlyExactPeerAndKeepsListenerRunning() throws {
        let store = InMemoryPairSecretStore()
        let target = try PortableSessionIdentity("android-peer-7c5b")
        let other = try PortableSessionIdentity("windows-peer")
        let targetSecret = Data(repeating: 0x31, count: 32)
        let otherSecret = Data(repeating: 0x42, count: 32)
        XCTAssertEqual(store.storeIfAbsent(targetSecret, for: target.rawValue), .inserted)
        XCTAssertEqual(store.storeIfAbsent(otherSecret, for: other.rawValue), .inserted)
        let h = try ServiceHarness(pairSecretStore: store)
        _ = h.service.start()
        let failed = context(owner: 7, wire: 71, session: 81)
        h.open(failed, active: false, ready: false)

        h.connection.emit(.cachedCredentialAuthenticationFailed(.init(
            context: failed,
            peer: target
        )))
        XCTAssertNil(h.service.credentialRecovery, "action must wait for exact owner release")
        h.connection.emit(.ownerReleased(failed, .pending))

        let offer = try XCTUnwrap(h.service.credentialRecovery)
        XCTAssertFalse(offer.deviceLabel.contains(target.rawValue))
        XCTAssertTrue(offer.peerFingerprint.range(
            of: #"^[0-9A-F]{4}-[0-9A-F]{4}$"#,
            options: .regularExpression
        ) != nil)
        XCTAssertEqual(h.service.forgetCredential(offerID: offer.id), .removed)
        XCTAssertNil(store.secret(for: target.rawValue))
        XCTAssertEqual(store.secret(for: other.rawValue), otherSecret)
        XCTAssertNil(h.service.credentialRecovery)
        XCTAssertEqual(h.service.lifecycle, .running)
        XCTAssertEqual(h.connection.stopCount, 0)
    }

    @MainActor
    func testStaleRecoveryActionCannotDeleteAfterReplacementOwnerOpens() throws {
        let store = InMemoryPairSecretStore()
        let peer = try PortableSessionIdentity("android-peer-stale")
        let secret = Data(repeating: 0x51, count: 32)
        XCTAssertEqual(store.storeIfAbsent(secret, for: peer.rawValue), .inserted)
        let h = try ServiceHarness(pairSecretStore: store)
        _ = h.service.start()
        let failed = context(owner: 7, wire: 71, session: 81)
        h.open(failed, active: false, ready: false)
        h.connection.emit(.cachedCredentialAuthenticationFailed(.init(
            context: failed,
            peer: peer
        )))
        h.connection.emit(.ownerReleased(failed, .pending))
        let staleID = try XCTUnwrap(h.service.credentialRecovery?.id)

        let replacement = context(owner: 7, wire: 72, session: 82)
        h.open(replacement, active: false, ready: false)

        XCTAssertNil(h.service.credentialRecovery)
        XCTAssertEqual(h.service.forgetCredential(offerID: staleID), .stale)
        XCTAssertEqual(store.secret(for: peer.rawValue), secret)
    }

    @MainActor
    func testRemovalFailureRetainsExactCredentialAndVisibleError() throws {
        let peer = try PortableSessionIdentity("android-peer-retained")
        let other = try PortableSessionIdentity("other-peer-retained")
        let store = RefusingPairSecretStore(entries: [
            peer.rawValue: Data(repeating: 0x61, count: 32),
            other.rawValue: Data(repeating: 0x62, count: 32),
        ])
        let h = try ServiceHarness(pairSecretStore: store)
        _ = h.service.start()
        let failed = context(owner: 9, wire: 91, session: 101)
        h.open(failed, active: false, ready: false)
        h.connection.emit(.cachedCredentialAuthenticationFailed(.init(
            context: failed,
            peer: peer
        )))
        h.connection.emit(.ownerReleased(failed, .pending))
        let offer = try XCTUnwrap(h.service.credentialRecovery)

        XCTAssertEqual(
            h.service.forgetCredential(offerID: offer.id),
            .failed(.init("credential_remove_failed"))
        )
        XCTAssertNotNil(store.secret(for: peer.rawValue))
        XCTAssertNotNil(store.secret(for: other.rawValue))
        XCTAssertEqual(h.service.credentialRecovery?.id, offer.id)
        XCTAssertEqual(h.service.credentialRecovery?.removalFailed, true)
    }

    @MainActor
    func testMissingCredentialNeverProducesRecoveryAction() throws {
        let h = try ServiceHarness(pairSecretStore: InMemoryPairSecretStore())
        _ = h.service.start()
        let failed = context(owner: 3, wire: 31, session: 41)
        h.open(failed, active: false, ready: false)
        h.connection.emit(.cachedCredentialAuthenticationFailed(.init(
            context: failed,
            peer: try PortableSessionIdentity("android-peer-missing")
        )))
        h.connection.emit(.ownerReleased(failed, .pending))

        XCTAssertNil(h.service.credentialRecovery)
    }

    @MainActor
    func testSuccessfulForgetMakesNextSessionRequestFreshApproval() throws {
        guard PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust session ABI is disabled")
        }
        let store = InMemoryPairSecretStore()
        let peer = try PortableSessionIdentity("android-peer-fresh")
        XCTAssertEqual(
            store.storeIfAbsent(Data(repeating: 0x71, count: 32), for: peer.rawValue),
            .inserted
        )
        let h = try ServiceHarness(pairSecretStore: store)
        _ = h.service.start()
        let failed = context(owner: 5, wire: 51, session: 61)
        h.open(failed, active: false, ready: false)
        h.connection.emit(.cachedCredentialAuthenticationFailed(.init(
            context: failed,
            peer: peer
        )))
        h.connection.emit(.ownerReleased(failed, .pending))
        let offer = try XCTUnwrap(h.service.credentialRecovery)
        XCTAssertEqual(h.service.forgetCredential(offerID: offer.id), .removed)

        let log = ResponderDriverTestLog()
        let transport = FakeResponderTransport(log: log)
        let approval = RecordingResponderApproval()
        let driver = try MacPrivateResponderSessionDriver(
            configuration: .init(
                generation: PortableSessionGeneration(rawValue: 91)!,
                firstOperationID: PortableSessionOperationID(rawValue: 100)!,
                localEnrollmentKey: PortableSessionArtifactID(rawValue: 60)!,
                side: .responder,
                mediaRole: .receiver,
                origin: .mutualAuthenticationRequired,
                localIdentity: try PortableSessionIdentity("mac-sink")
            ),
            transport: transport,
            timer: FakeResponderTimer(),
            credentialStore: MacPrivateResponderPairSecretCredentialStore(
                store: store,
                scheduler: ImmediateResponderWorkScheduler()
            ),
            approval: approval,
            cryptography: FakeResponderCrypto(),
            admission: FakeResponderAdmission(log: log),
            capability: FakeResponderCapability(),
            observer: FakeResponderObserver()
        )
        driver.start()
        driver.receiveHello(
            peer: peer.rawValue,
            authVersion: 1,
            recordVersion: 1,
            peerEnrollmentPublicKey: Data([4]) + Data(repeating: 0x21, count: 64)
        )

        XCTAssertEqual(approval.peers, [peer.rawValue])
        XCTAssertEqual(transport.helloAcks.first?.enrollment, true)
        XCTAssertNotNil(transport.helloAcks.first?.localEnrollmentPublicKey)
    }
}

@MainActor
private final class ServiceHarness {
    let connection = FakeServiceConnection()
    let media = FakeServiceMediaFactory()
    let videoView = ReceiverVideoView(frame: .zero)
    let service: MacPrivateReceiverService
    let observations: ServiceObservations

    var events: [MacPrivateReceiverServiceEvent] { observations.events }
    var inputs: [MacPrivateReceiverInputFrame] { observations.inputs }

    init(
        firstDecoderGeneration: UInt64 = 100,
        projection: PortableCapabilityProjection = .extend,
        pairSecretStore: any PairSecretStore = InMemoryPairSecretStore()
    ) throws {
        let observations = ServiceObservations()
        self.observations = observations
        let connection = self.connection
        let clock = ServiceClock()
        service = try MacPrivateReceiverService(
            firstDecoderGeneration: MacPrivateReceiverDecoderGeneration(
                rawValue: firstDecoderGeneration
            )!,
            projection: projection,
            pairSecretStore: pairSecretStore,
            videoView: videoView,
            connectionFactory: .init { callbacks in
                connection.callbacks = callbacks
                return connection
            },
            mediaFactory: media.factory,
            callbacks: .init(
                onEvent: { observations.events.append($0) },
                onInput: { observations.inputs.append($0) },
                onPresentation: { observations.presentations.append($0) }
            ),
            nowUS: clock.now,
            callbackEnqueue: { operation in
                MainActor.assumeIsolated { operation() }
            }
        )
        // The test harness installs the same native callback seam as the compact AppKit surface;
        // the service must not treat a Rust install effect alone as driver readiness.
        videoView.onInputEvent = { _ in }
        videoView.onInputReset = { _ in }
    }

    func open(
        _ context: MacPrivateSessionControlWireContext,
        active: Bool,
        ready: Bool
    ) {
        connection.emit(.ownerOpened(context))
        if active { connection.emit(.ownerPhaseChanged(context, .active)) }
        if ready {
            connection.emit(.capabilityCommitted(context))
            connection.emit(.sessionReady(context))
        }
    }

    func sendControl(_ payload: Data, to context: MacPrivateSessionControlWireContext) {
        connection.control(.init(context: context, flags: 0, payload: payload))
    }

    func sendVideo(
        to context: MacPrivateSessionControlWireContext,
        sourceFrameID: UInt32,
        epoch: UInt64,
        anchor: Bool
    ) {
        connection.admit(.init(
            context: context,
            frame: .video(
                flags: anchor ? FrameFlags.keyframe.rawValue : 0,
                meta: .init(
                    isSynthetic: false,
                    isKeyframe: anchor,
                    sourceFrameID: sourceFrameID,
                    captureTimeMs: sourceFrameID * 16,
                    accessUnitSeq: sourceFrameID,
                    streamEpoch: epoch
                ),
                accessUnit: Data([0, 0, 0, 1, anchor ? 0x26 : 0x02])
            )
        ))
    }

    func mediaOwnerCreateCount() -> Int {
        events.filter { if case .mediaOwnerCreated = $0 { true } else { false } }.count
    }

    func completeDecode() {
        media.runtimes.last?.completeLatestDecode()
    }

    func mediaOwnerReleaseCount(_ context: MacPrivateSessionControlWireContext) -> Int {
        events.filter {
            guard case .mediaOwnerReleased(let value) = $0 else { return false }
            return value == context
        }.count
    }
}

private final class FakeServiceConnection: MacPrivateReceiverConnectionDriving, @unchecked Sendable {
    struct SentPong: Equatable {
        let context: MacPrivateSessionControlWireContext
        let sequence: UInt64
        let t0: UInt64?
    }

    private let lock = NSLock()
    var callbacks = MacPrivateReceiverConnectionCallbacks()
    private(set) var startCount = 0
    nonisolated(unsafe) private var stops = 0
    private(set) var releases = [MacPrivateSessionControlWireContext]()
    private(set) var pongs = [SentPong]()
    private(set) var inputEvents = [InputEvent]()
    private(set) var inputResetReasons = [String]()
    private(set) var peerCloses = [MacPrivateSessionControlWireContext]()
    private(set) var streamingStarts = [MacPrivateSessionControlWireContext]()
    var deferInputReset = false
    private var deferredInputResetCompletion:
        ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    var deferPeerClose = false
    private var deferredPeerCloseCompletion:
        ((MacPrivateReceiverConnectionCommandResult) -> Void)?

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }

    func start() { startCount += 1 }

    nonisolated func stop(completion: (() -> Void)?) {
        lock.lock()
        stops += 1
        lock.unlock()
        completion?()
    }

    func wirelessEndpointAvailable(_: PortableListenerEndpointGeneration) {}
    func wirelessEndpointChanged(_: PortableListenerEndpointGeneration) {}
    func wirelessEndpointUnavailable(_: PortableListenerEndpointGeneration) {}

    func streamingStarted(context: MacPrivateSessionControlWireContext) {
        streamingStarts.append(context)
    }

    func release(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        releases.append(context)
        completion?(.applied)
    }

    func sendPong(
        context: MacPrivateSessionControlWireContext,
        sequence: UInt64,
        t0: UInt64?,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        pongs.append(.init(context: context, sequence: sequence, t0: t0))
        completion?(.applied)
    }

    func sendInput(
        context: MacPrivateSessionControlWireContext,
        event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        inputEvents.append(event)
        completion?(.applied)
    }

    func sendInputReset(
        context: MacPrivateSessionControlWireContext,
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        inputResetReasons.append(reason)
        if deferInputReset {
            deferredInputResetCompletion = completion
            return
        }
        completion?(.applied)
    }

    func sendPeerClose(
        context: MacPrivateSessionControlWireContext,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)?
    ) {
        peerCloses.append(context)
        if deferPeerClose {
            deferredPeerCloseCompletion = completion
            return
        }
        completion?(.applied)
    }

    func completeDeferredPeerClose(
        _ result: MacPrivateReceiverConnectionCommandResult
    ) {
        let completion = deferredPeerCloseCompletion
        deferredPeerCloseCompletion = nil
        completion?(result)
    }

    func completeDeferredInputReset(
        _ result: MacPrivateReceiverConnectionCommandResult
    ) {
        let completion = deferredInputResetCompletion
        deferredInputResetCompletion = nil
        completion?(result)
    }

    func emit(_ event: MacPrivateReceiverConnectionEvent) { callbacks.onEvent(event) }
    func admit(_ frame: MacPrivateReceiverAdmittedFrame) { callbacks.onAdmittedFrame(frame) }
    func control(_ value: MacPrivateReceiverPostReadyControl) {
        callbacks.onPostReadyControl(value)
    }
}

@MainActor
private final class FakeServiceMediaFactory {
    private(set) var runtimes = [FakeServiceMediaRuntime]()

    var factory: MacPrivateReceiverMediaRuntimeFactory {
        .init { [weak self] _, generation, startedAtUS in
            let runtime = FakeServiceMediaRuntime(
                generation: generation,
                startedAtUS: startedAtUS
            )
            self?.runtimes.append(runtime)
            return runtime
        }
    }
}

@MainActor
private final class FakeServiceMediaRuntime: MacPrivateReceiverMediaRuntimeDriving {
    private(set) var generation: UInt64
    private(set) var submissions = [EncodedVideoAccessUnit]()
    private(set) var resets = [UInt64]()
    private let progress: PortableReceiverProgressRuntime?
    private var progressObserver: (@MainActor () -> Void)?
    private var latestSubmitAtUS: UInt64 = 0

    init(generation: UInt64, startedAtUS: UInt64) {
        self.generation = generation
        progress = try? PortableReceiverProgressRuntime(
            generation: generation,
            startedAtUS: startedAtUS
        )
    }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        submissions.append(accessUnit)
        latestSubmitAtUS = receiverCompletedAtUS + 1
        if let progress {
            _ = try progress.apply(.receiverComplete(
                generation: generation,
                sourceFrameID: accessUnit.identity.sourceFrameID,
                observedAtUS: receiverCompletedAtUS,
                anchor: accessUnit.isAnchor
            ))
            _ = try progress.apply(.decoderSubmit(
                generation: generation,
                sourceFrameID: accessUnit.identity.sourceFrameID,
                observedAtUS: receiverCompletedAtUS + 1
            ))
        }
        return .accepted(accessUnit.identity)
    }

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        if let progress {
            _ = try progress.apply(.reset(generation: generation, observedAtUS: observedAtUS))
        }
        self.generation = generation
        resets.append(generation)
    }

    func observeProgressFromMediaOwner(_ observer: @escaping @MainActor () -> Void) {
        progressObserver = observer
    }

    func completeLatestDecode() {
        guard let accessUnit = submissions.last, let progress else { return }
        let frame = accessUnit.identity.sourceFrameID
        _ = try? progress.apply(.decoderOutput(
            generation: generation,
            sourceFrameID: frame,
            observedAtUS: latestSubmitAtUS + 1
        ))
        _ = try? progress.apply(.renderCalled(
            generation: generation,
            sourceFrameID: frame,
            observedAtUS: latestSubmitAtUS + 2
        ))
        _ = try? progress.apply(.observationEnded(
            generation: generation,
            sourceFrameID: frame,
            observedAtUS: latestSubmitAtUS + 3
        ))
        progressObserver?()
    }

    func progressSnapshotFromMediaOwner(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        try progress?.snapshot(observedAtUS: observedAtUS)
    }
}

private final class ServiceObservations {
    var events = [MacPrivateReceiverServiceEvent]()
    var inputs = [MacPrivateReceiverInputFrame]()
    var presentations = [MacPrivateReceiverDashboardPresentation]()
}

private final class ServiceClock {
    private var value: UInt64 = 1_000

    func now() -> UInt64 {
        defer { value += 10 }
        return value
    }
}

private final class RefusingPairSecretStore: PairSecretStore {
    private var entries: [String: Data]

    init(entries: [String: Data]) { self.entries = entries }

    func secret(for peerId: String) -> Data? { entries[peerId] }

    func storeIfAbsent(_ secret: Data, for peerId: String) -> PairSecretStoreWriteResult {
        if let existing = entries[peerId] {
            return existing == secret ? .unchanged : .conflict
        }
        entries[peerId] = secret
        return .inserted
    }

    func remove(for peerId: String) {}
}

private final class DeferredMainActorOperations: @unchecked Sendable {
    private let lock = NSLock()
    private var operations = [@MainActor @Sendable () -> Void]()

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return operations.count
    }

    func enqueue(_ operation: @escaping @MainActor @Sendable () -> Void) {
        lock.lock()
        operations.append(operation)
        lock.unlock()
    }
}

private final class LockedBooleanResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    func set(_ value: Bool?) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class ImmediateResponderWorkScheduler: MacPrivateResponderWorkScheduling {
    func schedule(_ work: @escaping () -> Void) { work() }
}

private final class RecordingResponderApproval: MacPrivateResponderEnrollmentApproving {
    private(set) var peers = [String]()

    func requestApproval(
        context: MacPrivateResponderOperationContext,
        peer: String,
        peerEnrollmentPublicKey: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) {
        peers.append(peer)
        completion(.init(context: context, result: .success(true)))
    }
}

private func context(
    owner: UInt64,
    wire: UInt64,
    session: UInt64
) -> MacPrivateSessionControlWireContext {
    .init(
        owner: MacReceiverTransportOwnerID(rawValue: owner)!,
        wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
        sessionGeneration: PortableSessionGeneration(rawValue: session)!
    )
}

private func approvalRequest(
    context: MacPrivateSessionControlWireContext
) -> MacPrivateResponderEnrollmentApprovalRequest {
    .init(
        ownerContext: context,
        operationContext: .init(
            generation: context.sessionGeneration,
            operation: PortableSessionOperationID(rawValue: 1)!
        ),
        peer: try! PortableSessionIdentity("tablet-host"),
        peerEnrollmentPublicKey: Data([4, 1, 2, 3])
    )
}

private func videoConfig(width: Int = 2_880, height: Int = 1_920) -> Data {
    VideoConfigControl(width: width, height: height, refreshRate: 60, lowLatency: true)!
        .wirePayload!
}

private func videoEpoch(_ epoch: UInt32) -> Data {
    Data(#"{"type":"video_epoch","videoEpoch":\#(epoch),"firstFrameSeq":1}"#.utf8)
}

private func recoveryAnchor(
    epoch: UInt64,
    recoveryID: UInt64,
    sourceFrameID: UInt32
) -> Data {
    let epochHi = UInt32(epoch >> 32)
    let epochLo = UInt32(epoch & UInt64(UInt32.max))
    let recoveryHi = UInt32(recoveryID >> 32)
    let recoveryLo = UInt32(recoveryID & UInt64(UInt32.max))
    return Data(#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":\#(epochHi),"streamGenerationLo":\#(epochLo),"recoveryIdHi":\#(recoveryHi),"recoveryIdLo":\#(recoveryLo),"sourceFrameId":\#(sourceFrameID)}"#.utf8)
}
