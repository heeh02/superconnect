/*
 * UdpVideoReceiver — tablet-side Standard low-latency VIDEO-over-UDP receiver (Phase 2 #2d).
 * ⚠️ OPEN-CORE: PRIVATE branch ONLY — never merge to public dev/main.
 *
 * A SEPARATE, self-contained module: binds a UDP socket, feeds each datagram to the Rust-owned
 * `UdpVideoReassembler` adapter, and emits whole frames to the decoder via `onFrame`. When loss
 * is detected it raises `onNeedKeyframe` so the caller can request an IDR over the reliable TCP control
 * channel. It knows NOTHING about Session / display-mode / input — the proven TCP video path is
 * entirely untouched; this only runs in addition, and the Mac only sends UDP when the user is entitled
 * + toggled it on + on a wireless link. See docs/LOWLATENCY.md.
 */
import socket from '@ohos.net.socket';
import hilog from '@ohos.hilog';
import { UdpVideoReassembler, ReassemblyKind, ReassemblyResult } from '../protocol/UdpVideoPacket';
import { parseUdpProbe } from 'entry/ets/protocol/VideoFrameMeta';
import { allocateUdpAdapterId, IUdpVideoReceiver } from './WorkerUdpVideoReceiver';

/** First UDP port tried for the low-latency video channel; small fallback range if occupied. */
const UDP_VIDEO_PORT_BASE: number = 8890;
const UDP_VIDEO_PORT_TRIES: number = 8;
/** OS receive-buffer size (bytes) for the UDP video socket. A keyframe is hundreds of ~1200B fragments
 *  sent back-to-back; the default SO_RCVBUF overflows on that burst and silently drops fragments, so the
 *  keyframe never reassembles and the decoder shows green/garbage. A large buffer lets the burst land. */
const UDP_RECV_BUFFER_BYTES: number = 4 * 1024 * 1024;
/** Min spacing between request_keyframe sends while loss persists (ms). needsKeyframe latches true on
 *  EVERY datagram until a keyframe completes, so an un-throttled request would fire once per *fragment*
 *  (hundreds/s under sustained loss) — a flood on the reliable TCP control channel. Throttling to this
 *  interval bounds the request rate while still re-requesting if the IDR itself is lost (not a one-shot
 *  edge), and the timer resets on recovery so a fresh loss requests immediately. */
const UDP_KEYFRAME_REQ_MIN_INTERVAL_MS: number = 100;

export class UdpVideoReceiver implements IUdpVideoReceiver {
  readonly adapterId: number = allocateUdpAdapterId();
  private udp: socket.UDPSocket | null = null;
  private reassembler: UdpVideoReassembler = new UdpVideoReassembler();
  private boundPort: number = 0;
  private log: (s: string) => void;
  // Wall-clock (ms) of the last request_keyframe; throttles the loss-recovery feedback (see above).
  private lastKeyframeReqMs: number = 0;
  // SOURCE FILTER (review HIGH#3): the IP of the paired TCP client. UDP is unauthenticated and the
  // socket is bound on 0.0.0.0, so without this ANY LAN host could spray datagrams into our decoder
  // (corrupt/forged video, or a cheap DoS that latches needsKeyframe forever). Set by the transport via
  // ReceiverConnection when a client authenticates; '' = no active client → accept nothing on the LAN.
  // A wired/loopback client sets '127.0.0.1'. Datagrams from any other source are dropped silently.
  private expectedSource: string = '';
  // Count + rate-limit the "dropped foreign datagram" log so a flood can't spam the log (1/sec max).
  private foreignDrops: number = 0;
  private lastForeignLogMs: number = 0;
  // DIAGNOSTIC per-second loss telemetry: is the wireless 卡 receiver-side socket overflow (high loss% on a
  // link where TCP is smooth) or the brutal freeze-on-any-loss response (low loss% yet still janky)?
  private statWindowMs: number = 0;
  private statDatagrams: number = 0;   // datagrams accepted from the expected source this window
  private statDelivered: number = 0;   // whole frames reassembled this window
  private statLost: number = 0;        // frame-loss events (reassembler abandoned an incomplete frame) this window
  private prevNeedsKf: boolean = false;
  private startCalled: boolean = false;
  private stopped: boolean = false;
  private runtimeFailureReported: boolean = false;

