import Foundation
import Network
import SuperconnectCore

/// Low-latency VIDEO-over-UDP transport (Supporter path). ⚠️ OPEN-CORE: `private` branch ONLY.
/// Carries VIDEO only — CONTROL + INPUT stay on the reliable TCP `Session`. Fire-and-forget
/// datagrams (no retransmit, no ordering guarantees); loss is handled by `UdpVideoReassembler`
/// (drop → request a keyframe over TCP). See docs/LOWLATENCY.md.

/// Sends encoded frames as UDP packets. `frameSeq` auto-increments per frame.
public final class UdpVideoSender {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "superconnect.udp.video.tx")
    private var seq: UInt32 = 0
    // Randomized per sender so delayed datagrams from a previous TCP session cannot collide after reconnect.
    private var gopEpoch: UInt32 = UInt32.random(in: UInt32.min...UInt32.max)

    // ── PACING (all state touched ONLY on `queue`; no locks) ──────────────────────────────────────────
    // Without spacing, one P-frame's ~40-90 fragments are fired as a Wi-Fi MICROBURST → AP/socket tail-drop
    // → the zero-tolerance reassembler discards the whole frame → request_keyframe + bitrate-throttle
    // cascade (blocky + laggy). We spread a frame's fragments across (a fraction of) the frame interval at
    // the encoder's live target bitrate + headroom, so the instantaneous wire rate matches what the Wi-Fi
    // tx queue can actually drain. Buffering is per-FRAME (a FIFO of fragment-groups) so a whole frame is the
    // atomic enqueue/drop unit — back-pressure drops the OLDEST WHOLE frame (one keyframe req), NEVER a torn
    // partial frame (which would decode to a GREEN garbage picture). pacingBps==0 ⇒ pacing OFF ⇒ EXACT
    // original back-to-back behavior (loopback test + any non-HostConnection caller byte-unchanged).
    private var pacingBps: Double = 0            // 0 = pacing disabled
    private var fragInterval: Double = 0         // seconds between fragments at pacingBps
    private var maxFrames = 0                    // bounded backlog in WHOLE frames (latency budget)
    private struct PendingFrame {
        let packets: [Data]
        var nextIndex: Int = 0
    }
    private var pending: [PendingFrame] = []      // FIFO of frames; each frame = ordered fragment list
    private var draining = false                 // a paced drain is already in flight on `queue`
    private var drainGeneration: UInt64 = 0      // invalidates asyncAfter callbacks at each GOP boundary
    // Scaled by setRate so the inter-burst timer stays ≥ ~3 ms even at high pacingBps — a fixed 8
    // datagrams needs sub-millisecond asyncAfter timers at ≥50 Mbps, below the dispatch floor, which
    // makes the pacer ITSELF the bottleneck (queue grows → whole-frame eviction → forced IDR).
    private var datagramsPerBurst = 8
    // While an IDR rides TCP, P-frames are held here (HostConnection pauses us) so they can't
    // compete with the keyframe for airtime or overflow the tablet's early-packet window.
    private var paused = false
    private var dropHandler: (() -> Void)?
    private var dropReportedForGop = false

    public init(host: String, port: UInt16, avoidVirtualInterfaces: Bool = false) {
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        let params = NWParameters.udp
        // This sender only exists on the paid low-latency path → always request the interactive-video
        // Wi-Fi access category (AC_VI) so the OS/AP prioritizes the video datagrams over best-effort.
        params.serviceClass = .interactiveVideo
        // CRITICAL: mirror TcpTransport's interface pinning. On a WIRELESS/LAN target, BIND to the
        // physical interface (Wi-Fi/Ethernet) so a VPN/utun that captures the tablet's LAN IP into its
        // tunnel can't swallow the VIDEO datagrams. Without this the TCP control path connects over en0
        // (it pins) but UDP video silently egresses the tunnel and never reaches the tablet → "connected,
        // no picture". Ignored for loopback (hdc/USB — UDP isn't used there anyway).
        if avoidVirtualInterfaces && !TcpTransport.isLoopback(host) {
            if let iface = TcpTransport.physicalInterface() {
                params.requiredInterface = iface
                TcpTransport.diag("UDP video pin requiredInterface=\(iface.name) type=\(iface.type) → \(host):\(port)")
            } else {
                params.prohibitedInterfaceTypes = [.other]   // last-resort fallback (matches TcpTransport)
                TcpTransport.diag("UDP video: no physical iface → prohibit(.other) → \(host):\(port)")
            }
        }
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        // Path/state visibility (UDP auto-fallback): before this, a failed/blocked UDP socket was
        // indistinguishable from a healthy one — the Mac would stream P-frames into the void while
        // the tablet showed a 4-second slideshow of TCP IDRs. The host watches .failed to downgrade.
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            self.queue.async { self.onStateChange?(state) }
        }
    }

    /// Connection state callbacks, delivered on the sender's serial `queue`. Set BEFORE start().
    public var onStateChange: ((NWConnection.State) -> Void)?

    public func start() { connection.start(queue: queue) }
    public func stop() {
        connection.cancel()
        queue.async {
            self.pending.removeAll()
            self.drainGeneration &+= 1
            self.draining = false
            self.paused = false
            self.dropHandler = nil
        }
    }

    /// Hold/resume P-frame pacing (used while an IDR rides the TCP link — see HostConnection).
    /// Held frames keep coalescing in `pending` under the usual maxFrames bound.
    public func setPaused(_ p: Bool) {
        queue.async {
            self.paused = p
            if !p { self.scheduleDrain() }
        }
    }

    /// Resume the current GOP after the receiver acknowledges its reliable keyframe. Idempotent so a
    /// duplicate control message or the compatibility timeout can safely call it again.
    public func activatePendingGop() {
        queue.async {
            self.paused = false
            self.scheduleDrain()
        }
    }

    /// Reports the first sender-side whole-frame eviction in each GOP. The host responds by forcing a
    /// reliable TCP IDR, because later encoded P-frames may depend on the evicted reference frame.
    public func setDropHandler(_ handler: @escaping () -> Void) {
        queue.async { self.dropHandler = handler }
    }

    /// Start a new GOP before its keyframe is sent over TCP. Runs on the same queue as `send`, so every
    /// queued old-GOP frame is removed before the epoch is published and any following P-frame is packetized.
    /// `drainGeneration` also stops the remainder of a frame already being paced by async callbacks.
    public func beginGop(_ completion: @escaping (_ epoch: UInt32, _ firstFrameSeq: UInt32) -> Void) {
        queue.async {
            self.gopEpoch &+= 1
            self.pending.removeAll()
            self.drainGeneration &+= 1
            self.draining = false
            self.dropReportedForGop = false
            completion(self.gopEpoch, self.seq)
        }
    }

    /// Set the pacing target. `targetBps` = the encoder's current (adaptive) bitrate; `fps` = frame rate.
    /// Spreads fragments at `targetBps × 1.5` (headroom drains one average frame in well under one frame
    /// interval). ⚠️ This factor is ON-DEVICE TUNED: a faster spread re-approaches the microburst that
    /// tail-drops whole frames on marginal Wi-Fi (loss → whole-frame discard → IDR cascade → stutter),
    /// which costs far more than the ~3 ms of frame-tail it saves. Do not raise without on-device data.
    /// targetBps/fps ≤ 0 ⇒ pacing OFF (original back-to-back send). Cheap to call live from the
    /// adaptive controller. Touched only on `queue`.
    public func setRate(targetBps: Int, fps: Int) {
        queue.async {
            guard targetBps > 0, fps > 0 else {
                // OFF means immediate sends from this point forward. Invalidate an already-paced frame and
                // remove queued frames so a later re-enable cannot resurrect stale pre-toggle video.
                self.pacingBps = 0
                self.maxFrames = 0
                self.pending.removeAll()
                self.drainGeneration &+= 1
                self.draining = false
                return
            }
            self.pacingBps = Double(targetBps) * 1.5   // 1.5× headroom — on-device proven; a faster spread re-approaches the microburst that tail-drops whole frames on marginal Wi-Fi
            self.fragInterval = Double(UdpVideoPacket.defaultMaxPayload + UdpVideoPacket.headerSize) * 8.0 / self.pacingBps
            self.datagramsPerBurst = max(8, min(64, Int((self.pacingBps / 8.0 / 1214.0) / 300.0)))   // ≥~3.3ms between bursts at any rate
            // One active frame is already outside this queue; retain only the newest single waiting frame.
            // More buffering improves throughput graphs but directly converts congestion into visible lag.
            self.maxFrames = 1
            self.scheduleDrain()
        }
    }

    /// Fire one UDP viability probe datagram immediately (bypasses the pacing queue — probes are
    /// control-plane, not video). The tablet echoes the token over reliable TCP; see UdpVideoPacket.
    public func sendProbe(token: UInt32) {
        queue.async {
            self.connection.send(content: UdpVideoPacket.encodeProbe(token: token), completion: .idempotent)
        }
    }

    /// Packetize one encoded frame and send its fragments. Runs on the sender's serial `queue` so the `seq`
    /// read-modify-write is single-threaded (VideoToolbox may invoke the outcome callback off any thread)
    /// and fragments stay ordered. When pacing is OFF (`pacingBps==0`) fragments fire back-to-back (original
    /// behavior); when ON they are enqueued as a whole frame and drained on a timer. `.idempotent` =
    /// fire-and-forget; a send on a cancelled connection (after stop()) is a silent no-op.
    /// `prefix` (FrameIdentityV1: VideoFrameMeta) rides fragment 0 without a full-frame copy.
    public func send(frame: Data, isKeyframe: Bool, maxPayload: Int = UdpVideoPacket.defaultMaxPayload,
                     prefix: Data = Data()) {
        queue.async {
            let s = self.seq; self.seq &+= 1
            let pkts = UdpVideoPacket.packetize(frame: frame, frameSeq: s, gopEpoch: self.gopEpoch,
                                                isKeyframe: isKeyframe, maxPayload: maxPayload,
                                                prefix: prefix)
            guard !pkts.isEmpty else {
                // Rust rejects an unrepresentable frame (for example >16 MiB or >65535 fragments).
                // Use the existing per-GOP drop signal so the host's established keyframe/fallback
                // path handles the loss; never enqueue an empty frame or revive the Swift codec.
                if !self.dropReportedForGop {
                    self.dropReportedForGop = true
                    self.dropHandler?()
                }
                return
            }
            guard self.pacingBps > 0 else {                                   // OFF: byte-identical original path
                for pkt in pkts { self.connection.send(content: pkt, completion: .idempotent) }
                return
            }
            self.pending.append(PendingFrame(packets: pkts))                  // WHOLE frame enqueued atomically
            var dropped = false
            while self.pending.count > self.maxFrames {
                self.pending.removeFirst()
                dropped = true
            }
            if dropped && !self.dropReportedForGop {
                self.dropReportedForGop = true
                self.dropHandler?()
            }
            self.scheduleDrain()
        }
    }

    /// Begin draining the next queued frame if not already draining. Runs on `queue`.
    private func scheduleDrain() {
        guard !paused, !draining, pacingBps > 0, !pending.isEmpty else { return }
        draining = true
        let frame = pending.removeFirst()                                     // a full frame is paced contiguously
        sendNextBurst(frame: frame, generation: drainGeneration)
    }
    /// Send a small datagram group with `NWConnection.batch`, then pace the next group. This reduces
    /// dispatch/timer overhead by ~8× while keeping the frame spread across a bounded fraction of its
    /// interval instead of dumping one large microburst into the Wi-Fi queue.
    private func sendNextBurst(frame: PendingFrame, generation: UInt64) {
        guard generation == drainGeneration else { return }
        var frame = frame
        guard frame.nextIndex < frame.packets.count else { draining = false; scheduleDrain(); return }
        let end = min(frame.nextIndex + datagramsPerBurst, frame.packets.count)
        let sent = end - frame.nextIndex
        connection.batch {
            while frame.nextIndex < end {
                connection.send(content: frame.packets[frame.nextIndex], completion: .idempotent)
                frame.nextIndex += 1
            }
        }
        queue.asyncAfter(deadline: .now() + fragInterval * Double(sent)) { [weak self] in
            self?.sendNextBurst(frame: frame, generation: generation)
        }
    }
}

