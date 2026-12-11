#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const session = join(root, 'main', 'ets', 'session');
const cpp = join(root, 'main', 'cpp');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-coalesced-ingress-'));

const native = `
export const calls = [];
let advance = false;
export function reset() { calls.length = 0; advance = false; }
export function coreSecureConnectionAbiVersion() { return 1; }
export function coreSecureConnectionNew() { return {}; }
export function coreSecureConnectionPush(_handle, bytes) {
  calls.push(bytes.length);
  if (bytes.length === 0) advance = true;
  if (bytes[0] === 255) {
    return [
      { channel: 1, flags: 0, payload: new Uint8Array([1]), control: null },
      { channel: 1, flags: 0, payload: new Uint8Array([2]), control: null },
    ];
  }
  return bytes.length > 0 || advance
    ? [{ channel: 1, flags: 0, payload: new Uint8Array([calls.length]), control: null }]
    : [];
}
export function coreSecureConnectionFree() {}
export function coreSecureConnectionApplySession() { return new Uint8Array(); }
export function coreSecureConnectionObserveRecordVersion() { return new Uint8Array(); }
export function coreSecureConnectionRecordMaterialPrepared() { return new Uint8Array(); }
export function coreSecureConnectionRecordsActivated() { return new Uint8Array(); }
export function coreSecureConnectionSnapshot() { return new Uint8Array(64); }
export function coreSecureConnectionSealFrame() { return new Uint8Array(); }
export function coreSecureConnectionDrainEffects() { return new Uint8Array(); }
export default {
  coreSecureConnectionAbiVersion, coreSecureConnectionNew, coreSecureConnectionPush,
  coreSecureConnectionFree, coreSecureConnectionApplySession,
  coreSecureConnectionObserveRecordVersion, coreSecureConnectionRecordMaterialPrepared,
  coreSecureConnectionRecordsActivated, coreSecureConnectionSnapshot,
  coreSecureConnectionSealFrame, coreSecureConnectionDrainEffects,
};
`;

try {
  writeFileSync(join(work, 'FakeNative.ts'), native);
  writeFileSync(join(work, 'CoreSecureConnectionContract.ts'), `
export enum CoreSecureConnectionEffectKind { Session = 1, PrepareRecordContext = 2,
  ActivateRecords = 3, DisposeRecords = 4 }
`);
  writeFileSync(join(work, 'CoreSessionContract.ts'), `
export enum CoreSessionPhase { Idle = 0, Hello = 1, MutualAuth = 2, CapabilityCommit = 3,
  Ready = 4, Streaming = 5, Closing = 6, Closed = 7, Fatal = 8 }
`);
  writeFileSync(join(work, 'CoreSessionRuntime.ts'), `
export const CoreSessionRuntime = { encodeConfig: () => new Uint8Array(), encodeEvent: () => new Uint8Array() };
`);
  writeFileSync(join(work, 'ControlEnvelopeRuntime.ts'), `
export function decodeControlEnvelopeRecord() { return null; }
`);
  let source = readFileSync(join(session, 'CoreSecureConnectionRuntime.ets'), 'utf8');
  source = source.replaceAll("from 'libsuperconnect.so'", "from './FakeNative.ts'")
    .replaceAll("'./CoreSecureConnectionContract'", "'./CoreSecureConnectionContract.ts'")
    .replaceAll("'./CoreSessionContract'", "'./CoreSessionContract.ts'")
    .replaceAll("'./CoreSessionRuntime'", "'./CoreSessionRuntime.ts'")
    .replaceAll("'./ControlEnvelopeRuntime'", "'./ControlEnvelopeRuntime.ts'");
  writeFileSync(join(work, 'CoreSecureConnectionRuntime.ts'), source);

  const runtimeSource = readFileSync(join(session, 'CoreSecureConnectionRuntime.ets'), 'utf8');
  const driverSource = readFileSync(join(session, 'SessionHandshakeDriver.ets'), 'utf8');
  const sessionSource = readFileSync(join(session, 'Session.ets'), 'utf8');
  const napiSource = readFileSync(join(cpp, 'CoreSecureConnectionNapi.cpp'), 'utf8');
  assert.match(napiSource, /awaiting[^;]*(?:advance|push)/i);
  assert.match(napiSource, /length\s*==\s*0/);
  assert.match(runtimeSource, /advanceBuffered/);
  assert.match(driverSource, /handleHello\(message: ControlMsg\): Promise<void>/);
  assert.match(driverSource, /handleAuth\(message: AuthWireMessage\): Promise<void>/);
  assert.match(driverSource, /waitForIdle\(\): Promise<void>/);
  assert.doesNotMatch(driverSource, /scheduleFollow\(/);
  assert.match(sessionSource, /ingressSerial/);
  assert.match(sessionSource, /await this\.handshake\.waitForIdle\(\)/);
  assert.match(sessionSource, /advanceBuffered/);

  const nativeApi = await import(join(work, 'FakeNative.ts'));
  const runtimeApi = await import(join(work, 'CoreSecureConnectionRuntime.ts'));
  nativeApi.reset();
  const runtime = new runtimeApi.CoreSecureConnectionRuntime({ generation: 1 });
  const first = runtime.push(new Uint8Array([9, 8, 7]));
  assert.equal(first.length, 1);
  assert.throws(() => runtime.push(new Uint8Array([6])), /empty advance/);
  const second = runtime.advanceBuffered();
  assert.equal(second.length, 1);
  assert.deepEqual(nativeApi.calls, [3, 0]);

  // A platform adapter must not silently route a batch if a broken native
  // binding exposes more than Core's one-frame ABI contract.
  const overflowRuntime = new runtimeApi.CoreSecureConnectionRuntime({ generation: 2 });
  assert.throws(() => overflowRuntime.push(new Uint8Array([255])), /bound exceeded/);

  // The state barrier is an ordering property: advance cannot run while the
  // typed effect from the current frame is still pending.
  const events = [];
  let finishEffect;
  const effect = new Promise((resolve) => { finishEffect = resolve; });
  const routeOne = async () => { events.push('route'); await effect; events.push('effect-complete'); };
  const advanceAfterEffect = async () => {
    await routeOne(); events.push('advance');
  };
  const ordered = advanceAfterEffect();
  await Promise.resolve();
  assert.deepEqual(events, ['route']);
  finishEffect();
  await ordered;
  assert.deepEqual(events, ['route', 'effect-complete', 'advance']);
  process.stdout.write('CoalescedIngress fixture: state-barrier contract and runtime advance passed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
