/*
 * UdpVideoWorker — runs the Standard low-latency UDP video receive path off the ArkTS UI thread.
 * ⚠️ OPEN-CORE: PRIVATE branch ONLY — never merge to public dev/main.
 *
 * WHY: receiving UDP on the UI thread fired thousands of per-packet callbacks/sec that competed with
 * rendering → the OS socket buffer overflowed → fragments dropped → keyframe storm → stutter (卡), even
 * though the link was clean (TCP stayed smooth). Owning the socket + reassembly HERE lets the socket drain
 * promptly; only whole reassembled frames cross back to the host (zero-copy ArrayBuffer transfer, ~60/sec),
 * where the native decoder (sc.pushVideo) and XComponent surface stay. Logic mirrors UdpVideoReceiver
 * EXACTLY — same Rust-owned UdpVideoReassembler adapter, source filter, green-gate, keyframe-request
 * throttle. No ArkTS packet/reassembly algorithm is retained as a production fallback.
 */
import worker, { ThreadWorkerGlobalScope, MessageEvents } from '@ohos.worker';
import socket from '@ohos.net.socket';
import hilog from '@ohos.hilog';
import { UdpVideoReassembler, ReassemblyKind, ReassemblyResult } from '../protocol/UdpVideoPacket';
import { parseUdpProbe } from 'entry/ets/protocol/VideoFrameMeta';

const UDP_VIDEO_PORT_BASE: number = 8890;
const UDP_VIDEO_PORT_TRIES: number = 8;
const UDP_RECV_BUFFER_BYTES: number = 4 * 1024 * 1024;
const UDP_KEYFRAME_REQ_MIN_INTERVAL_MS: number = 100;

/** Messages FROM host → worker. */
interface InMsg {
  kind: string;
  bindAddress?: string;
  preferredPort?: number;
  addr?: string;
  epoch?: number;
  firstFrameSeq?: number;
}
/** Messages worker → host. `payload` (on a frame) is transferred (zero-copy), so it's detached here. */
interface FrameMsg { kind: string; isKeyframe: boolean; payload: ArrayBuffer; }
interface BoundMsg { kind: string; port: number; }
interface SignalMsg { kind: string; }
interface ProbeMsg { kind: string; token: number; }
type OutboundMsg = FrameMsg | BoundMsg | SignalMsg | ProbeMsg;

const workerPort: ThreadWorkerGlobalScope = worker.workerPort;

let udp: socket.UDPSocket | null = null;
let reassembler: UdpVideoReassembler = new UdpVideoReassembler();
let expectedSource: string = '';
let lastKeyframeReqMs: number = 0;
// Per-second loss telemetry (diagnostic): proves whether moving off the UI thread cut the loss.
let statWindowMs: number = 0;
let statDatagrams: number = 0;
let statDelivered: number = 0;
let statLost: number = 0;
let prevNeedsKf: boolean = false;
let stopping: boolean = false;
let startupReported: boolean = false;
let runtimeFailureReported: boolean = false;

function postBound(port: number): void {
  if (startupReported || stopping) { return; }
  startupReported = true;
  const message: BoundMsg = { kind: 'bound', port: port };
  postOutbound(message);
}

function stopSocket(): void {
  const current: socket.UDPSocket | null = udp;
  udp = null;
  if (current !== null) {
    try { current.off('message'); } catch (e) { /* best-effort */ }
    try { current.off('error'); } catch (e) { /* best-effort */ }
    try { current.close(); } catch (e) { /* best-effort */ }
  }
  reassembler.close();
}

function guardedZeroize(frame: Uint8Array | null): void {
  if (frame === null) { return; }
  try {
    // A successful transfer detaches the backing buffer. Never touch that transferred ownership.
    if (frame.byteLength > 0) { frame.fill(0); }
  } catch (e) { /* detached or otherwise no longer worker-owned */ }
}

