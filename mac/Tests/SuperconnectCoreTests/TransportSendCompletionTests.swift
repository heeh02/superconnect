import XCTest
import Network
@testable import SuperconnectCore

/// The video send-gate (HostConnection) depends on `send(_:completion:)` semantics: the default
/// protocol implementation must fire completion immediately (mocks/loopback), and a real
/// TcpTransport must fire it exactly once per send so the gate can never latch shut.
final class TransportSendCompletionTests: XCTestCase {
    private final class MockTransport: Transport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        private(set) var sent: [Data] = []

        func start() { onStateChange?(.ready) }
        func send(_ data: Data) { sent.append(data) }
        func stop() {}
    }

    func testDefaultCompletionFiresImmediatelyAfterSend() {
        let transport = MockTransport()
        var completed = 0
        transport.send(Data([1, 2, 3])) { completed += 1 }
        XCTAssertEqual(transport.sent.count, 1)
        XCTAssertEqual(completed, 1)
    }

    func testDefaultCompletionAcceptsNil() {
        let transport = MockTransport()
        transport.send(Data([0]), completion: nil)   // must not crash; behaves like send(_:)
        XCTAssertEqual(transport.sent.count, 1)
    }

    func testDefaultMultipartSendIsOneContiguousLogicalMessage() {
        let transport = MockTransport()
        var completed = 0
        transport.send(parts: [Data("head".utf8), Data("meta".utf8), Data("body".utf8)]) {
            completed += 1
        }
        XCTAssertEqual(transport.sent, [Data("headmetabody".utf8)])
        XCTAssertEqual(completed, 1)
    }

    func testDefaultLogicalMessageReportsLocalSubmission() {
        let transport = MockTransport()
        var outcome: TransportLocalSendOutcome?
        transport.sendLogicalMessage(parts: [Data("video".utf8)]) { outcome = $0 }
        XCTAssertEqual(transport.sent, [Data("video".utf8)])
        XCTAssertEqual(outcome, .submitted)
    }

    func testTcpMultipartMessagesCannotBeSplitByConcurrentWriters() throws {
        let receivedAll = expectation(description: "all bytes received")
        let lock = NSLock()
        var received = Data()
        let videoCount = 100
        let controlCount = 100
        let videoRecord = Data([0x5b] + Array(repeating: 0x56, count: 32) + [0x5d])   // [VV…V]
        let controlRecord = Data([0x7b] + Array(repeating: 0x43, count: 8) + [0x7d])  // {CC…C}
        let expectedBytes = videoCount * videoRecord.count + controlCount * controlRecord.count
        let listener = try NWListenerShim.startCollecting(on: 0) { chunk in
            lock.lock()
            received.append(chunk)
            let complete = received.count >= expectedBytes
            lock.unlock()
            if complete { receivedAll.fulfill() }
        }
        defer { listener.stop() }

        let transport = TcpTransport(host: "127.0.0.1", port: listener.port)
        let ready = expectation(description: "ready")
        transport.onStateChange = { if $0 == .ready { ready.fulfill() } }
        transport.start()
        wait(for: [ready], timeout: 5)

        let group = DispatchGroup()
        for _ in 0..<videoCount {
            group.enter()
            DispatchQueue.global().async {
                // The two delimiters and body are deliberately separate parts. A concurrent CONTROL
                // write inserted between any of them makes the fixed-record parser below fail.
                transport.send(parts: [
                    videoRecord.prefix(1),
                    videoRecord.dropFirst().dropLast(),
                    videoRecord.suffix(1),
                ])
                group.leave()
            }
        }
        for _ in 0..<controlCount {
            group.enter()
            DispatchQueue.global().async {
                transport.send(controlRecord)
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        wait(for: [receivedAll], timeout: 5)
        transport.stop()

        lock.lock()
        let stream = received
        lock.unlock()
        XCTAssertEqual(stream.count, expectedBytes)
        var offset = 0
        while offset < stream.count {
            switch stream[offset] {
            case 0x5b:
                XCTAssertLessThanOrEqual(offset + videoRecord.count, stream.count)
                XCTAssertEqual(stream.subdata(in: offset..<(offset + videoRecord.count)), videoRecord)
                offset += videoRecord.count
            case 0x7b:
                XCTAssertLessThanOrEqual(offset + controlRecord.count, stream.count)
                XCTAssertEqual(stream.subdata(in: offset..<(offset + controlRecord.count)), controlRecord)
                offset += controlRecord.count
            default:
                XCTFail("logical record interleaved at stream offset \(offset)")
                return
            }
        }
    }

    /// A real loopback connection: completion must fire after the bytes are handed to the
    /// connection — exactly once — and a cancelled connection must STILL fire it (with the gate,
    /// a swallowed completion would freeze the video pipeline permanently).
    func testTcpTransportCompletionFiresOnSendAndOnCancel() throws {
        let listener = try NWListenerShim.startEcholess(on: 0)
        defer { listener.stop() }

        let transport = TcpTransport(host: "127.0.0.1", port: listener.port)
        let ready = expectation(description: "ready")
        transport.onStateChange = { if $0 == .ready { ready.fulfill() } }
        transport.start()
        wait(for: [ready], timeout: 5)

        let drained = expectation(description: "drained")
        transport.send(Data(repeating: 7, count: 4096)) { drained.fulfill() }
        wait(for: [drained], timeout: 5)

        let cancelCompleted = expectation(description: "completion after cancel")
        transport.onStateChange = { _ in }   // ignore the cancelled state
        transport.send(Data(repeating: 8, count: 4096)) { cancelCompleted.fulfill() }
        transport.stop()
        wait(for: [cancelCompleted], timeout: 5)
    }

    func testTcpTypedLocalTerminalDistinguishesSubmitFromCancel() throws {
        let listener = try NWListenerShim.startEcholess(on: 0)
        defer { listener.stop() }

        let transport = TcpTransport(host: "127.0.0.1", port: listener.port)
        let ready = expectation(description: "ready")
        transport.onStateChange = { if $0 == .ready { ready.fulfill() } }
        transport.start()
        wait(for: [ready], timeout: 5)

        let submitted = expectation(description: "submitted locally")
        transport.sendLogicalMessage(parts: [Data(repeating: 1, count: 256)]) { outcome in
            XCTAssertEqual(outcome, .submitted)
            submitted.fulfill()
        }
        wait(for: [submitted], timeout: 5)

        transport.stop()
        let cancelled = expectation(description: "cancelled locally")
        transport.sendLogicalMessage(parts: [Data(repeating: 2, count: 256)]) { outcome in
            XCTAssertEqual(outcome, .cancelled)
            cancelled.fulfill()
        }
        wait(for: [cancelled], timeout: 5)
    }
}

/// Minimal NWListener wrapper so the test target doesn't depend on the consumer module.
private enum NWListenerShim {
    final class Handle {
        let port: UInt16
        private let listener: NWListener
        init(port: UInt16, listener: NWListener) { self.port = port; self.listener = listener }
        func stop() { listener.cancel() }
    }

    static func startEcholess(on port: UInt16) throws -> Handle {
        try start(on: port, onData: nil)
    }

    static func startCollecting(on port: UInt16, onData: @escaping (Data) -> Void) throws -> Handle {
        try start(on: port, onData: onData)
    }

    private static func start(on port: UInt16, onData: ((Data) -> Void)?) throws -> Handle {
        let listener = try NWListener(using: .tcp, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let sem = DispatchSemaphore(value: 0)
        var bound: UInt16 = 0
        listener.stateUpdateHandler = { state in
            if case .ready = state { bound = listener.port?.rawValue ?? 0; sem.signal() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            guard let onData else { return }
            var receiveNext: (() -> Void)!
            receiveNext = {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
                    data, _, complete, error in
                    if let data, !data.isEmpty { onData(data) }
                    if !complete && error == nil { receiveNext() }
                }
            }
            receiveNext()
        }
        listener.start(queue: DispatchQueue(label: "test.listener"))
        _ = sem.wait(timeout: .now() + 5)
        return Handle(port: bound, listener: listener)
    }
}
