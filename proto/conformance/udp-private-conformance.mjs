#!/usr/bin/env node
// Standard UDP conformance imports the production ArkTS wrapper with only its native module import
// redirected to a host addon. Packet/reassembly behavior runs through the actual NAPI and Rust Core.
//   SC_UDP_NATIVE_ADDON=/tmp/superconnect-udp.node node --experimental-transform-types \
//     --no-warnings proto/conformance/udp-private-conformance.mjs
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');                                   // proto/conformance -> repo root
const vectorsPath = process.argv[2] || join(root, 'proto', 'vectors-private.json');
const standardEtsDir = join(root, 'harmony', 'entry', 'src', 'standard', 'ets', 'protocol');
const mainEtsDir = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'protocol');
const addonPath = process.env.SC_UDP_NATIVE_ADDON;
if (!addonPath) {
  console.error('NOT_EXECUTED: SC_UDP_NATIVE_ADDON is required for real Rust UDP NAPI conformance');
  process.exit(77);
}
const tmp = mkdtempSync(join(tmpdir(), 'sc-udp-'));
process.on('exit', () => { rmSync(tmp, { recursive: true, force: true }); });
const nativeImport = "./CoreWireNativeRuntime.ts";
const udpText = readFileSync(join(standardEtsDir, 'UdpVideoPacket.ets'), 'utf8')
  .replaceAll("from 'libsuperconnect.so'", `from '${nativeImport}'`);
writeFileSync(join(tmp, 'UdpVideoPacket.ts'), udpText);
const metaText = readFileSync(join(mainEtsDir, 'VideoFrameMeta.ets'), 'utf8')
  .replaceAll("from './CoreWireRuntime'", "from './CoreWireRuntime.ts'")
  .replaceAll("from 'libsuperconnect.so'", `from '${nativeImport}'`);
writeFileSync(join(tmp, 'VideoFrameMeta.ts'), metaText);
const wireText = readFileSync(join(mainEtsDir, 'CoreWireRuntime.ets'), 'utf8')
  .replace(
    "import sc, {\n  CoreDecodedFrame,\n  CoreFrameDecoderHandle,\n  CoreVideoMetaDecode,\n} from 'libsuperconnect.so';",
    `import sc from '${nativeImport}';\nimport type { CoreDecodedFrame, CoreFrameDecoderHandle, CoreVideoMetaDecode } from '${nativeImport}';`,
  );
writeFileSync(join(tmp, 'CoreWireRuntime.ts'), wireText);
writeFileSync(join(tmp, 'CoreWireNativeRuntime.ts'), `
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const loaded = require(process.env.SC_UDP_NATIVE_ADDON);
const sc = loaded.default ?? loaded;
export default sc;
export type CoreDecodedFrame = { channel: number; flags: number; payload: Uint8Array };
export type CoreFrameDecoderHandle = object;
export type CoreVideoMetaDecode = {
  result: number; version: number; isSynthetic: boolean; isKeyframe: boolean;
  sourceFrameID: number; captureTimeMs: number; accessUnitSeq: number;
  payloadOffset: number; streamEpochLo: number; streamEpochHi: number;
};
export type CoreUdpVideoActivateResult = { activated: boolean; frames: CoreUdpVideoFrame[] };
export type CoreUdpVideoFrame = { frame: Uint8Array; isKeyframe: boolean };
export type CoreUdpVideoIngestResult = { kind: number; frames: CoreUdpVideoFrame[] };
export type CoreUdpVideoPacketInfo = {
  isKeyframe: boolean; fragIndex: number; fragCount: number; frameSeq: number; gopEpoch: number;
  payload: Uint8Array;
};
export type CoreUdpVideoReassemblerHandle = object;
export type CoreUdpVideoState = {
  needsKeyframe: boolean; shouldRequestKeyframe: boolean; hasPendingEpoch: boolean;
};
`);
const u = await import(join(tmp, 'UdpVideoPacket.ts'));
const m = await import(join(tmp, 'VideoFrameMeta.ts'));
const hexToBytes = (h) => Uint8Array.from(h.match(/../g) ?? [], (b) => parseInt(b, 16));
const bytesToHex = (u8) => Array.from(u8, (b) => b.toString(16).padStart(2, '0')).join('');