  /** Whole decoded-ready frame ready for `sc.pushVideo`. */
  onFrame: ((frame: Uint8Array, isKeyframe: boolean) => void) | null = null;
  /** Loss detected → caller should request an IDR over TCP CONTROL. */
  onNeedKeyframe: (() => void) | null = null;
  onRuntimeFailure: (() => void) | null = null;
  /** UDP viability probe from the Mac (FrameIdentityV1) → echo the token over TCP CONTROL. */
  onProbe: ((token: number) => void) | null = null;

  constructor(log: (s: string) => void) { this.log = log; }

  /**
   * Restrict accepted datagrams to a single source IP — the paired/authenticated TCP client (review
   * HIGH#3). '' clears the filter to "no active client" (drop everything on the LAN); the wired path
   * passes '127.0.0.1'. Normalized so an IPv4-mapped IPv6 form (`::ffff:a.b.c.d`) compares equal.
   */
  setExpectedSource(addr: string): void {
    const norm: string = UdpVideoReceiver.normalizeAddr(addr);
    if (norm === this.expectedSource) { return; }
    this.expectedSource = norm;
    // The active client changed (a new session, or '' = client gone). The Mac restarts frameSeq=0 per
    // session, so the reassembler MUST forget its old high lastDelivered or every packet of the next
    // session is rejected as Stale and the UDP video silently dies. Reset on every source change.
    this.reassembler.reset();
    this.log('UDP video source filter = ' + (norm.length > 0 ? norm : '(none — dropping LAN datagrams)'));
  }

  /** Lower-case + strip the `::ffff:` IPv4-mapped-IPv6 prefix so the TCP remote IP and the UDP
   *  remoteInfo.address compare equal regardless of which family the stack reports. */
  private static normalizeAddr(addr: string): string {
    let a: string = addr.toLowerCase();
    if (a.indexOf('::ffff:') === 0) { a = a.substring(7); }
    return a;
  }

  /**
   * Bind a fixed UDP port (with a small fallback range) on `bindAddress`. Returns the bound port, or 0
   * on failure. A fresh reassembler per bind so a re-listen starts clean. Binding always succeeds-or-0
   * — a failure just means no UDP port is advertised and the Mac falls back to TCP.
   */
  async start(bindAddress: string, preferredPort: number): Promise<number> {
    if (this.startCalled) { return 0; }
    this.startCalled = true;
    this.stopped = false;
    this.reassembler.close();
    this.reassembler = new UdpVideoReassembler();
    if (!this.reassembler.available) {
      this.log('UDP Rust reassembler unavailable (low-latency unavailable; TCP path unaffected)');
      return 0;
    }
    this.lastKeyframeReqMs = 0;   // fresh stream → next loss requests immediately
    this.foreignDrops = 0;
    this.lastForeignLogMs = 0;
    this.statWindowMs = 0;
    this.statDatagrams = 0;
    this.statDelivered = 0;
    this.statLost = 0;
    this.prevNeedsKf = false;
    const firstPort: number = preferredPort > 0 ? preferredPort : UDP_VIDEO_PORT_BASE;
    const tries: number = preferredPort > 0 ? 1 : UDP_VIDEO_PORT_TRIES;
    for (let i = 0; i < tries; i++) {
      const port: number = firstPort + i;
      const udp: socket.UDPSocket = socket.constructUDPSocketInstance();
      try {
        const addr: socket.NetAddress = { address: bindAddress, port: port, family: 1 };
        await udp.bind(addr);
        if (this.stopped) {
          try { udp.close(); } catch (e) { /* best-effort */ }
          return 0;
        }
        // Grow the OS receive buffer so a keyframe's back-to-back fragment burst doesn't overflow
        // SO_RCVBUF and get dropped (→ keyframe never completes → green/garbage). Best-effort.
        try {
          const opts: socket.UDPExtraOptions = { receiveBufferSize: UDP_RECV_BUFFER_BYTES, reuseAddress: true };
          await udp.setExtraOptions(opts);
        } catch (e) {
          this.log('UDP setExtraOptions failed ' + JSON.stringify(e));
        }
        udp.on('message', (info: socket.SocketMessageInfo): void => { this.onDatagram(info); });
        udp.on('error', (error: Object): void => {
          this.log('UDP video socket error ' + JSON.stringify(error));
          this.reportRuntimeFailure();
        });
        this.udp = udp;
        this.boundPort = port;
        this.log('UDP video receiver bound ' + bindAddress + ':' + port);
        hilog.info(0x0, 'SCDIAG', 'UDP video bound %{public}s:%{public}d rcvbuf=%{public}d', bindAddress, port, UDP_RECV_BUFFER_BYTES);
        return port;
      } catch (e) {
        try { udp.close(); } catch (e2) { /* best-effort */ }
      }
    }
    this.log('UDP video receiver bind failed (low-latency unavailable; TCP path unaffected)');
    return 0;
  }