/// Binds a UDP listener, reassembles incoming packets, and emits whole frames. Sets `onNeedKeyframe`
/// when loss is detected so the caller can request an IDR over the TCP control channel.
public final class UdpVideoReceiver {
    public var onFrame: ((_ frame: Data, _ isKeyframe: Bool) -> Void)?
    public var onNeedKeyframe: (() -> Void)?
    public private(set) var boundPort: UInt16 = 0

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "superconnect.udp.video.rx")
    private let reassembler = UdpVideoReassembler()
    private var conns: [NWConnection] = []

    public init() {}

    /// Mirror the hybrid receiver's TCP keyframe barrier for loopback/integration users.
    public func prepareEpoch(_ epoch: UInt32, firstFrameSeq: UInt32? = nil) {
        queue.async { self.reassembler.prepareEpoch(epoch, firstFrameSeq: firstFrameSeq) }
    }
    public func activatePendingEpoch() {
        queue.async {
            guard let frames = self.reassembler.activatePendingEpoch() else { return }
            for frame in frames { self.onFrame?(frame.data, frame.isKeyframe) }
            if self.reassembler.shouldRequestKeyframe { self.onNeedKeyframe?() }
        }
    }

    /// Bind a UDP listener. `port` 0 ⇒ ephemeral; `onReady` reports the actual bound port.
    public func start(port: UInt16 = 0, onReady: ((UInt16) -> Void)? = nil) {
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        guard let l = try? NWListener(using: .udp, on: nwPort) else { return }
        listener = l
        l.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let p = l.port?.rawValue { self?.boundPort = p; onReady?(p) }
        }
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        l.start(queue: queue)
    }

    private func accept(_ conn: NWConnection) {
        conns.append(conn)
        conn.start(queue: queue)
        receiveLoop(conn)
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let result = self.reassembler.ingest(data)
                var ready = [UdpVideoReassembler.BufferedFrame]()
                if case let .frame(frame, isKeyframe) = result {
                    ready.append(.init(data: frame, isKeyframe: isKeyframe))
                }
                ready.append(contentsOf: self.reassembler.drainReadyFrames())
                for frame in ready where frame.isKeyframe || !self.reassembler.needsKeyframe {
                    self.onFrame?(frame.data, frame.isKeyframe)
                }
                if self.reassembler.shouldRequestKeyframe { self.onNeedKeyframe?() }
            }
            if error == nil { self.receiveLoop(conn) }   // re-arm unless the datagram socket failed
        }
    }

    public func stop() {
        conns.forEach { $0.cancel() }; conns.removeAll()
        listener?.cancel(); listener = nil
    }
}
