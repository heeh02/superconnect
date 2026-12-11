import AppKit
import CoreVideo
import Foundation
import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateReverseSink
import SuperconnectProducer

/// Secure source → receiver media acceptance with the platform media path enabled.
///
/// The existing loopback product tests intentionally inject a media runtime so they can assert
/// admission, ordering and fail-closed behavior without VideoToolbox. This test keeps that same
/// ordered Session/SC-RECORD path, but supplies the production Mac media runtime: a real hardware
/// H.264 encoder emits an Annex-B AU, the receiver decrypts and admits the AU, VideoToolbox decodes
/// it, and the AppKit render surface accepts the resulting decoded image. It makes no window,
/// scan-out, latency or physical-device claim.
final class MacSourcePrivateReceiverNativeSecureMediaTests: XCTestCase {
    @MainActor
    func testSecureEncryptedH264ReachesRealDecodeAndRenderProgress() async throws {
        try requireCore()

        let capture = RealLoopbackMediaCapture()
        let harness = try MacSourcePrivateReceiverLoopbackHarness(
            mediaFactoryBuilder: capture.factoryBuilder
        )
        let source = try await harness.connectSource()
        source.sendVideoConfiguration(
            codec: "h264",
            lowLatency: false,
            refreshRate: 60,
            width: 320,
            height: 240
        )
        harness.settle()

        let encoder = VideoEncoder(
            width: 320,
            height: 240,
            fps: 30,
            bitrate: 4_000_000,
            codec: .h264
        )
        try startRoundTripEncoderOrSkip(encoder)
        defer { encoder.stop() }

        let sourceFrameID: UInt32 = 7_001
        let streamEpoch: UInt64 = 70_001
        var sendError: Error?
        var encodedAccessUnit: Data?
        encoder.onError = { message in
            Task { @MainActor in
                sendError = NSError(
                    domain: "superconnect.native-secure-media",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
        }
        encoder.onOutcome = { outcome in
            guard case .encoded(let accessUnit) = outcome else { return }
            Task { @MainActor in
                encodedAccessUnit = accessUnit.data
                do {
                    _ = try source.sendVideo(
                        wireVersion: VideoFrameMeta.latestVersion,
                        sourceFrameID: sourceFrameID,
                        captureTimeMs: max(1, accessUnit.token.captureTimeMs),
                        accessUnitSequence: UInt32(accessUnit.token.accessUnitSeq),
                        streamEpoch: streamEpoch,
                        anchor: accessUnit.isKeyframe,
                        accessUnit: accessUnit.data
                    )
                } catch {
                    sendError = error
                }
            }
        }

        let pixelBuffer = try VideoDecoderTests.makeBGRAPixelBuffer(
            width: 320,
            height: 240,
            shift: 23
        )
        encoder.encode(
            pixelBuffer,
            token: FrameToken(
                sourceFrameID: UInt64(sourceFrameID),
                accessUnitSeq: 1,
                submittedPTSSec: 0.001,
                isSynthetic: false
            ),
            forceKeyframe: true
        )

        try await harness.eventually("real receiver media did not decode and render the AU") {
            capture.observationEndedSourceFrameIDs.contains(UInt64(sourceFrameID))
        }

        XCTAssertNil(sendError)
        XCTAssertEqual(capture.observationEndedSourceFrameIDs, [UInt64(sourceFrameID)])
        guard let runtime = capture.runtimes.first else {
            return XCTFail("receiver never created the real Mac media runtime")
        }
        let snapshot = try runtime.snapshot(observedAtUS: 10_000_000)
        XCTAssertEqual(snapshot.stages.receiverComplete.count, 1)
        XCTAssertEqual(snapshot.stages.decoderSubmit.count, 1)
        XCTAssertEqual(snapshot.stages.decoderOutput.count, 1)
        XCTAssertEqual(snapshot.stages.renderCalled.count, 1)
        XCTAssertEqual(snapshot.stages.renderCalled.latestSourceFrameID, UInt64(sourceFrameID))
        XCTAssertEqual(snapshot.stages.presented.count, 0)
        XCTAssertTrue(capture.views.first?.isHealthy == true)
        if let encodedAccessUnit {
            XCTAssertFalse(harness.links[0].terminals.contains { terminal in
                terminal.direction == .sourceToReceiver
                    && terminal.record.range(of: encodedAccessUnit) != nil
            }, "encoded H.264 AU must cross the Session as ciphertext")
        } else {
            XCTFail("encoder did not produce an H.264 access unit")
        }
    }

    @MainActor
    func testSecureEncryptedH264OverProductionTCPReachesRealDecodeAndRenderProgress() async throws {
        try requireCore()

        let capture = RealLoopbackMediaCapture()
        let harness = try MacSourcePrivateReceiverTcpHarness(
            mediaFactoryBuilder: capture.factoryBuilder
        )
        defer { harness.stop() }
        let source = try await harness.connectSource()
        let transport = try XCTUnwrap(
            source.transport as? MacSourcePrivateReceiverObservedTcpTransport
        )
        defer {
            source.transport.stop()
        }

        source.sendVideoConfiguration(
            codec: "h264",
            lowLatency: false,
            refreshRate: 60,
            width: 320,
            height: 240
        )
        harness.settle()

        let encoder = VideoEncoder(
            width: 320,
            height: 240,
            fps: 30,
            bitrate: 4_000_000,
            codec: .h264
        )
        try startRoundTripEncoderOrSkip(encoder)
        defer { encoder.stop() }

        let sourceFrameID: UInt32 = 8_001
        let streamEpoch: UInt64 = 80_001
        var sendError: Error?
        var encodedAccessUnit: Data?
        var localOutcome: LoopbackLocalOutcomeRecorder?
        encoder.onError = { message in
            Task { @MainActor in
                sendError = NSError(
                    domain: "superconnect.native-secure-media-tcp",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
        }
        encoder.onOutcome = { outcome in
            guard case .encoded(let accessUnit) = outcome else { return }
            Task { @MainActor in
                encodedAccessUnit = accessUnit.data
                do {
                    localOutcome = try source.sendVideo(
                        wireVersion: VideoFrameMeta.latestVersion,
                        sourceFrameID: sourceFrameID,
                        captureTimeMs: max(1, accessUnit.token.captureTimeMs),
                        accessUnitSequence: UInt32(accessUnit.token.accessUnitSeq),
                        streamEpoch: streamEpoch,
                        anchor: accessUnit.isKeyframe,
                        accessUnit: accessUnit.data
                    )
                } catch {
                    sendError = error
                }
            }
        }

        let pixelBuffer = try VideoDecoderTests.makeBGRAPixelBuffer(
            width: 320,
            height: 240,
            shift: 31
        )
        encoder.encode(
            pixelBuffer,
            token: FrameToken(
                sourceFrameID: UInt64(sourceFrameID),
                accessUnitSeq: 1,
                submittedPTSSec: 0.001,
                isSynthetic: false
            ),
            forceKeyframe: true
        )

        try await harness.eventually("real TCP receiver media did not decode and render the AU") {
            capture.observationEndedSourceFrameIDs.contains(UInt64(sourceFrameID))
                && localOutcome?.values == [.submitted]
        }

        XCTAssertNil(sendError)
        XCTAssertEqual(capture.observationEndedSourceFrameIDs, [UInt64(sourceFrameID)])
        XCTAssertFalse(transport.sentRecords.isEmpty)
        guard let encodedAccessUnit else {
            return XCTFail("encoder did not produce an H.264 access unit")
        }
        XCTAssertFalse(
            transport.sentRecords.contains { $0.range(of: encodedAccessUnit) != nil },
            "encoded H.264 AU must not appear as plaintext on the TCP wire"
        )

        guard let runtime = capture.runtimes.first else {
            return XCTFail("receiver never created the real Mac media runtime")
        }
        let mediaSnapshot = try runtime.snapshot(observedAtUS: 10_000_000)
        XCTAssertEqual(mediaSnapshot.stages.receiverComplete.count, 1)
        XCTAssertEqual(mediaSnapshot.stages.decoderSubmit.count, 1)
        XCTAssertEqual(mediaSnapshot.stages.decoderOutput.count, 1)
        XCTAssertEqual(mediaSnapshot.stages.renderCalled.count, 1)
        XCTAssertEqual(
            mediaSnapshot.stages.renderCalled.latestSourceFrameID,
            UInt64(sourceFrameID)
        )
        XCTAssertEqual(mediaSnapshot.stages.presented.count, 0)
        XCTAssertTrue(capture.views.first?.isHealthy == true)

        let connection = try harness.snapshot().owners[source.context.owner]
        XCTAssertEqual(connection?.transportPhase, .active)
        XCTAssertTrue(connection?.sessionPhase == .ready || connection?.sessionPhase == .streaming)

        source.transport.stop()
        try await harness.eventually("production TCP owner did not release after close") {
            harness.releaseCount(for: source.context) == 1
        }
        harness.stop()
        try await harness.eventually("production TCP connection did not close") {
            guard let snapshot = try? harness.snapshot() else { return false }
            return snapshot.owners.isEmpty
        }
    }

    private func requireCore() throws {
        guard Session.usesRustSessionLifecycle,
              PortableSessionRuntime.usesPortableCore,
              PortableCapabilityRuntime.usesPortableCore,
              PortableListenerLifecycleRuntime.usesPortableCore,
              PortableAdmissionRuntime.usesPortableCore else {
            throw XCTSkip("secure receiver loopback requires active Rust ABIs")
        }
    }
}

/// Test-only wrapper that retains the production runtime's event callback while still satisfying
/// the media-owner adapter. The owner normally installs its progress callback directly on
/// `MacReceiverMediaRuntime`; this wrapper fans that callback out without replacing the event
/// stream used by the acceptance assertion.
@MainActor
private final class RealLoopbackMediaRuntime: MacPrivateReceiverMediaRuntimeDriving {
    let runtime: MacReceiverMediaRuntime
    let view: ReceiverVideoView
    private var progressObserver: (@MainActor () -> Void)?
    private(set) var events = [MacReceiverMediaRuntimeEvent]()

    init(
        configuration: MacPrivateReceiverVideoConfiguration,
        generation: UInt64,
        startedAtUS: UInt64
    ) throws {
        view = ReceiverVideoView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        runtime = try MacReceiverMediaRuntime(
            codec: ConsumerCodec.from(configuration.codec.rawValue),
            generation: generation,
            startedAtUS: startedAtUS,
            videoView: view
        )
        runtime.onEvent = { [weak self] event in
            self?.events.append(event)
            self?.progressObserver?()
        }
    }

    var generation: UInt64 { runtime.generation }

    func submitFromMediaOwner(
        _ accessUnit: EncodedVideoAccessUnit,
        receiverCompletedAtUS: UInt64
    ) throws -> VideoDecoderSubmitResult {
        try runtime.submit(accessUnit, receiverCompletedAtUS: receiverCompletedAtUS)
    }

    func resetFromMediaOwner(generation: UInt64, observedAtUS: UInt64) throws {
        _ = try runtime.reset(generation: generation, observedAtUS: observedAtUS)
    }

    func observeProgressFromMediaOwner(
        _ observer: @escaping @MainActor () -> Void
    ) {
        progressObserver = observer
    }

    func progressSnapshotFromMediaOwner(
        observedAtUS: UInt64
    ) throws -> PortableReceiverProgressSnapshot? {
        try runtime.snapshot(observedAtUS: observedAtUS)
    }

    func snapshot(observedAtUS: UInt64) throws -> PortableReceiverProgressSnapshot {
        try runtime.snapshot(observedAtUS: observedAtUS)
    }
}

@MainActor
private final class RealLoopbackMediaCapture {
    private(set) var runtimes = [RealLoopbackMediaRuntime]()
    private(set) var views = [ReceiverVideoView]()

    var observationEndedSourceFrameIDs: [UInt64] {
        runtimes.flatMap { runtime in
            runtime.events.compactMap { event in
                guard case .observationEnded(let identity) = event else { return nil }
                return identity.sourceFrameID
            }
        }
    }

    var factoryBuilder: MacSourcePrivateReceiverLoopbackHarness.MediaFactoryBuilder {
        { [weak self] _ in
            MacPrivateReceiverMediaRuntimeFactory {
                configuration, generation, startedAtUS in
                let runtime = try RealLoopbackMediaRuntime(
                    configuration: configuration,
                    generation: generation,
                    startedAtUS: startedAtUS
                )
                self?.runtimes.append(runtime)
                self?.views.append(runtime.view)
                return runtime
            }
        }
    }
}