/** Sole worker → host effect boundary. Terminal notification is best-effort and never recurses. */
function postOutbound(message: OutboundMsg, transfer: ArrayBuffer[] | null = null,
                      ownedFrame: Uint8Array | null = null,
                      terminalNotification: boolean = false): boolean {
  if (!terminalNotification && (stopping || runtimeFailureReported)) {
    guardedZeroize(ownedFrame);
    return false;
  }
  try {
    if (transfer === null) { workerPort.postMessage(message); }
    else { workerPort.postMessage(message, transfer); }
    return true;
  } catch (e) {
    // A throw normally precedes transfer; guard the zeroize in case the platform detached first.
    guardedZeroize(ownedFrame);
    if (!terminalNotification) { reportRuntimeFailure(); }
    return false;
  }
}

function reportRuntimeFailure(): void {
  if (stopping || !startupReported || runtimeFailureReported) { return; }
  runtimeFailureReported = true;
  stopping = true;
  stopSocket();
  const signal: SignalMsg = { kind: 'runtimeFailure' };
  postOutbound(signal, null, null, true);
}

function normalizeAddr(addr: string): string {
  let a: string = addr.toLowerCase();
  if (a.indexOf('::ffff:') === 0) { a = a.substring(7); }
  return a;
}

function postFrame(result: ReassemblyResult): boolean {
  if (result.frame === null) { return true; }
  const frame: Uint8Array = result.frame;
  const ab: ArrayBuffer = result.frame.buffer as ArrayBuffer;
  const fm: FrameMsg = { kind: 'frame', isKeyframe: result.isKeyframe, payload: ab };
  return postOutbound(fm, [ab], frame);
}

function requestKeyframeIfNeeded(): boolean {
  if (stopping || runtimeFailureReported) { return false; }
  if (reassembler.shouldRequestKeyframe()) {
    const now: number = Date.now();
    if (now - lastKeyframeReqMs >= UDP_KEYFRAME_REQ_MIN_INTERVAL_MS) {
      lastKeyframeReqMs = now;
      const sig: SignalMsg = { kind: 'needKeyframe' };
      return postOutbound(sig);
    }
  } else {
    lastKeyframeReqMs = 0;
  }
  return true;
}

function onDatagram(info: socket.SocketMessageInfo): void {
  if (stopping || runtimeFailureReported) { return; }
  // SOURCE FILTER (review HIGH#3): accept only datagrams from the paired/authenticated TCP client.
  const src: string = normalizeAddr(info.remoteInfo.address);
  if (expectedSource.length === 0 || src !== expectedSource) { return; }
  const bytes: Uint8Array = new Uint8Array(info.message);
  // UDP viability probe (FrameIdentityV1): NOT a video packet — report it to the host so it can echo
  // the token over reliable TCP (udp_probe_ack). Checked before the reassembler, which would
  // otherwise reject it as malformed and pollute the loss stats.
  const probeToken: number | null = parseUdpProbe(bytes);
  if (probeToken !== null) {
    const msg: ProbeMsg = { kind: 'probe', token: probeToken };
    postOutbound(msg);
    return;
  }
  const res: ReassemblyResult = reassembler.ingest(bytes);
  const ready: ReassemblyResult[] = [res, ...reassembler.drainReadyFrames()];

  // Diagnostic loss telemetry (worker thread).
  statDatagrams++;
  for (const item of ready) {
    if (item.kind === ReassemblyKind.Frame) { statDelivered++; }
  }
  const kfNow: boolean = reassembler.needsKeyframe;
  if (kfNow && !prevNeedsKf) { statLost++; }
  prevNeedsKf = kfNow;
  const tnow: number = Date.now();
  if (statWindowMs === 0) {
    statWindowMs = tnow;
  } else if (tnow - statWindowMs >= 1000) {
    const denom: number = statDelivered + statLost;
    const lossPct: number = denom > 0 ? Math.round(statLost * 1000 / denom) / 10 : 0;
    hilog.info(0x0, 'SCDIAG', 'UDP stats(worker): %{public}d dgram/s, %{public}d frames, %{public}d lost (%{public}s%% loss)',
               statDatagrams, statDelivered, statLost, lossPct.toString());
    statWindowMs = tnow; statDatagrams = 0; statDelivered = 0; statLost = 0;
  }

  // GREEN-GATE: deliver a reassembled frame ONLY when not awaiting a keyframe (a post-loss P-frame
  // references the lost frame → green). Keyframes ride TCP, so res.isKeyframe is effectively always false.
  for (let index: number = 0; index < ready.length; index++) {
    const item: ReassemblyResult = ready[index];
    if (item.kind === ReassemblyKind.Frame && item.frame !== null
        && (item.isKeyframe || !reassembler.needsKeyframe)) {
      if (!postFrame(item)) {
        for (let remaining: number = index + 1; remaining < ready.length; remaining++) {
          guardedZeroize(ready[remaining].frame);
        }
        return;
      }   // zero-copy: ownership moves to the host
    }
  }
  // Loss recovery over TCP, THROTTLED — fire request_keyframe at most once per interval while latched.
  requestKeyframeIfNeeded();
}

