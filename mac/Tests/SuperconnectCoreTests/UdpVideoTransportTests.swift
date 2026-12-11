import XCTest
import Network
@testable import SuperconnectCore
@testable import SuperconnectPrivateUdp

/// Loopback integration test for the UDP video transport (Supporter path, private branch): a real
/// localhost UDP send → receive → reassemble round-trip, proving the Mac side works without a device.
final class UdpVideoTransportTests: XCTestCase {

    func testLoopbackMultiFragmentFrame() {
        let frame = Data((0..<3000).map { UInt8(($0 * 7) & 0xff) })   // 3 fragments @1200
        let rx = UdpVideoReceiver()
        let got = expectation(description: "frame reassembled at receiver")
        rx.onFrame = { f, isKeyframe in
            XCTAssertEqual(f, frame)
            XCTAssertTrue(isKeyframe)
            got.fulfill()
        }
        var sender: UdpVideoSender?
        rx.start(port: 0) { boundPort in
            let s = UdpVideoSender(host: "127.0.0.1", port: boundPort)
            s.start()
            sender = s
            // Small grace so the datagram path is up; send a multi-fragment keyframe.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                s.beginGop { epoch, firstFrameSeq in
                    rx.prepareEpoch(epoch, firstFrameSeq: firstFrameSeq)
                    rx.activatePendingEpoch()
                    s.send(frame: frame, isKeyframe: true, maxPayload: 1200)
                }
            }
        }
        wait(for: [got], timeout: 5)
        sender?.stop()
        rx.stop()
    }

    func testLoopbackNPlusOneReadyFramesDrainWithoutFourthDatagram() {
        let frameN = Data(repeating: 0x11, count: 1_500)
        let frameNPlusOne = Data(repeating: 0x22, count: 20)
        let packetsN = UdpVideoPacket.packetize(
            frame: frameN, frameSeq: 1, gopEpoch: 77, isKeyframe: false, maxPayload: 1_000
        )
        let packetsNPlusOne = UdpVideoPacket.packetize(
            frame: frameNPlusOne, frameSeq: 2, gopEpoch: 77, isKeyframe: false, maxPayload: 1_000
        )
        XCTAssertEqual(packetsN.count, 2)
        XCTAssertEqual(packetsNPlusOne.count, 1)

        let rx = UdpVideoReceiver()
        let delivered = expectation(description: "N and N+1 delivered from three datagrams")
        delivered.expectedFulfillmentCount = 2
        var received = [Data]()
        rx.onFrame = { frame, _ in
            received.append(frame)
            delivered.fulfill()
        }

        var connection: NWConnection?
        rx.start(port: 0) { port in
            rx.prepareEpoch(77, firstFrameSeq: 1)
            rx.activatePendingEpoch()

            let sender = NWConnection(
                host: NWEndpoint.Host("127.0.0.1"),
                port: NWEndpoint.Port(rawValue: port)!,
                using: .udp
            )
            connection = sender
            let sendQueue = DispatchQueue(label: "superconnect.udp.video.test.sender")
            sender.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                sendQueue.asyncAfter(deadline: .now() + 0.1) {
                    let datagrams = [packetsN[0], packetsNPlusOne[0], packetsN[1]]
                    func sendNext(_ index: Int) {
                        guard index < datagrams.count else { return }
                        sender.send(content: datagrams[index], completion: .contentProcessed { error in
                            XCTAssertNil(error)
                            sendNext(index + 1)
                        })
                    }
                    sendNext(0)
                }
            }
            sender.start(queue: sendQueue)
        }

        wait(for: [delivered], timeout: 2)
        XCTAssertEqual(received, [frameN, frameNPlusOne])
        connection?.cancel()
        rx.stop()
    }

    func testPacerBackpressureReportsOneDropPerGop() {
        let sender = UdpVideoSender(host: "127.0.0.1", port: 9)
        let dropped = expectation(description: "whole-frame eviction reported")
        dropped.expectedFulfillmentCount = 1
        sender.setDropHandler { dropped.fulfill() }
        sender.start()
        sender.setRate(targetBps: 8_000, fps: 60) // deliberately slow so the active frame cannot drain

        // First frame becomes active, second is the single waiting frame, later frames overwrite it.
        let frame = Data(repeating: 0x55, count: 3_600)
        for _ in 0..<5 { sender.send(frame: frame, isKeyframe: false) }

        wait(for: [dropped], timeout: 2)
        sender.stop()
    }

    func testCorePacketizeFailureUsesExistingDropPath() {
        let sender = UdpVideoSender(host: "127.0.0.1", port: 9)
        let dropped = expectation(description: "unrepresentable frame reported")
        dropped.expectedFulfillmentCount = 1
        sender.setDropHandler { dropped.fulfill() }
        sender.start()

        // The canonical ABI rejects combined input above its 16 MiB contract. The sender must
        // report the loss through its existing drop handler instead of silently enqueuing [] or
        // falling back to the removed Swift packetizer.
        let tooLarge = Data(repeating: 0x55, count: 16 * 1024 * 1024 + 1)
        sender.send(frame: tooLarge, isKeyframe: false)

        wait(for: [dropped], timeout: 2)
        sender.stop()
    }
}