const vf = JSON.parse(readFileSync(vectorsPath, 'utf8'));
let pass = 0, fail = 0;
const check = (ok, msg) => { if (ok) { pass++; } else { fail++; console.error('  ✗ ' + msg); } };

check(u.UDP_VIDEO_HEADER_SIZE === vf.udpVideoHeaderSize,
      `header size ${u.UDP_VIDEO_HEADER_SIZE} != ${vf.udpVideoHeaderSize}`);

// FrameMeta v1 remains backward compatible; negotiated v2 adds a little-endian u64 stream epoch.
{
  const v1 = hexToBytes('534d0103040302010d0c0b0a14131211aabb');
  const p1 = m.parseVideoMeta(v1);
  check(p1 && p1.version === 1 && p1.fields.streamEpochHi === 0 &&
        p1.fields.streamEpochLo === 0 && bytesToHex(p1.rest) === 'aabb',
        'VideoFrameMeta v1 compatibility');

  const v2 = hexToBytes('534d0202a8a7a6a5a4a3a2a1040302011413121124232221aabb');
  const p2 = m.parseVideoMeta(v2);
  check(p2 && p2.version === 2 && p2.fields.streamEpochHi === 0xa1a2a3a4 &&
        p2.fields.streamEpochLo === 0xa5a6a7a8 &&
        p2.fields.sourceFrameID === 0x01020304 && bytesToHex(p2.rest) === 'aabb',
        'VideoFrameMeta v2 stream epoch');
  check(m.hasVideoMeta(hexToBytes('534d9900')) && m.parseVideoMeta(hexToBytes('534d9900')) === null,
        'VideoFrameMeta magic + unknown version is malformed, not legacy');
}

for (const v of vf.udpVideoVectors) {
  const frame = hexToBytes(v.frameHex);
  // encode: packetize must produce exactly the golden packets.
  const pkts = u.packetize(frame, v.frameSeq, v.gopEpoch, v.keyframe, v.maxPayload);
  const got = pkts.map(bytesToHex);
  check(JSON.stringify(got) === JSON.stringify(v.packetsHex),
        `packetize ${v.name}: got ${JSON.stringify(got)}, want ${JSON.stringify(v.packetsHex)}`);
  // decode: feeding the golden packets through the reassembler yields the original frame + keyframe.
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(v.gopEpoch);
  check(r.activatePendingEpoch(), `activate epoch ${v.name}`);
  let out = null;
  for (const ph of v.packetsHex) out = r.ingest(hexToBytes(ph));
  check(out && out.kind === u.ReassemblyKind.Frame &&
        bytesToHex(out.frame) === v.frameHex && out.isKeyframe === v.keyframe,
        `reassemble ${v.name}`);
}

// The native boundary must honor Uint8Array byteOffset/byteLength rather than the backing buffer.
{
  const backing = new Uint8Array([0xff, 1, 2, 3, 0xee]);
  const view = backing.subarray(1, 4);
  const packets = u.packetize(view, 31, 4, false, 1200);
  check(bytesToHex(packets[0].subarray(u.UDP_VIDEO_HEADER_SIZE)) === '010203',
        'native packetize honors typed-array subarray range');
}

// Preserve the old zero/negative payload behavior while rejecting numbers that cannot be represented
// exactly by a JavaScript Number at the NAPI boundary.
{
  check(u.packetize(new Uint8Array([1, 2]), 32, 4, false, 0).length === 2,
        'zero max payload maps to one-byte fragments');
  check(u.packetize(new Uint8Array([1, 2]), 32, 4, false, -5).length === 2,
        'negative max payload maps to one-byte fragments');
  let rejectedUnsafeInteger = false;
  try { u.packetize(new Uint8Array([1]), 33, 4, false, Number.MAX_SAFE_INTEGER + 2); }
  catch (_) { rejectedUnsafeInteger = true; }
  check(rejectedUnsafeInteger, 'unsafe max payload integer is rejected by native boundary');
}

