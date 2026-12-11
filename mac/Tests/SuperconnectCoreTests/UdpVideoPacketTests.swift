import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateUdp

/// Unit + wire-format tests for the low-latency UDP video packetizer (Supporter path, private branch).
/// 2b will lift the byte-layout assertion into proto/vectors.json for cross-language conformance.
final class UdpVideoPacketTests: XCTestCase {

    private func ramp(_ n: Int) -> Data { Data((0..<n).map { UInt8($0 & 0xff) }) }
    private func activeReassembler(epoch: UInt32 = 42) -> UdpVideoReassembler {
        let r = UdpVideoReassembler()
        r.prepareEpoch(epoch)
        XCTAssertNotNil(r.activatePendingEpoch())
        return r
    }

    func testWireFormatBytes() {
        let pkts = UdpVideoPacket.packetize(frame: Data([0xAA, 0xBB, 0xCC]),
                                            frameSeq: 0x0102_0304, gopEpoch: 0x0A0B_0C0D,
                                            isKeyframe: true)
        XCTAssertEqual(pkts.count, 1)
        // version, flags(kf), fragIndex LE16, fragCount LE16, frameSeq LE32, gopEpoch LE32, payload
        XCTAssertEqual([UInt8](pkts[0]),
                       [0x02, 0x01, 0x00, 0x00, 0x01, 0x00, 0x04, 0x03, 0x02, 0x01,
                        0x0D, 0x0C, 0x0B, 0x0A, 0xAA, 0xBB, 0xCC])
    }

    func testParseSupportsNonZeroStartIndexDataSlice() {
        let frame = Data([0xAA, 0xBB, 0xCC])
        let packet = UdpVideoPacket.packetize(
            frame: frame, frameSeq: 7, gopEpoch: 42, isKeyframe: true
        )[0]
        var padded = Data([0xA5])
        padded.append(packet)
        let sliced = padded.dropFirst()
        XCTAssertEqual(sliced.startIndex, 1)

        let parsed = UdpVideoPacket.parse(sliced)
        XCTAssertEqual(parsed?.header, UdpVideoPacket.Header(
            isKeyframe: true, fragIndex: 0, fragCount: 1, frameSeq: 7, gopEpoch: 42
        ))
        XCTAssertEqual(parsed?.payload, frame)
    }

    func testRoundTripInOrder() {
        let frame = ramp(3000)
        let pkts = UdpVideoPacket.packetize(frame: frame, frameSeq: 1, gopEpoch: 42,
                                            isKeyframe: true, maxPayload: 1200)
        XCTAssertEqual(pkts.count, 3)                       // ceil(3000/1200)
        let r = activeReassembler()
        XCTAssertEqual(r.ingest(pkts[0]), .incomplete)
        XCTAssertEqual(r.ingest(pkts[1]), .incomplete)
        XCTAssertEqual(r.ingest(pkts[2]), .frame(frame, isKeyframe: true))
        XCTAssertFalse(r.needsKeyframe)
    }

    func testRoundTripOutOfOrder() {
        let frame = ramp(2500)
        let pkts = UdpVideoPacket.packetize(frame: frame, frameSeq: 7, gopEpoch: 42,
                                            isKeyframe: false, maxPayload: 1000)
        let r = activeReassembler()
        _ = r.ingest(pkts[2]); _ = r.ingest(pkts[0])
        XCTAssertEqual(r.ingest(pkts[1]), .frame(frame, isKeyframe: false))
    }

    func testSinglePacketFrame() {
        let frame = ramp(500)
        let pkts = UdpVideoPacket.packetize(frame: frame, frameSeq: 1, gopEpoch: 42,
                                            isKeyframe: true, maxPayload: 1200)
        XCTAssertEqual(pkts.count, 1)
        XCTAssertEqual(activeReassembler().ingest(pkts[0]), .frame(frame, isKeyframe: true))
    }

