import CoreVideo
import Foundation
import XCTest
@testable import SuperconnectCore
import SuperconnectProducer

/// Explicitly opt-in Mac-source → Android-emulator acceptance.
///
/// The Android side owns the test-only receiver composition. This test owns only the Mac source:
/// it dials the supplied endpoint with the production TcpTransport, performs the normal Session
/// handshake using a test-only paired secret, seals synthetic H.264 access units as SC-RECORD-v1,
/// and waits for the receiver's existing progress report. It never captures a private display,
/// changes commercial authorization, or treats a local send completion as peer presentation.
final class MacSourcePrivateReceiverAndroidLabTests: XCTestCase {
    private static let receiverPeerID = "android-lab-receiver"
    private static let sourcePeerID = "mac-source"
    private static let sharedSecret = Data(repeating: 0x5a, count: 32)
    private static let frameIDs = (0 ..< 10).map { UInt32(90_001 + $0) }

    @MainActor
    func testOptInSecureH264ToAndroidLabReceiver() async throws {
        let target = try AndroidLabTarget.load()
        let timeout = try AndroidLabTarget.timeout()
        try requireCore()

        print("[android-lab] optIn=true host=\(target.host) port=\(target.port) "
            + "transport=tcp codec=h264 hdr=off projection=mirror input=viewOnly")

        let secrets = InMemoryPairSecretStore()
        precondition(
            secrets.storeIfAbsent(Self.sharedSecret, for: Self.receiverPeerID) == .inserted,
            "test-only Android lab secret fixture was not installed"
        )
        let transport = MacSourcePrivateReceiverObservedTcpTransport(
            host: target.host,
            port: target.port
        )
        let source = try MacSourcePrivateReceiverEndpoint(
            context: .init(
                owner: .init(rawValue: 1)!,
                wireGeneration: .init(rawValue: 1)!,
                sessionGeneration: .init(rawValue: 90_001)!
            ),
            transport: transport,
            secretStore: secrets
        )
        let progress = LoopbackValueBox<ReceiverProgress>()
        let closed = LoopbackCount()
        source.session.onReceiverProgress = { [progress] value in progress.set(value) }
        source.session.onClosed = { [closed] in closed.increment() }
        source.start()
        defer { source.transport.stop() }

        do {
            try await waitUntil("source Session did not reach authenticated Ready", timeout: 5) {
                source.sourceReady.current == 1
                    && source.session.hasAuthenticatedRecords
            }
        } catch {
            print("[android-lab] ownReady=false sourceErrors=\(source.sourceErrors.values)")
            throw error
        }
        XCTAssertEqual(source.session.localIdentity.rawValue, Self.sourcePeerID)
        XCTAssertEqual(source.session.peerId, Self.receiverPeerID)
        XCTAssertTrue(source.session.hasAuthenticatedRecords)
        print("[android-lab] ownReady=true sourcePeerID=\(source.session.localIdentity.rawValue) "
            + "receiverPeerID=\(source.session.peerId ?? "") recordsActive=true")

        // The source endpoint's existing contract supplies mirror/view-only baseline capabilities;
        // this control is the ordinary negotiated H.264 SDR configuration, not a new wire message.
        source.sendVideoConfiguration(
            codec: "h264",
            lowLatency: false,
            refreshRate: 30,
            width: 320,
            height: 240
        )

        let encoder = VideoEncoder(
            width: 320,
            height: 240,
            fps: 30,
            bitrate: 4_000_000,
            codec: .h264
        )
        try startRoundTripEncoderOrSkip(encoder)
        defer { encoder.stop() }

        let frames = AndroidLabFrameState(expectedIDs: Self.frameIDs)
        encoder.onError = { [frames] message in
            Task { @MainActor in frames.recordError("encoder: \(message)") }
        }
        encoder.onOutcome = { [source, frames] outcome in
            Task { @MainActor in
                switch outcome {
                case .encoded(let accessUnit):
                    let sourceFrameID = UInt32(truncatingIfNeeded: accessUnit.token.sourceFrameID)
                    guard Self.frameIDs.contains(sourceFrameID) else {
                        frames.recordError("unexpected sourceFrameID=\(sourceFrameID)")
                        return
                    }
                    frames.recordEncoded(sourceFrameID: sourceFrameID, accessUnit: accessUnit.data)
                    do {
                        let localOutcome = try source.sendVideo(
                            wireVersion: VideoFrameMeta.latestVersion,
                            sourceFrameID: sourceFrameID,
                            captureTimeMs: max(1, accessUnit.token.captureTimeMs),
                            accessUnitSequence: UInt32(truncatingIfNeeded: accessUnit.token.accessUnitSeq),
                            streamEpoch: 90_001,
                            anchor: accessUnit.isKeyframe,
                            accessUnit: accessUnit.data
                        )
                        frames.attach(localOutcome, to: sourceFrameID)
                    } catch {
                        frames.recordError("send frame=\(sourceFrameID): \(error)")
                    }
                case .dropped(let token, let reason):
                    frames.recordDropped(
                        sourceFrameID: UInt32(truncatingIfNeeded: token.sourceFrameID),
                        reason: reason.rawValue
                    )
                }
            }
        }

        // Pixel buffers are deterministic test inputs; no ScreenCaptureKit/private-screen capture is
        // involved. The first AU is an IDR and the remaining AUs are ordinary H.264 deltas.
        for (index, sourceFrameID) in Self.frameIDs.enumerated() {
            let pixelBuffer = try VideoDecoderTests.makeBGRAPixelBuffer(
                width: 320,
                height: 240,
                shift: index * 17
            )
            encoder.encode(
                pixelBuffer,
                token: FrameToken(
                    sourceFrameID: UInt64(sourceFrameID),
                    accessUnitSeq: UInt64(index + 1),
                    submittedPTSSec: Double(index + 1) / 30.0,
                    isSynthetic: false
                ),
                forceKeyframe: index == 0
            )
            if index + 1 < Self.frameIDs.count {
                try await Task.sleep(nanoseconds: 33_333_333)
            }
        }

        do {
            try await waitUntil("VideoToolbox did not produce all lab frame outcomes", timeout: timeout) {
                frames.outcomeCount == Self.frameIDs.count
            }
            try await waitUntil("local TCP write completions did not settle", timeout: timeout) {
                frames.completionCount == Self.frameIDs.count
            }
        } catch {
            print("[android-lab] encodedFrameIDs=\(frames.frameIDsCSV) sendCount=\(frames.submittedCount) "
                + "drops=\(frames.droppedDescription) errors=\(frames.errorDescription)")
            throw error
        }

        XCTAssertTrue(frames.errors.isEmpty, "source/encoder errors: \(frames.errorDescription)")
        XCTAssertTrue(frames.dropped.isEmpty, "H.264 frame drops: \(frames.droppedDescription)")
        XCTAssertEqual(frames.frameIDs, Self.frameIDs)
        XCTAssertEqual(frames.submittedCount, Self.frameIDs.count)
        print("[android-lab] encodedFrameIDs=\(frames.frameIDsCSV) sendCount=\(frames.submittedCount)")

        do {
            try await waitUntil("Android receiver did not report MediaCodec render progress", timeout: timeout) {
                guard let value = progress.value else { return false }
                return value.receiverComplete >= UInt64(Self.frameIDs.count)
                    && value.decoderSubmitted >= UInt64(Self.frameIDs.count)
                    && value.decoderOutput >= UInt64(Self.frameIDs.count)
                    && value.renderCalled >= UInt64(Self.frameIDs.count)
            }
        } catch {
            print("[android-lab] remoteProgress=\(progressDescription(progress.value)) closed=\(closed.current)")
            throw error
        }

        guard let remote = progress.value else {
            return XCTFail("Android lab did not provide a receiver progress report")
        }
        XCTAssertGreaterThanOrEqual(remote.receiverComplete, UInt64(Self.frameIDs.count))
        XCTAssertGreaterThanOrEqual(remote.decoderSubmitted, UInt64(Self.frameIDs.count))
        XCTAssertGreaterThanOrEqual(remote.decoderOutput, UInt64(Self.frameIDs.count))
        XCTAssertGreaterThanOrEqual(remote.renderCalled, UInt64(Self.frameIDs.count))
        XCTAssertTrue(Self.frameIDs.contains(remote.lastRenderCalledFrameId))

        let plaintextMatches = frames.encodedAccessUnits.reduce(0) { count, sample in
            count + (transport.sentRecords.contains { $0.range(of: sample.data) != nil } ? 1 : 0)
        }
        XCTAssertEqual(plaintextMatches, 0, "encoded H.264 AU appeared as plaintext in captured TCP records")
        print("[android-lab] remoteProgress=\(progressDescription(progress.value)) plaintextAUMatches=\(plaintextMatches)")

        // Remain connected until the receiver's own render report, then close the real transport.
        // No synthetic stop/control wire message is introduced by this test.
        source.transport.stop()
        do {
            try await waitUntil("source Session did not observe transport close", timeout: timeout) {
                closed.current == 1
            }
        } catch {
            print("[android-lab] closeObserved=false sourceErrors=\(source.sourceErrors.values)")
            throw error
        }
        print("[android-lab] closeObserved=true")
    }