  private onDatagram(info: socket.SocketMessageInfo): void {
    // SOURCE FILTER (review HIGH#3): accept datagrams ONLY from the paired TCP client. When no client is
    // active (expectedSource === '') we drop everything — the Mac only sends UDP after it authenticates
    // over TCP, so a datagram arriving with no active session is necessarily foreign. This is checked
    // BEFORE reassembly so a foreign sender can't corrupt reassembly state or latch needsKeyframe.
    const src: string = UdpVideoReceiver.normalizeAddr(info.remoteInfo.address);
    if (this.expectedSource.length === 0 || src !== this.expectedSource) {
      this.foreignDrops++;
      const now: number = Date.now();
      if (now - this.lastForeignLogMs >= 1000) {
        this.lastForeignLogMs = now;
        this.log('UDP dropped ' + this.foreignDrops + ' datagram(s) from unexpected source ' + src
                 + ' (expected ' + (this.expectedSource.length > 0 ? this.expectedSource : 'none') + ')');
        this.foreignDrops = 0;
      }
      return;
    }
    const bytes: Uint8Array = new Uint8Array(info.message);
    // UDP viability probe (FrameIdentityV1): NOT a video packet — echo the token via the host so the
    // Mac's probe handshake completes. Checked before the reassembler (it would be "malformed" there).
    const probeToken: number | null = parseUdpProbe(bytes);
    if (probeToken !== null) {
      this.log('UDP probe received token=' + probeToken);
      this.onProbe?.(probeToken);
      return;
    }
    const res: ReassemblyResult = this.reassembler.ingest(bytes);
    const ready: ReassemblyResult[] = [res, ...this.reassembler.drainReadyFrames()];
    // ── DIAGNOSTIC per-second loss telemetry (temporary): quantify UDP frame-loss to locate the 卡. ──
    this.statDatagrams++;
    for (const item of ready) {
      if (item.kind === ReassemblyKind.Frame) { this.statDelivered++; }
    }
    const kfNow: boolean = this.reassembler.needsKeyframe;
    if (kfNow && !this.prevNeedsKf) { this.statLost++; }   // false→true = a fresh frame-loss event
    this.prevNeedsKf = kfNow;
    const tnow: number = Date.now();
    if (this.statWindowMs === 0) {
      this.statWindowMs = tnow;
    } else if (tnow - this.statWindowMs >= 1000) {
      const denom: number = this.statDelivered + this.statLost;
      const lossPct: number = denom > 0 ? Math.round(this.statLost * 1000 / denom) / 10 : 0;
      hilog.info(0x0, 'SCDIAG', 'UDP stats: %{public}d dgram/s, %{public}d frames, %{public}d lost (%{public}s%% loss)',
                 this.statDatagrams, this.statDelivered, this.statLost, lossPct.toString());
      this.statWindowMs = tnow; this.statDatagrams = 0; this.statDelivered = 0; this.statLost = 0;
    }
    // GREEN-GATE: deliver a reassembled UDP frame to the decoder ONLY when we are NOT awaiting a keyframe.
    // After a UDP loss the reassembler latches needsKeyframe and abandons the lost frame; every subsequent
    // UDP frame is a P-frame that REFERENCES the lost one, so decoding it produces GREEN garbage and the
    // picture never refines past the soft keyframe (blur). Instead, DROP those post-loss P-frames — the
    // decoder freezes on the last good (sharp) frame, clean rather than green — until a fresh keyframe
    // (which rides reliable TCP) re-anchors the stream and clears the latch via notifyKeyframeReceived().
    // Keyframes never ride UDP, so res.isKeyframe is effectively always false here; the gate reduces to
    // "deliver iff !needsKeyframe". This also removes the hybrid TCP-I/UDP-P ordering race (a new-GOP
    // P-frame can't reach the decoder ahead of its keyframe). request_keyframe below drives the re-anchor.
    for (const item of ready) {
      if (item.kind === ReassemblyKind.Frame && item.frame !== null && this.onFrame !== null
          && (item.isKeyframe || !this.reassembler.needsKeyframe)) {
        if (item.isKeyframe) {
          hilog.info(0x0, 'SCDIAG', 'UDP keyframe reassembled %{public}d bytes', item.frame.length);
        }
        this.onFrame(item.frame, item.isKeyframe);
      }
    }
    // Loss recovery, THROTTLED (see UDP_KEYFRAME_REQ_MIN_INTERVAL_MS): re-fire request_keyframe at most
    // once per interval while needsKeyframe stays latched, so sustained loss can't flood TCP CONTROL,
    // yet a lost IDR is still re-requested. Reset the timer once recovered so the next loss is immediate.
    this.requestKeyframeIfNeeded();
  }