// Preserve the one-output-per-ingest surface while a completed N+1 waits for N. The first returned
// frame must remain valid after the next native mutation.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(55, 10); r.activatePendingEpoch();
  const current = u.packetize(new Uint8Array([1, 2]), 10, 55, false, 1);
  const next = u.packetize(new Uint8Array([3]), 11, 55, false)[0];
  r.ingest(current[0]);
  r.ingest(next);
  const first = r.ingest(current[1]);
  const firstBytes = bytesToHex(first.frame);
  const second = r.ingest(u.packetize(new Uint8Array([4]), 12, 55, false)[0]);
  check(first.kind === u.ReassemblyKind.Frame && firstBytes === '0102' &&
        second.kind === u.ReassemblyKind.Frame && bytesToHex(second.frame) === '03',
        'native reassembler copies queued multi-frame output');
  r.close();
}

// Production receivers drain in the same datagram callback. Once N's last fragment arrives,
// N+1 is already complete and must not need a later network packet to reach the consumer.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(55, 10); r.activatePendingEpoch();
  const current = u.packetize(new Uint8Array([1, 2]), 10, 55, false, 1);
  const next = u.packetize(new Uint8Array([3]), 11, 55, false)[0];
  r.ingest(current[0]); r.ingest(next);
  const first = r.ingest(current[1]);
  const ready = r.drainReadyFrames();
  check(first.kind === u.ReassemblyKind.Frame && bytesToHex(first.frame) === '0102' &&
        ready.length === 1 && bytesToHex(ready[0].frame) === '03',
        'all contiguous ready frames drain without a future datagram');
  const later = r.ingest(u.packetize(new Uint8Array([4]), 12, 55, false)[0]);
  check(later.kind === u.ReassemblyKind.Frame && bytesToHex(later.frame) === '04' &&
        bytesToHex(first.frame) === '0102' && bytesToHex(ready[0].frame) === '03',
        'drained copies remain valid and are not delivered twice');
  r.close();
}

// The compatibility single-output API can leave copied frames unconsumed. A new reliable epoch
// replaces that old output just as it replaces the native assembly state.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(55, 10); r.activatePendingEpoch();
  const current = u.packetize(new Uint8Array([1, 2]), 10, 55, false, 1);
  r.ingest(current[0]);
  r.ingest(u.packetize(new Uint8Array([3]), 11, 55, false)[0]);
  r.ingest(current[1]); // N+1 remains in the adapter's copied-output queue.
  r.prepareEpoch(56, 100);
  const held = r.activatePendingEpoch();
  check(held !== null && held.length === 0 && r.drainReadyFrames().length === 0,
        'epoch prepare discards unconsumed copied frames from the old epoch');
  r.close();
}

// An atomic whole-frame drop leaves no partial assembly. One skipped sequence is held for the
// two-frame reorder grace; the following frame proves the gap and latches recovery.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(7); r.activatePendingEpoch();
  r.ingest(u.packetize(hexToBytes('01'), 10, 7, false)[0]);
  const held = r.ingest(u.packetize(hexToBytes('02'), 12, 7, false)[0]);
  const out = r.ingest(u.packetize(hexToBytes('03'), 13, 7, false)[0]);
  check(held.kind === u.ReassemblyKind.Incomplete &&
        out.kind === u.ReassemblyKind.Stale && r.needsKeyframe,
        'whole-frame sequence gap requests keyframe');
}

// The TCP epoch note carries the next UDP sequence. N+1 gets one-frame grace; N+2 proves N vanished.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(9, 100); r.activatePendingEpoch();
  const held = r.ingest(u.packetize(hexToBytes('01'), 101, 9, false)[0]);
  const out = r.ingest(u.packetize(hexToBytes('02'), 102, 9, false)[0]);
  check(held.kind === u.ReassemblyKind.Incomplete &&
        out.kind === u.ReassemblyKind.Stale && r.needsKeyframe,
        'missing first frame of epoch requests keyframe');
}