    private func requireCore() throws {
        guard Session.usesRustSessionLifecycle,
              PortableSessionRuntime.usesPortableCore,
              PortableCapabilityRuntime.usesPortableCore,
              PortableListenerLifecycleRuntime.usesPortableCore,
              PortableAdmissionRuntime.usesPortableCore else {
            throw XCTSkip("Android lab source requires active Rust session/capability ABIs")
        }
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: TimeInterval,
        predicate: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw NSError(
            domain: "superconnect.android-lab",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}

private struct AndroidLabTarget {
    let host: String
    let port: UInt16

    static func load() throws -> AndroidLabTarget {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["SC_ANDROID_LAB_HOST"], !host.isEmpty,
              let portString = environment["SC_ANDROID_LAB_PORT"] else {
            throw XCTSkip(
                "Android lab is opt-in; set SC_ANDROID_LAB_HOST and SC_ANDROID_LAB_PORT to run it"
            )
        }
        guard let port = UInt16(portString), port > 0 else {
            throw NSError(
                domain: "superconnect.android-lab",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "SC_ANDROID_LAB_PORT must be 1...65535"]
            )
        }
        return .init(host: host, port: port)
    }

    static func timeout() throws -> TimeInterval {
        guard let raw = ProcessInfo.processInfo.environment["SC_ANDROID_LAB_DURATION_SECONDS"] else {
            return 5
        }
        guard let value = Double(raw), value.isFinite, value > 0, value <= 60 else {
            throw NSError(
                domain: "superconnect.android-lab",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey:
                    "SC_ANDROID_LAB_DURATION_SECONDS must be >0 and <=60"]
            )
        }
        return value
    }
}

