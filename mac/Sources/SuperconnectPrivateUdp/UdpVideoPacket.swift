import Foundation
import SuperconnectCoreFFI

/// Unstrippable release-artifact proof that the real private UDP module is linked.
/// Calling the packetizer keeps this marker tied to the Rust implementation, rather than a
/// marker-only target.
@_cdecl("sc_mac_private_udp_marker")
@inline(never)
public func macPrivateUDPCompositionMarker() -> UInt32 {
    let probe = UdpVideoPacket.encodeProbe(token: 0x5544_5001)
    return probe.reduce(0x5544_5001) { ($0 &* 16_777_619) ^ UInt32($1) }
}

/// The only Swift ownership helpers for the Rust UDP video ABI.
///
/// The C views borrow Core-owned storage. Every helper that turns a view into `Data` copies the
/// bytes before the next mutating call or owner free, so no borrowed pointer escapes this file.
private enum UdpVideoCoreView {
    static func makeBytesView() -> ScUdpVideoBytesViewV1 {
        var value = ScUdpVideoBytesViewV1()
        value.struct_size = UInt32(MemoryLayout<ScUdpVideoBytesViewV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func makePacketInfo() -> ScUdpVideoPacketInfoV1 {
        var value = ScUdpVideoPacketInfoV1()
        value.struct_size = UInt32(MemoryLayout<ScUdpVideoPacketInfoV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func makeState() -> ScUdpVideoStateV1 {
        var value = ScUdpVideoStateV1()
        value.struct_size = UInt32(MemoryLayout<ScUdpVideoStateV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        return value
    }

    static func copy(_ view: ScUdpVideoBytesViewV1) -> Data? {
        guard view.data != nil || view.length == 0 else { return nil }
        guard view.length > 0 else { return Data() }
        guard let data = view.data else { return nil }
        return Data(bytes: data, count: view.length)
    }

    static func require(_ status: ScStatus, operation: StaticString) {
        precondition(status == SC_OK, "Rust UDP \(operation) failed: \(status)")
    }
}

/// The canonical Rust UDP video wire codec, exposed through the existing Swift API.
public enum UdpVideoPacket {
    public static let headerSize = Int(SC_UDP_VIDEO_HEADER_SIZE)
    public static let version = UInt8(SC_UDP_VIDEO_WIRE_VERSION)
    public static let keyframeFlag: UInt8 = 0x01
    public static let defaultMaxPayload = Int(SC_UDP_VIDEO_DEFAULT_PAYLOAD)

    public static let probeMagic0: UInt8 = 0x53
    public static let probeMagic1: UInt8 = 0x50
    public static let probeVersion: UInt8 = 1
    public static let probeSize = Int(SC_UDP_VIDEO_PROBE_SIZE)

    public struct Header: Equatable {
        public let isKeyframe: Bool
        public let fragIndex: UInt16
        public let fragCount: UInt16
        public let frameSeq: UInt32
        public let gopEpoch: UInt32
    }

    /// Encode the existing probe through Rust. An ABI failure cannot fall back to the former Swift
    /// packetizer; an empty result keeps the unthrowing legacy API fail-closed.
    public static func encodeProbe(token: UInt32) -> Data {
        var output = Data(repeating: 0, count: probeSize)
        var needed = 0
        let status = output.withUnsafeMutableBytes { bytes in
            sc_udp_video_probe_encode_v1(
                token,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &needed
            )
        }
        guard status == SC_OK, needed >= 0, needed <= output.count else { return Data() }
        return Data(output.prefix(needed))
    }

    /// Parse the probe through Rust. Ordinary video packets and malformed probes return nil.
    public static func parseProbe(_ packet: Data) -> UInt32? {
        var token: UInt32 = 0
        let status = packet.withUnsafeBytes { bytes in
            sc_udp_video_probe_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &token
            )
        }
        return status == SC_OK ? token : nil
    }

    /// Split one encoded frame into Rust-owned wire packets. `prefix` is logically prepended to
    /// `frame` without a Swift-side concatenation, preserving the old FrameIdentityV1 behavior.
    public static func packetize(
        frame: Data,
        frameSeq: UInt32,
        gopEpoch: UInt32,
        isKeyframe: Bool,
        maxPayload: Int = defaultMaxPayload,
        prefix: Data = Data()
    ) -> [Data] {
        var batch: OpaquePointer?
        let payloadLimit = max(0, maxPayload)
        let status = prefix.withUnsafeBytes { prefixBytes in
            frame.withUnsafeBytes { frameBytes in
                sc_udp_video_packetize_v1(
                    prefixBytes.bindMemory(to: UInt8.self).baseAddress,
                    prefixBytes.count,
                    frameBytes.bindMemory(to: UInt8.self).baseAddress,
                    frameBytes.count,
                    frameSeq,
                    gopEpoch,
                    isKeyframe ? 1 : 0,
                    payloadLimit,
                    &batch
                )
            }
        }
        guard status == SC_OK, let batch else { return [] }
        defer {
            UdpVideoCoreView.require(
                sc_udp_video_packet_batch_free_v1(batch),
                operation: "packet batch free"
            )
        }

        var packets = [Data]()
        let count = sc_udp_video_packet_batch_count_v1(batch)
        packets.reserveCapacity(count)
        for index in 0..<count {
            var view = UdpVideoCoreView.makeBytesView()
            let viewStatus = sc_udp_video_packet_batch_get_v1(batch, index, &view)
            guard viewStatus == SC_OK, let packet = UdpVideoCoreView.copy(view) else { return [] }
            packets.append(packet)
        }
        return packets
    }

    /// Parse one video header through Rust and copy only the payload bytes exposed by the Swift API.
    public static func parse(_ packet: Data) -> (header: Header, payload: Data)? {
        var info = UdpVideoCoreView.makePacketInfo()
        let status = packet.withUnsafeBytes { bytes in
            sc_udp_video_packet_parse_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &info
            )
        }
        guard status == SC_OK, packet.count >= headerSize else { return nil }
        let header = Header(
            isKeyframe: info.is_keyframe != 0,
            fragIndex: info.fragment_index,
            fragCount: info.fragment_count,
            frameSeq: info.frame_seq,
            gopEpoch: info.gop_epoch
        )
        let payloadStart = packet.index(packet.startIndex, offsetBy: headerSize)
        return (header, Data(packet[payloadStart..<packet.endIndex]))
    }
}

/// Thin owner of the Rust UDP reassembler. Core owns every assembly, reorder window, epoch barrier
/// and loss decision; Swift only preserves the existing Output API and copies borrowed frames.
public final class UdpVideoReassembler {
    public struct BufferedFrame: Equatable {
        public let data: Data
        public let isKeyframe: Bool
    }

    public enum Output: Equatable {
        case frame(Data, isKeyframe: Bool)
        case incomplete
        case stale
        case malformed
    }

    private let owner: OpaquePointer
    private var readyFrames = [BufferedFrame]()

    public init() {
        var created: OpaquePointer?
        let status = sc_udp_video_reassembler_new_v1(&created)
        guard status == SC_OK, let created else {
            preconditionFailure("Rust UDP reassembler create failed: \(status)")
        }
        owner = created
    }

    deinit {
        UdpVideoCoreView.require(
            sc_udp_video_reassembler_free_v1(owner),
            operation: "reassembler free"
        )
    }

    public var needsKeyframe: Bool {
        state().needsKeyframe
    }

    public var shouldRequestKeyframe: Bool {
        state().shouldRequestKeyframe
    }

    /// Arm the Rust epoch barrier before replaying any early datagrams.
    public func prepareEpoch(_ epoch: UInt32, firstFrameSeq: UInt32? = nil) {
        readyFrames.removeAll(keepingCapacity: false)
        let status = sc_udp_video_reassembler_prepare_epoch_v1(
            owner,
            epoch,
            firstFrameSeq == nil ? 0 : 1,
            firstFrameSeq ?? 0
        )
        UdpVideoCoreView.require(status, operation: "reassembler prepare epoch")
    }

    /// Activate the pending epoch and drain every frame held behind the reliable keyframe barrier.
    @discardableResult
    public func activatePendingEpoch() -> [BufferedFrame]? {
        readyFrames.removeAll(keepingCapacity: false)
        var activated: UInt32 = 0
        UdpVideoCoreView.require(
            sc_udp_video_reassembler_activate_epoch_v1(owner, &activated),
            operation: "reassembler activate epoch"
        )
        guard activated != 0 else { return nil }
        return drainFrames()
    }

    public func reset() {
        readyFrames.removeAll(keepingCapacity: false)
        UdpVideoCoreView.require(
            sc_udp_video_reassembler_reset_v1(owner),
            operation: "reassembler reset"
        )
    }

    /// Ingest exactly one datagram and preserve the historical one-frame return API. If Core made
    /// additional continuous frames ready in this same call, they are copied into `readyFrames` for
    /// the receiver's immediate `drainReadyFrames()` step.
    public func ingest(_ packet: Data) -> Output {
        var kind: UInt32 = UInt32(SC_UDP_VIDEO_MALFORMED)
        let status = packet.withUnsafeBytes { bytes in
            sc_udp_video_reassembler_ingest_v1(
                owner,
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &kind
            )
        }
        guard status == SC_OK else {
            readyFrames.removeAll(keepingCapacity: false)
            return .malformed
        }
        if kind == UInt32(SC_UDP_VIDEO_FRAME) {
            readyFrames.append(contentsOf: drainFrames())
        }
        if let first = readyFrames.first {
            readyFrames.removeFirst()
            return .frame(first.data, isKeyframe: first.isKeyframe)
        }
        switch kind {
        case UInt32(SC_UDP_VIDEO_INCOMPLETE):
            return .incomplete
        case UInt32(SC_UDP_VIDEO_STALE):
            return .stale
        case UInt32(SC_UDP_VIDEO_MALFORMED):
            return .malformed
        case UInt32(SC_UDP_VIDEO_FRAME):
            return .malformed
        default:
            return .malformed
        }
    }

    /// Return copied frames produced by the same Core ingest call after the compatibility result.
    /// Core owns the reorder decision; this queue only bridges the historical one-output Swift API.
    public func drainReadyFrames() -> [BufferedFrame] {
        let output = readyFrames
        readyFrames.removeAll(keepingCapacity: false)
        return output
    }
}

private extension UdpVideoReassembler {
    struct State {
        let needsKeyframe: Bool
        let shouldRequestKeyframe: Bool
    }

    func state() -> State {
        var output = UdpVideoCoreView.makeState()
        let status = sc_udp_video_reassembler_state_v1(owner, &output)
        guard status == SC_OK else {
            // A state read failure must not make the caller believe that UDP is healthy.
            return State(needsKeyframe: true, shouldRequestKeyframe: true)
        }
        return State(
            needsKeyframe: output.needs_keyframe != 0,
            shouldRequestKeyframe: output.should_request_keyframe != 0
        )
    }

    func drainFrames() -> [BufferedFrame] {
        var frames = [BufferedFrame]()
        while true {
            var view = UdpVideoCoreView.makeBytesView()
            let status = sc_udp_video_reassembler_next_frame_v1(owner, &view)
            if status == SC_NO_FRAME { return frames }
            UdpVideoCoreView.require(status, operation: "reassembler next frame")
            guard let data = UdpVideoCoreView.copy(view) else {
                preconditionFailure("Rust UDP reassembler returned a null frame view")
            }
            frames.append(BufferedFrame(data: data, isKeyframe: view.is_keyframe != 0))
        }
    }
}
