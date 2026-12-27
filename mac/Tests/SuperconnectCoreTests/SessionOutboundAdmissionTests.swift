import Foundation
import XCTest
@testable import SuperconnectCore

final class SessionOutboundAdmissionTests: XCTestCase {
    private final class PausedTransport: InMemorySessionFixtureTransport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        private let lock = NSLock()
        private var messages = [[Data]]()
        private var paused = false
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)

        func start() { onStateChange?(.ready) }
        func stop() {}

        func pauseNextAdmission() {
            lock.lock()
            messages.removeAll()
            paused = true
            lock.unlock()
        }

        func sent() -> [[Data]] {
            lock.lock(); defer { lock.unlock() }
            return messages
        }

        func send(_ data: Data) { admit([data]) }

        func sendLogicalMessage(
            parts: [Data], localCompletion: ((TransportLocalSendOutcome) -> Void)?
        ) {
            admit(parts)
            // A synchronous adapter must not enter the caller's terminal while holding the owner.
            localCompletion?(.submitted)
            localCompletion?(.cancelled)
        }

        private func admit(_ parts: [Data]) {
            lock.lock()
            let pause = paused
            paused = false
            lock.unlock()
            if pause {
                entered.signal()
                XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
            }
            lock.lock()
            messages.append(parts)
            lock.unlock()
        }
    }

    private static func videoPayload(keyframe: Bool) -> Data {
        let metadata = VideoFrameMeta.encode(.init(
            isSynthetic: true, isKeyframe: keyframe, sourceFrameID: 2,
            captureTimeMs: 10, accessUnitSeq: 1, streamEpoch: 4),
            wireVersion: VideoFrameMeta.latestVersion)
        return metadata + Data([0, 0, 0, 1, keyframe ? 0x65 : 0x41])
    }

    private func assertOrdered(
        first: @escaping (Session, PausedTransport) -> Void,
        second: @escaping (Session) -> Void,
        controls: [String]
    ) throws {
        let transport = PausedTransport()
        let session = Session(
            transport: transport, role: "mac",
            localIdentity: try PortableSessionIdentity("mac-control-order"))
        session.start()
        transport.pauseNextAdmission()

        let group = DispatchGroup()
        let attempting = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue(label: "test.mac.first").async(group: group) {
            first(session, transport)
        }
        // Pause after generation, immediately before the first queue append. The fixture
        // releases its own lock during this pause so only the real Session can prevent overtaking.
        XCTAssertEqual(transport.entered.wait(timeout: .now() + 2), .success)
        DispatchQueue(label: "test.mac.second").async(group: group) {
            attempting.signal()
            second(session)
            finished.signal()
        }
        XCTAssertEqual(attempting.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(finished.wait(timeout: .now() + .milliseconds(100)), .timedOut)
        transport.resume.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 3), .success)

        let actual = try transport.sent().map { message -> String in
            let data = try XCTUnwrap(message.first)
            let frame = try XCTUnwrap(try FrameDecoder().push(data).first)
            XCTAssertEqual(frame.channel, Channel.control.rawValue)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
            return try XCTUnwrap(object["type"] as? String)
        }
        XCTAssertEqual(actual, controls)
    }

    func testEncoderConfigurationCannotOvertakeHeartbeatAdmission() throws {
        try assertOrdered(
            first: { session, _ in session.sendPing() },
            second: { $0.sendVideoConfig(width: 1_920, height: 1_080) },
            controls: ["ping", "video_config"])
    }

    func testHeartbeatCannotOvertakeReplyFromReceiveLoop() throws {
        let ping = try XCTUnwrap(SessionControlWire.ping(sequence: 7, t0: 1).wirePayload)
        try assertOrdered(
            first: { _, transport in
                transport.onReceive?(FrameCodec.encode(channel: .control, payload: ping))
            },
            second: { $0.sendPing() },
            controls: ["pong", "ping"])
    }

    func testHeartbeatCannotOvertakeRecoveryAdmission() throws {
        let recovery = ReliableVideoRecovery(
            identity: .init(generation: 4, recoveryID: 3, sourceFrameID: 2),
            epoch: 9, firstFrameSequence: 7)
        try assertOrdered(
            first: { session, _ in
                session.sendReliableVideo(
                    Self.videoPayload(keyframe: true), isKeyframe: true,
                    recovery: recovery, localCompletion: nil)
            },
            second: { $0.sendPing() },
            controls: ["video_epoch", "ping"])
    }

    func testInlineTerminalRunsOnceAfterOwnerReleaseAndCannotBlockAnotherThread() throws {
        let transport = PausedTransport()
        let session = Session(
            transport: transport, role: "mac",
            localIdentity: try PortableSessionIdentity("mac-inline-terminal"))
        session.start()
        var outcomes = [TransportLocalSendOutcome]()
        session.sendReliableVideo(Self.videoPayload(keyframe: true), isKeyframe: true) { terminal in
            outcomes.append(terminal)
            let done = DispatchSemaphore(value: 0)
            DispatchQueue(label: "test.mac.terminal").async {
                session.sendPing()
                done.signal()
            }
            XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        }
        XCTAssertEqual(outcomes, [.submitted])
    }

    func testRecoveryWithNonKeyframeFailsBeforePublishingAnyPrefix() throws {
        let transport = PausedTransport()
        let session = Session(
            transport: transport, role: "mac",
            localIdentity: try PortableSessionIdentity("mac-anchor-preflight"))
        session.start()
        let initial = transport.sent()
        var outcomes = [TransportLocalSendOutcome]()
        let recovery = ReliableVideoRecovery(
            identity: .init(generation: 4, recoveryID: 3, sourceFrameID: 2),
            epoch: 9, firstFrameSequence: 7)
        session.sendReliableVideo(Self.videoPayload(keyframe: false), isKeyframe: false, recovery: recovery) {
            outcomes.append($0)
        }
        XCTAssertEqual(outcomes, [.failed])
        XCTAssertEqual(transport.sent(), initial)
    }
}