  /** The bound UDP port (0 if not bound) — advertised to the Mac in hello_ack as `udpVideoPort`. */
  port(): number { return this.boundPort; }

  /** CONTROL precedes the TCP keyframe: hold matching P-frames until that IDR reaches the decoder. */
  prepareEpoch(epoch: number, firstFrameSeq: number): void {
    this.reassembler.prepareEpoch(epoch, firstFrameSeq);
    this.lastKeyframeReqMs = 0;
  }

  /** A keyframe arrived over reliable TCP. Activate its epoch and release any complete P-frames that
   *  arrived early; if their dependency chain had a gap, request another IDR instead. */
  notifyKeyframeReceived(): void {
    const held: ReassemblyResult[] | null = this.reassembler.activatePendingEpoch();
    if (held === null) { return; }
    for (const result of held) {
      if (result.frame !== null) { this.onFrame?.(result.frame, result.isKeyframe); }
    }
    this.requestKeyframeIfNeeded();
  }

  stop(): void {
    if (this.stopped) { return; }
    this.stopped = true;
    const u: socket.UDPSocket | null = this.udp;
    this.udp = null;
    this.boundPort = 0;
    this.expectedSource = '';   // next client must re-authenticate to be accepted as the UDP source
    this.reassembler.close();
    if (u !== null) {
      try { u.off('message'); } catch (e) { /* best-effort */ }
      try { u.off('error'); } catch (e) { /* best-effort */ }
      u.close().then((): void => {}).catch((e: Object): void => { this.log('UDP close ' + JSON.stringify(e)); });
    }
  }

  private reportRuntimeFailure(): void {
    if (this.stopped || this.boundPort <= 0 || this.runtimeFailureReported) { return; }
    this.runtimeFailureReported = true;
    const current: socket.UDPSocket | null = this.udp;
    this.udp = null;
    this.boundPort = 0;
    if (current !== null) {
      try { current.off('message'); } catch (e) { /* best-effort */ }
      try { current.off('error'); } catch (e) { /* best-effort */ }
      try { current.close(); } catch (e) { /* best-effort */ }
    }
    this.reassembler.close();
    this.onRuntimeFailure?.();
  }

  private requestKeyframeIfNeeded(): void {
    if (this.reassembler.shouldRequestKeyframe()) {
      const now: number = Date.now();
      if (this.onNeedKeyframe !== null && (now - this.lastKeyframeReqMs) >= UDP_KEYFRAME_REQ_MIN_INTERVAL_MS) {
        this.lastKeyframeReqMs = now;
        hilog.info(0x0, 'SCDIAG', 'UDP loss → request_keyframe');
        this.onNeedKeyframe();
      }
    } else {
      this.lastKeyframeReqMs = 0;
    }
  }
}