    func testLossThenKeyframeRecovery() {
        let r = activeReassembler()
        // frame 1 (keyframe, 2 frags) — lose the 2nd fragment.
        let f1 = UdpVideoPacket.packetize(frame: ramp(1500), frameSeq: 1, gopEpoch: 42,
                                          isKeyframe: true, maxPayload: 1000)
        XCTAssertEqual(f1.count, 2)
        XCTAssertEqual(r.ingest(f1[0]), .incomplete)        // f1[1] dropped on the wire
        XCTAssertFalse(r.needsKeyframe)                      // no newer frame yet → not flagged
        // frame 2 may overtake frame 1 inside the two-frame reorder window, so it is held.
        let f2frame = ramp(400)
        let f2 = UdpVideoPacket.packetize(frame: f2frame, frameSeq: 2, gopEpoch: 42, isKeyframe: false)
        XCTAssertEqual(r.ingest(f2[0]), .incomplete)
        XCTAssertFalse(r.needsKeyframe)
        // frame 3 proves frame 1 exceeded the grace window. Because it is a keyframe it re-anchors
        // immediately; the dependent frame 2 is discarded.
        let f3frame = ramp(600)
        let f3 = UdpVideoPacket.packetize(frame: f3frame, frameSeq: 3, gopEpoch: 42, isKeyframe: true)
        XCTAssertEqual(r.ingest(f3[0]), .frame(f3frame, isKeyframe: true))
        XCTAssertFalse(r.needsKeyframe)
    }

    func testStaleLatePacketIgnored() {
        let r = activeReassembler()
        let f1 = UdpVideoPacket.packetize(frame: ramp(300), frameSeq: 5, gopEpoch: 42, isKeyframe: true)
        _ = r.ingest(f1[0])                                  // frame 5 delivered (1 frag)
        let f2 = UdpVideoPacket.packetize(frame: ramp(300), frameSeq: 6, gopEpoch: 42, isKeyframe: false)
        _ = r.ingest(f2[0])                                  // frame 6 delivered
        // a duplicate/late packet for frame 5 must be ignored, not resurrected.
        XCTAssertEqual(r.ingest(f1[0]), .stale)
    }

    func testMalformed() {
        XCTAssertEqual(activeReassembler().ingest(Data([0x00])), .malformed)       // too short
        XCTAssertEqual(activeReassembler().ingest(Data(repeating: 9, count: 14)), .malformed) // bad version
    }