async function startSocket(bindAddress: string, preferredPort: number): Promise<void> {
  stopping = false;
  startupReported = false;
  runtimeFailureReported = false;
  reassembler.close();
  reassembler = new UdpVideoReassembler();
  if (!reassembler.available) {
    postBound(0);
    return;
  }
  lastKeyframeReqMs = 0;
  const firstPort: number = preferredPort > 0 ? preferredPort : UDP_VIDEO_PORT_BASE;
  const tries: number = preferredPort > 0 ? 1 : UDP_VIDEO_PORT_TRIES;
  for (let i = 0; i < tries; i++) {
    const port: number = firstPort + i;
    const s: socket.UDPSocket = socket.constructUDPSocketInstance();
    try {
      const addr: socket.NetAddress = { address: bindAddress, port: port, family: 1 };
      await s.bind(addr);
      if (stopping) {
        try { s.close(); } catch (e) { /* best-effort */ }
        return;
      }
      try {
        const opts: socket.UDPExtraOptions = { receiveBufferSize: UDP_RECV_BUFFER_BYTES, reuseAddress: true };
        await s.setExtraOptions(opts);
      } catch (e) { /* best-effort */ }
      s.on('message', (info: socket.SocketMessageInfo): void => { onDatagram(info); });
      s.on('error', (error: Object): void => {
        hilog.error(0x0, 'SCDIAG', 'UDP video socket error(worker) %{public}s', JSON.stringify(error));
        reportRuntimeFailure();
      });
      udp = s;
      hilog.info(0x0, 'SCDIAG', 'UDP video bound(worker) %{public}s:%{public}d', bindAddress, port);
      postBound(port);
      return;
    } catch (e) {
      try { s.close(); } catch (e2) { /* best-effort */ }
    }
  }
  postBound(0);   // bind failed → host falls back to the in-UI receiver
}

workerPort.onmessage = (e: MessageEvents): void => {
  const m: InMsg = e.data as InMsg;
  const kind: string = m.kind;
  if (runtimeFailureReported || (stopping && kind !== 'start')) { return; }
  if (kind === 'start') {
    startSocket(m.bindAddress as string, m.preferredPort as number);
  } else if (kind === 'expectedSource') {
    const n: string = normalizeAddr(m.addr as string);
    if (n !== expectedSource) { expectedSource = n; reassembler.reset(); }
  } else if (kind === 'prepareEpoch') {
    reassembler.prepareEpoch(m.epoch as number, m.firstFrameSeq as number);
    lastKeyframeReqMs = 0;
    prevNeedsKf = false;
  } else if (kind === 'keyframeReceived') {
    const held: ReassemblyResult[] | null = reassembler.activatePendingEpoch();
    if (held !== null) {
      for (let index: number = 0; index < held.length; index++) {
        if (postFrame(held[index])) { continue; }
        for (let remaining: number = index + 1; remaining < held.length; remaining++) {
          guardedZeroize(held[remaining].frame);
        }
        return;
      }
      if (!stopping && !runtimeFailureReported) { requestKeyframeIfNeeded(); }
    }
  } else if (kind === 'stop') {
    stopping = true;
    stopSocket();
  }
};

workerPort.onmessageerror = (e: MessageEvents): void => {
  hilog.error(0x0, 'SCDIAG', 'UdpVideoWorker onmessageerror');
};
