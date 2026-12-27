import Foundation
@testable import SuperconnectCore
@testable import SuperconnectProducer
@testable import superconnect_app_standard
import XCTest

final class ProductCompositionTCPTests: XCTestCase {
    private final class MockMultipartTransport: InMemorySessionFixtureTransport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?

        private let lock = NSLock()
        private var messages = [[Data]]()
        private var completions = [(TransportLocalSendOutcome) -> Void]()

        var sentMessages: [[Data]] {
            locked { messages }
        }

        var pendingCompletionCount: Int {
            locked { completions.count }
        }

        func start() {
            onStateChange?(.ready)
        }

        func send(_ data: Data) {
            send(parts: [data], completion: nil)
        }

        func send(_ data: Data, completion: (() -> Void)?) {
            send(parts: [data], completion: completion)
        }

        func send(parts: [Data], completion: (() -> Void)?) {
            locked {
                messages.append(parts)
                if let completion { completions.append { _ in completion() } }
            }
        }

        func sendLogicalMessage(
            parts: [Data],
            localCompletion: ((TransportLocalSendOutcome) -> Void)?
        ) {
            locked {
                messages.append(parts)
                if let localCompletion { completions.append(localCompletion) }
            }
        }

        func stop() {
            finishNext(as: .cancelled)
        }

        @discardableResult
        func finishNext(as state: TransportState) -> Bool {
            let completion: ((TransportLocalSendOutcome) -> Void)? = locked {
                completions.isEmpty ? nil : completions.removeFirst()
            }
            guard let completion else { return false }
            onStateChange?(state)
            switch state {
            case .ready: completion(.submitted)
            case .failed: completion(.failed)
            case .cancelled: completion(.cancelled)
            case .setup: completion(.failed)
            }
            return true
        }

