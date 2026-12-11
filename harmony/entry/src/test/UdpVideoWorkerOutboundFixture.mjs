#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const sourcePath = join(here, '..', 'standard', 'ets', 'workers', 'UdpVideoWorker.ets');
const source = readFileSync(sourcePath, 'utf8');
const work = mkdtempSync(join(tmpdir(), 'sc-udp-worker-outbound-'));

const workerStub = `
export interface MessageEvents { data: Object; }
export interface ThreadWorkerGlobalScope {
  onmessage: ((event: MessageEvents) => void) | null;
  onmessageerror: ((event: MessageEvents) => void) | null;
  postMessage(message: Object, transfer?: ArrayBuffer[]): void;
}
export const MessageEvents = {};
export const ThreadWorkerGlobalScope = {};
export const workerPort: ThreadWorkerGlobalScope = {
  onmessage: null,
  onmessageerror: null,
  postMessage(message: Object, transfer?: ArrayBuffer[]): void {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    const kind: string = (message as any).kind;
    const count: number = (state.counts[kind] ?? 0) + 1;
    state.counts[kind] = count;
    state.attempts.push(kind);
    if ((state.throwAt[kind] ?? []).indexOf(count) >= 0) throw new Error('post ' + kind);
    const copied: Object = transfer === undefined
      ? structuredClone(message) : structuredClone(message, { transfer: transfer });
    state.messages.push(copied);
  },
};
export default { workerPort };
`;

const socketStub = `
class FakeSocket {
  handlers: Map<string, (value: Object) => void> = new Map();
  async bind(_address: Object): Promise<void> {}
  async setExtraOptions(_options: Object): Promise<void> {}
  on(name: string, callback: (value: Object) => void): void { this.handlers.set(name, callback); }
  off(name: string): void {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    state.offCalls += 1; this.handlers.delete(name);
  }
  close(): void {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    state.closeCalls += 1;
  }
}
const api = {
  constructUDPSocketInstance(): FakeSocket {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    const value = new FakeSocket(); state.socket = value; return value;
  },
};
export default api;
`;

const packetStub = `
export enum ReassemblyKind { None = 0, Frame = 1 }
export interface ReassemblyResult { kind: ReassemblyKind; frame: Uint8Array | null; isKeyframe: boolean; }
export const ReassemblyResult = {};
export class UdpVideoReassembler {
  available: boolean = true;
  needsKeyframe: boolean = false;
  constructor() {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    state.instance = this;
  }
  ingest(_bytes: Uint8Array): ReassemblyResult {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    state.ingestCalls += 1;
    return state.ingest.shift() ?? { kind: ReassemblyKind.None, frame: null, isKeyframe: false };
  }
  drainReadyFrames(): ReassemblyResult[] { return []; }
  shouldRequestKeyframe(): boolean {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    return state.shouldRequest;
  }
  activatePendingEpoch(): ReassemblyResult[] | null {
    const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
    const held = state.held; state.held = null; return held;
  }
  reset(): void {}
  close(): void {}
  prepareEpoch(_epoch: number, _first: number): void {}
}
`;

const videoMetaStub = `
export function parseUdpProbe(_bytes: Uint8Array): number | null {
  const state = (globalThis as Object as { __udpScenario: Object }).__udpScenario as Object as any;
  return state.probeToken;
}
`;

const hilogStub = `
const api = { info(..._values: Object[]): void {}, error(..._values: Object[]): void {} };
export default api;
`;

function newScenario() {
  return {
    attempts: [], messages: [], counts: {}, throwAt: {}, socket: null, instance: null,
    closeCalls: 0, offCalls: 0, ingestCalls: 0, ingest: [], held: null,
    shouldRequest: false, probeToken: null,
  };
}

async function drain() {
  for (let index = 0; index < 8; index++) await Promise.resolve();
}

async function loadScenario(name, state) {
  const directory = join(work, name);
  mkdirSync(directory);
  writeFileSync(join(directory, 'Worker.ts'), workerStub);
  writeFileSync(join(directory, 'Socket.ts'), socketStub);
  writeFileSync(join(directory, 'UdpVideoPacket.ts'), packetStub);
  writeFileSync(join(directory, 'VideoFrameMeta.ts'), videoMetaStub);
  writeFileSync(join(directory, 'Hilog.ts'), hilogStub);
  const rewritten = source
    .replaceAll("'@ohos.worker'", "'./Worker.ts'")
    .replaceAll("'@ohos.net.socket'", "'./Socket.ts'")
    .replaceAll("'@ohos.hilog'", "'./Hilog.ts'")
    .replaceAll("'../protocol/UdpVideoPacket'", "'./UdpVideoPacket.ts'")
    .replaceAll("'entry/ets/protocol/VideoFrameMeta'", "'./VideoFrameMeta.ts'");
  writeFileSync(join(directory, 'UdpVideoWorker.ts'), rewritten);
  globalThis.__udpScenario = state;
  const workerApi = await import(join(directory, 'Worker.ts'));
  await import(join(directory, 'UdpVideoWorker.ts'));
  workerApi.workerPort.onmessage({ data: {
    kind: 'start', bindAddress: '127.0.0.1', preferredPort: 8890,
  } });
  await drain();
  assert.equal(state.messages.filter((value) => value.kind === 'bound').length, 1);
  workerApi.workerPort.onmessage({ data: { kind: 'expectedSource', addr: '10.0.0.2' } });
  return workerApi.workerPort;
}