// Neither an old-GOP datagram nor a new-GOP P-frame racing ahead of TCP IDR may reach the decoder.
{
  const r = new u.UdpVideoReassembler();
  const old = u.packetize(hexToBytes('01'), 1, 100, false)[0];
  const early = u.packetize(hexToBytes('02'), 2, 101, false)[0];
  r.prepareEpoch(101);
  check(r.ingest(old).kind === u.ReassemblyKind.Stale, 'old epoch rejected during barrier');
  check(r.ingest(early).kind === u.ReassemblyKind.Incomplete,
        'new epoch held before TCP keyframe');
  const held = r.activatePendingEpoch();
  check(held && held.length === 1 && held[0].frame && bytesToHex(held[0].frame) === '02',
        'held frame released after TCP keyframe');
  check(r.ingest(old).kind === u.ReassemblyKind.Stale, 'old epoch rejected after barrier');
  check(r.ingest(early).kind === u.ReassemblyKind.Stale, 'released frame cannot be replayed');
}

// If any held dependency is lost, none of the later P-frames may be released after the IDR.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(77);
  const partial = u.packetize(hexToBytes('010203'), 1, 77, false, 2);
  const newer = u.packetize(hexToBytes('04'), 2, 77, false)[0];
  r.ingest(partial[0]);
  r.ingest(newer);
  r.ingest(u.packetize(hexToBytes('05'), 3, 77, false)[0]);
  const held = r.activatePendingEpoch();
  check(r.needsKeyframe && held && held.length === 0,
        'loss during keyframe flight invalidates held dependency chain');
}

// Cross-frame reorder: N+1 may complete before N's final fragment without triggering recovery.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(55, 10); r.activatePendingEpoch();
  const current = u.packetize(hexToBytes('010203'), 10, 55, false, 2);
  const next = u.packetize(hexToBytes('04'), 11, 55, false)[0];
  check(r.ingest(current[0]).kind === u.ReassemblyKind.Incomplete, 'reorder current started');
  check(r.ingest(next).kind === u.ReassemblyKind.Incomplete && !r.needsKeyframe,
        'N+1 completion held without false loss');
  const firstOut = r.ingest(current[1]);
  const following = u.packetize(hexToBytes('050607'), 12, 55, false, 2);
  const secondOut = r.ingest(following[0]);
  check(firstOut.kind === u.ReassemblyKind.Frame && bytesToHex(firstOut.frame) === '010203' &&
        secondOut.kind === u.ReassemblyKind.Frame && bytesToHex(secondOut.frame) === '04' &&
        !r.needsKeyframe, 'cross-frame reorder drains in sequence');
}

// A duplicate shard is idempotent only when its bytes match.
{
  const r = new u.UdpVideoReassembler();
  r.prepareEpoch(61); r.activatePendingEpoch();
  const parts = u.packetize(hexToBytes('010203'), 1, 61, false, 2);
  r.ingest(parts[0]);
  const conflicting = new Uint8Array(parts[0]);
  conflicting[conflicting.length - 1] ^= 0xff;
  const out = r.ingest(conflicting);
  check(out.kind === u.ReassemblyKind.Malformed && r.needsKeyframe,
        'conflicting duplicate shard is rejected');
}

// Worker/socket scheduling may expose a UDP packet before the host's epoch-control message is handled.
{
  const r = new u.UdpVideoReassembler();
  const early = u.packetize(hexToBytes('01'), 1, 88, false)[0];
  check(r.ingest(early).kind === u.ReassemblyKind.Stale, 'pre-control UDP is not delivered');
  r.prepareEpoch(88);
  check(!r.needsKeyframe && !r.shouldRequestKeyframe(), 'pre-control packet is retained without false loss');
  const held = r.activatePendingEpoch();
  check(held && held.length === 1 && held[0].frame && bytesToHex(held[0].frame) === '01' && !r.shouldRequestKeyframe(),
        'pre-control packet is released after TCP IDR');
}

console.log(`UDP(private) ArkTS conformance: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