        private func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }

    private let metadata = Data([
        0x53, 0x4D, 0x02, 0x03,
        0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
        0x44, 0x33, 0x22, 0x11,
        0x88, 0x77, 0x66, 0x55,
        0xCC, 0xBB, 0xAA, 0x99,
    ])
    private let accessUnitBytes = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0xDE, 0xAD, 0xBE, 0xEF])

    private var accessUnit: EncodedAccessUnit {
        EncodedAccessUnit(
            token: FrameToken(
                sourceFrameID: 0x1122_3344,
                accessUnitSeq: 0x99AA_BBCC,
                submittedPTSSec: Double(0x5566_7788) / 1000,
                isSynthetic: true
            ),
            data: accessUnitBytes,
            isKeyframe: true,
            encodeStartedNs: 100,
            encodeCompletedNs: 200
        )
    }

    func testReliableWriterProducesOneCompleteVideoFrameWithExactMetaAndAccessUnit() throws {
        let transport = MockMultipartTransport()
        let writer = ReliableVideoFrameWriter(transport: transport)

        writer.write(accessUnit, metadata: metadata, onLocalTerminal: nil)

        let messages = transport.sentMessages
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].count, 3)
        XCTAssertEqual(messages[0][0], Data([0x01, 0x01, 0x21, 0x00, 0x00, 0x00]))
        XCTAssertEqual(messages[0][1], metadata)
        XCTAssertEqual(messages[0][2], accessUnitBytes)

        let frames = try FrameDecoder().push(messages[0].reduce(into: Data(), { $0.append($1) }))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].channel, Channel.video.rawValue)
        XCTAssertEqual(frames[0].flags, FrameFlags.keyframe.rawValue)
        let decoded = try XCTUnwrap(VideoFrameMeta.parse(frames[0].payload))
        XCTAssertEqual(decoded.fields, VideoFrameMeta.Fields(
            isSynthetic: true,
            isKeyframe: true,
            sourceFrameID: 0x1122_3344,
            captureTimeMs: 0x5566_7788,
            accessUnitSeq: 0x99AA_BBCC,
            streamEpoch: 0x0102_0304_0506_0708
        ))
        XCTAssertEqual(decoded.rest, accessUnitBytes)
    }

    func testConcurrentControlCannotSplitReliableVideoLogicalMessages() throws {
        let transport = MockMultipartTransport()
        let writer = ReliableVideoFrameWriter(transport: transport)
        let control = FrameCodec.encode(channel: .control, payload: Data([0x7B, 0x7D]))
        let iterations = 64
        let group = DispatchGroup()

        for _ in 0..<iterations {
            group.enter()
            DispatchQueue.global().async {
                writer.write(self.accessUnit, metadata: self.metadata, onLocalTerminal: nil)
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                transport.send(control)
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)

        let messages = transport.sentMessages
        XCTAssertEqual(messages.count, iterations * 2)
        XCTAssertEqual(messages.filter { $0.count == 3 }.count, iterations)
        XCTAssertEqual(messages.filter { $0.count == 1 }.count, iterations)

        var stream = Data()
        for message in messages {
            for part in message { stream.append(part) }
        }
        let frames = try FrameDecoder().push(stream)
        XCTAssertEqual(frames.count, iterations * 2)
        XCTAssertEqual(frames.filter { $0.channel == Channel.video.rawValue }.count, iterations)
        XCTAssertEqual(frames.filter { $0.channel == Channel.control.rawValue }.count, iterations)
        for frame in frames where frame.channel == Channel.video.rawValue {
            let decoded = try XCTUnwrap(VideoFrameMeta.parse(frame.payload))
            XCTAssertEqual(decoded.rest, accessUnitBytes)
        }
    }

    func testRecoveryControlImmediatelyPrecedesItsAnchorInOneLogicalMessage() throws {
        let transport = MockMultipartTransport()
        let session = Session(
            transport: transport, role: "mac",
            localIdentity: try PortableSessionIdentity("mac-recovery-tests"))
        session.start()
        let initialCount = transport.sentMessages.count
        let writer = ReliableVideoFrameWriter(session: session)
        let identity = PortableRecoveryIdentity(
            generation: 0x0102_0304_0506_0708,
            recoveryID: 42,
            sourceFrameID: 0x1122_3344)
        var terminals = [TransportLocalSendOutcome]()
        writer.write(
            accessUnit, metadata: metadata,
            recovery: ReliableVideoRecovery(identity: identity, epoch: 7, firstFrameSequence: 9)
        ) { terminals.append($0) }
        session.sendPing() // Local video completion is deliberately still outstanding.

        let messages = Array(transport.sentMessages.dropFirst(initialCount))
        XCTAssertEqual(messages.map(\.count), [3, 1])
        let packet = try XCTUnwrap(messages.first)
        let frames = try FrameDecoder().push(packet.reduce(into: Data(), { $0.append($1) }))
        XCTAssertEqual(frames.map(\.channel), [
            Channel.control.rawValue, Channel.control.rawValue, Channel.video.rawValue,
        ])
        guard frames.count == 3 else { return }
        XCTAssertEqual(frames[0].payload, try XCTUnwrap(
            PortableControlEnvelopeCodec.encodeVideoEpoch(7, firstFrameSequence: 9)))
        XCTAssertEqual(MediaRecoveryControl(wirePayload: frames[1].payload, expected: .anchor)?.identity,
                       identity)
        XCTAssertEqual(VideoFrameMeta.parse(frames[2].payload)?.rest, accessUnitBytes)
        XCTAssertTrue(terminals.isEmpty)
        XCTAssertTrue(transport.finishNext(as: .cancelled))
        XCTAssertEqual(terminals, [.cancelled])
        XCTAssertFalse(transport.finishNext(as: .ready))
    }

    func testRetiredSessionNeverFallsBackToFixtureFraming() throws {
        let transport = MockMultipartTransport()
        func detachedWriter() throws -> ReliableVideoFrameWriter {
            let session = Session(
                transport: transport, role: "mac",
                localIdentity: try PortableSessionIdentity("mac-retired-writer"))
            session.start()
            return ReliableVideoFrameWriter(session: session)
        }
        let writer = try detachedWriter()
        let initial = transport.sentMessages
        var terminals = [TransportLocalSendOutcome]()
        writer.write(accessUnit, metadata: metadata) { terminals.append($0) }
        XCTAssertEqual(terminals, [.failed])
        XCTAssertEqual(transport.sentMessages, initial)
    }

    func testFailureAndCancellationReleaseLocalDrainCompletionExactlyOnce() {
        for terminalState in [TransportState.failed("injected"), .cancelled] {
            let transport = MockMultipartTransport()
            let writer = ReliableVideoFrameWriter(transport: transport)
            var completionCount = 0

            writer.write(accessUnit, metadata: metadata) { _ in
                completionCount += 1
            }
            XCTAssertEqual(completionCount, 0)
            XCTAssertEqual(transport.pendingCompletionCount, 1)

            XCTAssertTrue(transport.finishNext(as: terminalState))
            XCTAssertEqual(completionCount, 1)
            XCTAssertEqual(transport.pendingCompletionCount, 0)
            XCTAssertFalse(transport.finishNext(as: terminalState))
            XCTAssertEqual(completionCount, 1)
        }
    }

    func testReliableGateBoundsBytesUntilLocalDrain() {
        let transport = MockMultipartTransport()
        let gate = HostReliableVideoGate(lock: NSLock())
        let writer = ReliableVideoFrameWriter(transport: transport)
        let unit = pFrame(byteCount: 1_100_000)
        var drained = 0
        gate.beginPipeline()

        gate.write(unit, metadata: metadata, writer: writer) { completion in
            XCTAssertEqual(completion, .current(.submitted))
            drained += 1
        }

        XCTAssertFalse(gate.admits(optionalVideoActive: false))
        XCTAssertTrue(gate.admits(optionalVideoActive: true))
        XCTAssertTrue(transport.finishNext(as: .ready))
        XCTAssertEqual(drained, 1)
        XCTAssertTrue(gate.admits(optionalVideoActive: false))
    }

    func testReliableGateIgnoresPreviousProducerCompletion() {
        let transport = MockMultipartTransport()
        let gate = HostReliableVideoGate(lock: NSLock())
        let writer = ReliableVideoFrameWriter(transport: transport)
        let unit = pFrame(byteCount: 1_100_000)
        var oldDrains = 0
        var currentDrains = 0
        gate.beginPipeline()
        gate.write(unit, metadata: metadata, writer: writer) { completion in
            XCTAssertEqual(completion, .stale)
            oldDrains += 1
        }
        gate.beginPipeline()
        gate.write(unit, metadata: metadata, writer: writer) { completion in
            XCTAssertEqual(completion, .current(.submitted))
            currentDrains += 1
        }

        XCTAssertTrue(transport.finishNext(as: .ready))
        XCTAssertEqual(oldDrains, 1)
        XCTAssertFalse(gate.admits(optionalVideoActive: false))
        XCTAssertTrue(transport.finishNext(as: .ready))
        XCTAssertEqual(currentDrains, 1)
        XCTAssertTrue(gate.admits(optionalVideoActive: false))
    }

    private func pFrame(byteCount: Int) -> EncodedAccessUnit {
        EncodedAccessUnit(
            token: FrameToken(
                sourceFrameID: 7, accessUnitSeq: 9,
                submittedPTSSec: 1.25, isSynthetic: false),
            data: Data(repeating: 0xA5, count: byteCount),
            isKeyframe: false, encodeStartedNs: 10, encodeCompletedNs: 20)
    }
}