function frame(bytes, keyframe = false) {
  return { kind: 1, frame: bytes, isKeyframe: keyframe };
}

function datagram(state) {
  const callback = state.socket.handlers.get('message');
  assert.equal(typeof callback, 'function');
  callback({ remoteInfo: { address: '10.0.0.2' }, message: new Uint8Array([1]).buffer });
}

function zero(bytes) { return bytes.every((value) => value === 0); }

try {
  assert.equal((source.match(/workerPort\.postMessage/g) ?? []).length, 2);
  assert.match(source, /function postOutbound\(/);
  assert.match(source, /postOutbound\(signal, null, null, true\)/);

  const success = newScenario();
  const successPort = await loadScenario('success', success);
  const successFrame = new Uint8Array([1, 2, 3]);
  success.ingest.push(frame(successFrame));
  datagram(success);
  assert.equal(successFrame.byteLength, 0);
  const delivered = success.messages.find((value) => value.kind === 'frame');
  assert.deepEqual(Array.from(new Uint8Array(delivered.payload)), [1, 2, 3]);
  assert.equal(success.closeCalls, 0);
  assert.deepEqual(success.attempts, ['bound', 'frame']);
  successPort.onmessage({ data: { kind: 'stop' } });

  const frameFailure = newScenario();
  await loadScenario('frame-failure', frameFailure);
  frameFailure.throwAt.frame = [1];
  frameFailure.shouldRequest = true;
  frameFailure.instance.needsKeyframe = true;
  const failedFrame = new Uint8Array([4, 5, 6]);
  frameFailure.ingest.push(frame(failedFrame, true));
  const duplicateDatagram = frameFailure.socket.handlers.get('message');
  const duplicateError = frameFailure.socket.handlers.get('error');
  datagram(frameFailure);
  assert.equal(zero(failedFrame), true);
  assert.deepEqual(frameFailure.attempts, ['bound', 'frame', 'runtimeFailure']);
  assert.equal(frameFailure.closeCalls, 1);
  assert.equal(frameFailure.offCalls, 2);
  duplicateError(new Error('late socket error'));
  duplicateDatagram({ remoteInfo: { address: '10.0.0.2' }, message: new ArrayBuffer(1) });
  assert.deepEqual(frameFailure.attempts, ['bound', 'frame', 'runtimeFailure']);
  assert.equal(frameFailure.ingestCalls, 1);

  const signalFailure = newScenario();
  await loadScenario('signal-failure', signalFailure);
  signalFailure.throwAt.needKeyframe = [1];
  signalFailure.shouldRequest = true;
  signalFailure.instance.needsKeyframe = true;
  signalFailure.ingest.push({ kind: 0, frame: null, isKeyframe: false });
  datagram(signalFailure);
  assert.deepEqual(signalFailure.attempts, ['bound', 'needKeyframe', 'runtimeFailure']);
  assert.equal(signalFailure.closeCalls, 1);

  const terminalFailure = newScenario();
  await loadScenario('terminal-failure', terminalFailure);
  terminalFailure.throwAt.frame = [1];
  terminalFailure.throwAt.runtimeFailure = [1];
  const terminalFrame = new Uint8Array([7, 8]);
  terminalFailure.ingest.push(frame(terminalFrame));
  assert.doesNotThrow(() => datagram(terminalFailure));
  assert.equal(zero(terminalFrame), true);
  assert.deepEqual(terminalFailure.attempts, ['bound', 'frame', 'runtimeFailure']);
  assert.equal(terminalFailure.closeCalls, 1);

  const heldFailure = newScenario();
  const heldPort = await loadScenario('held-failure', heldFailure);
  heldFailure.throwAt.frame = [2];
  heldFailure.shouldRequest = true;
  const first = new Uint8Array([9]);
  const second = new Uint8Array([10]);
  const third = new Uint8Array([11]);
  heldFailure.held = [frame(first), frame(second), frame(third)];
  heldPort.onmessage({ data: { kind: 'keyframeReceived' } });
  assert.equal(first.byteLength, 0);
  assert.equal(zero(second), true);
  assert.equal(zero(third), true);
  assert.deepEqual(heldFailure.attempts, ['bound', 'frame', 'frame', 'runtimeFailure']);
  assert.equal(heldFailure.counts.needKeyframe ?? 0, 0);
  heldPort.onmessage({ data: { kind: 'keyframeReceived' } });
  assert.deepEqual(heldFailure.attempts, ['bound', 'frame', 'frame', 'runtimeFailure']);

  process.stdout.write('UdpVideoWorker outbound fixture: success/failure/terminal/held passed\n');
} finally {
  delete globalThis.__udpScenario;
  rmSync(work, { recursive: true, force: true });
}