private func progressDescription(_ value: ReceiverProgress?) -> String {
    guard let value else { return "none" }
    return "session=\(value.sessionGeneration),decoder=\(value.decoderGeneration),"
        + "receiverComplete=\(value.receiverComplete),decoderSubmit=\(value.decoderSubmitted),"
        + "decoderOutput=\(value.decoderOutput),renderCalled=\(value.renderCalled),"
        + "lastRenderFrameID=\(value.lastRenderCalledFrameId)"
}

private final class AndroidLabFrameState {
    struct EncodedSample {
        let sourceFrameID: UInt32
        let data: Data
        var outcome: LoopbackLocalOutcomeRecorder?
    }

    private let expectedIDs: Set<UInt32>
    private let lock = NSLock()
    private var encoded: [UInt32: EncodedSample] = [:]
    private var outcomeTotal = 0
    private var droppedStorage = [(UInt32, String)]()
    private var errorsStorage = [String]()

    init(expectedIDs: [UInt32]) { self.expectedIDs = Set(expectedIDs) }

    func recordEncoded(sourceFrameID: UInt32, accessUnit: Data) {
        lock.lock()
        defer { lock.unlock() }
        outcomeTotal += 1
        guard expectedIDs.contains(sourceFrameID), encoded[sourceFrameID] == nil else {
            errorsStorage.append("duplicate or unexpected encoded frame=\(sourceFrameID)")
            return
        }
        encoded[sourceFrameID] = EncodedSample(
            sourceFrameID: sourceFrameID,
            data: accessUnit,
            outcome: nil
        )
    }

    func attach(_ outcome: LoopbackLocalOutcomeRecorder, to sourceFrameID: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        guard var sample = encoded[sourceFrameID] else {
            errorsStorage.append("completion attached to unknown frame=\(sourceFrameID)")
            return
        }
        sample.outcome = outcome
        encoded[sourceFrameID] = sample
    }

    func recordDropped(sourceFrameID: UInt32, reason: String) {
        lock.lock()
        outcomeTotal += 1
        droppedStorage.append((sourceFrameID, reason))
        lock.unlock()
    }

    func recordError(_ message: String) {
        lock.lock(); errorsStorage.append(message); lock.unlock()
    }

    var outcomeCount: Int { lock.lock(); defer { lock.unlock() }; return outcomeTotal }

    var completionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return encoded.values.reduce(0) { $0 + (($1.outcome?.values.isEmpty == false) ? 1 : 0) }
    }

    var submittedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return encoded.values.reduce(0) {
            $0 + (($1.outcome?.values.contains(.submitted) == true) ? 1 : 0)
        }
    }

    var frameIDs: [UInt32] {
        lock.lock(); defer { lock.unlock() }; return encoded.keys.sorted()
    }

    var frameIDsCSV: String { frameIDs.map(String.init).joined(separator: ",") }

    var encodedAccessUnits: [EncodedSample] {
        lock.lock(); defer { lock.unlock() }; return encoded.values.sorted { $0.sourceFrameID < $1.sourceFrameID }
    }

    var dropped: [(UInt32, String)] {
        lock.lock(); defer { lock.unlock() }; return droppedStorage
    }

    var errors: [String] {
        lock.lock(); defer { lock.unlock() }; return errorsStorage
    }

    var droppedDescription: String {
        dropped.map { "\($0.0):\($0.1)" }.joined(separator: ",")
    }

    var errorDescription: String { errors.joined(separator: " | ") }
}