    func testWholeFrameSequenceGapRequestsKeyframe() {
        let r = activeReassembler(epoch: 7)
        let first = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 10, gopEpoch: 7, isKeyframe: false)
        let afterDroppedFrame = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 12,
                                                         gopEpoch: 7, isKeyframe: false)
        XCTAssertEqual(r.ingest(first[0]), .frame(ramp(20), isKeyframe: false))
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertEqual(r.ingest(afterDroppedFrame[0]), .incomplete) // one-frame reorder grace
        XCTAssertFalse(r.needsKeyframe)
        let provesGap = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 13,
                                                 gopEpoch: 7, isKeyframe: false)
        XCTAssertEqual(r.ingest(provesGap[0]), .stale)
        XCTAssertTrue(r.needsKeyframe)
    }

    func testMissingFirstFrameOfEpochIsDetected() {
        let r = UdpVideoReassembler()
        r.prepareEpoch(9, firstFrameSeq: 100)
        XCTAssertNotNil(r.activatePendingEpoch())
        let second = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 101, gopEpoch: 9,
                                              isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(second), .incomplete)
        XCTAssertFalse(r.needsKeyframe)
        let third = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 102, gopEpoch: 9,
                                             isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(third), .stale)
        XCTAssertTrue(r.needsKeyframe)
    }

    func testTcpKeyframeEpochBarrierRejectsOldAndEarlyPackets() {
        let r = UdpVideoReassembler()
        let old = UdpVideoPacket.packetize(frame: ramp(10), frameSeq: 1, gopEpoch: 100, isKeyframe: false)[0]
        let next = UdpVideoPacket.packetize(frame: ramp(10), frameSeq: 2, gopEpoch: 101, isKeyframe: false)[0]

        r.prepareEpoch(101)
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertEqual(r.ingest(old), .stale)
        XCTAssertEqual(r.ingest(next), .incomplete)   // held until the TCP keyframe enters the decoder
        XCTAssertEqual(r.activatePendingEpoch(), [
            UdpVideoReassembler.BufferedFrame(data: ramp(10), isKeyframe: false),
        ])
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertEqual(r.ingest(old), .stale)
        XCTAssertEqual(r.ingest(next), .stale)
    }

    func testLossWhileKeyframeInFlightDiscardsHeldDependencyChain() {
        let r = UdpVideoReassembler()
        r.prepareEpoch(77)
        let incomplete = UdpVideoPacket.packetize(frame: ramp(1500), frameSeq: 1, gopEpoch: 77,
                                                  isKeyframe: false, maxPayload: 1000)
        let newer = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 2, gopEpoch: 77,
                                             isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(incomplete[0]), .incomplete)
        XCTAssertEqual(r.ingest(newer), .incomplete)
        XCTAssertFalse(r.needsKeyframe)
        let provesLoss = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 3, gopEpoch: 77,
                                                  isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(provesLoss), .incomplete)
        XCTAssertTrue(r.needsKeyframe)
        XCTAssertEqual(r.activatePendingEpoch(), [])
    }

    func testPacketRacingAheadOfEpochControlCannotBreakReferenceChain() {
        let r = UdpVideoReassembler()
        let early = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 1, gopEpoch: 88,
                                             isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(early), .stale)
        r.prepareEpoch(88)
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertFalse(r.shouldRequestKeyframe)   // the announced TCP keyframe is still in flight
        XCTAssertEqual(r.activatePendingEpoch(), [
            UdpVideoReassembler.BufferedFrame(data: ramp(20), isKeyframe: false),
        ])
        XCTAssertFalse(r.shouldRequestKeyframe)
    }

    func testFragmentedPacketRacingAheadOfEpochControlIsReplayed() {
        let r = UdpVideoReassembler()
        let frame = ramp(2500)
        let early = UdpVideoPacket.packetize(frame: frame, frameSeq: 3, gopEpoch: 89,
                                             isKeyframe: false, maxPayload: 1000)
        for packet in early { XCTAssertEqual(r.ingest(packet), .stale) }
        r.prepareEpoch(89, firstFrameSeq: 3)
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertEqual(r.activatePendingEpoch(), [
            UdpVideoReassembler.BufferedFrame(data: frame, isKeyframe: false),
        ])
    }

    func testActivatePendingEpochDrainsEveryBufferedFrame() {
        let r = UdpVideoReassembler()
        let firstFrame = ramp(20)
        let secondFrame = ramp(30)
        let first = UdpVideoPacket.packetize(
            frame: firstFrame, frameSeq: 1, gopEpoch: 90, isKeyframe: false
        )[0]
        let second = UdpVideoPacket.packetize(
            frame: secondFrame, frameSeq: 2, gopEpoch: 90, isKeyframe: false
        )[0]

        // Both complete before the reliable epoch control. Activation must copy and return both
        // borrowed Core views; dropping the second view would strand a ready frame in Core.
        XCTAssertEqual(r.ingest(first), .stale)
        XCTAssertEqual(r.ingest(second), .stale)
        r.prepareEpoch(90, firstFrameSeq: 1)
        XCTAssertEqual(r.activatePendingEpoch(), [
            UdpVideoReassembler.BufferedFrame(data: firstFrame, isKeyframe: false),
            UdpVideoReassembler.BufferedFrame(data: secondFrame, isKeyframe: false),
        ])
    }

    func testOlderWholeFrameCannotReplaceNewerAssembly() {
        let r = activeReassembler(epoch: 5)
        let newerFrame = ramp(1500)
        let newer = UdpVideoPacket.packetize(frame: newerFrame, frameSeq: 6, gopEpoch: 5,
                                             isKeyframe: false, maxPayload: 1000)
        let older = UdpVideoPacket.packetize(frame: ramp(20), frameSeq: 5, gopEpoch: 5,
                                             isKeyframe: false)[0]
        XCTAssertEqual(r.ingest(newer[0]), .incomplete)
        XCTAssertEqual(r.ingest(older), .stale)
        XCTAssertEqual(r.ingest(newer[1]), .frame(newerFrame, isKeyframe: false))
    }

    func testNextFrameMayCompleteBeforeCurrentTailWithoutFalseLoss() {
        let r = UdpVideoReassembler()
        r.prepareEpoch(55, firstFrameSeq: 10)
        XCTAssertNotNil(r.activatePendingEpoch())

        let currentFrame = ramp(1_500)
        let current = UdpVideoPacket.packetize(frame: currentFrame, frameSeq: 10, gopEpoch: 55,
                                               isKeyframe: false, maxPayload: 1_000)
        let nextFrame = ramp(40)
        let next = UdpVideoPacket.packetize(frame: nextFrame, frameSeq: 11, gopEpoch: 55,
                                            isKeyframe: false)
        XCTAssertEqual(r.ingest(current[0]), .incomplete)
        XCTAssertEqual(r.ingest(next[0]), .incomplete)   // N+1 completed first, but remains held
        XCTAssertFalse(r.needsKeyframe)
        XCTAssertEqual(r.ingest(current[1]), .frame(currentFrame, isKeyframe: false))
        XCTAssertFalse(r.needsKeyframe)

        // The next datagram drains the already-complete N+1 before N+2 can be exposed.
        let following = UdpVideoPacket.packetize(frame: ramp(1_500), frameSeq: 12, gopEpoch: 55,
                                                 isKeyframe: false, maxPayload: 1_000)
        XCTAssertEqual(r.ingest(following[0]), .frame(nextFrame, isKeyframe: false))
        XCTAssertFalse(r.needsKeyframe)
    }

    func testIngestKeepsAdditionalCoreReadyFrameForCompatibilityDrain() {
        let r = activeReassembler(epoch: 56)
        let frameN = ramp(1_500)
        let frameNPlusOne = ramp(40)
        let n = UdpVideoPacket.packetize(
            frame: frameN, frameSeq: 10, gopEpoch: 56, isKeyframe: false, maxPayload: 1_000
        )
        let nPlusOne = UdpVideoPacket.packetize(
            frame: frameNPlusOne, frameSeq: 11, gopEpoch: 56, isKeyframe: false
        )

        XCTAssertEqual(r.ingest(n[0]), .incomplete)
        XCTAssertEqual(r.ingest(nPlusOne[0]), .incomplete)
        XCTAssertEqual(r.ingest(n[1]), .frame(frameN, isKeyframe: false))
        XCTAssertEqual(r.drainReadyFrames(), [
            UdpVideoReassembler.BufferedFrame(data: frameNPlusOne, isKeyframe: false),
        ])
        XCTAssertEqual(r.drainReadyFrames(), [])
    }

    func testConflictingDuplicateFragmentIsMalformedAndRequestsKeyframe() {
        let r = activeReassembler(epoch: 61)
        let packets = UdpVideoPacket.packetize(frame: ramp(1_500), frameSeq: 1, gopEpoch: 61,
                                               isKeyframe: false, maxPayload: 1_000)
        XCTAssertEqual(r.ingest(packets[0]), .incomplete)
        var conflicting = packets[0]
        conflicting[conflicting.index(before: conflicting.endIndex)] ^= 0xff
        XCTAssertEqual(r.ingest(conflicting), .malformed)
        XCTAssertTrue(r.needsKeyframe)
    }

    func testExcessiveFragmentCountIsRejected() {
        var packet = UdpVideoPacket.packetize(frame: Data([1]), frameSeq: 1, gopEpoch: 70,
                                              isKeyframe: false)[0]
        packet[4] = 0x01
        packet[5] = 0x10   // 4097 fragments
        XCTAssertEqual(activeReassembler(epoch: 70).ingest(packet), .malformed)
    }
}
