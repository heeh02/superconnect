#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'session');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-control-envelope-'));

const fakeNative = `
export const calls = { caps: [], text: [], errors: [], fatalErrors: [], udp: [], anchors: [] };
export let envelope = null;
export function setEnvelope(value) { envelope = value; }
const native = {
  coreControlEnvelopeDecode: () => envelope === null ? null : envelope.slice(),
  coreControlCapsUpdateEncode: (value) => { calls.caps.push(value.slice()); return new Uint8Array([13]); },
  coreControlTextEncode: (value) => { calls.text.push(value.slice()); return new Uint8Array([22]); },
  coreControlErrorEncode: (value) => { calls.errors.push(value); return new Uint8Array([21]); },
  coreControlSessionFatalErrorEncode: (value) => {
    calls.fatalErrors.push(value); return new Uint8Array([21]);
  },
  coreControlUdpAuxEncode: (kind, token) => { calls.udp.push([kind, token]); return new Uint8Array([23]); },
  coreControlAuxAnchorAcceptedEncode: (hi, lo, frame) => {
    calls.anchors.push([hi, lo, frame]); return new Uint8Array([17]);
  },
};
export default native;
`;

function record(kind, presence, values = {}) {
  const raw = new Uint8Array(64);
  const view = new DataView(raw.buffer);
  view.setUint32(0, 64, true); view.setUint32(4, 1, true);
  view.setUint32(8, kind, true); view.setUint32(12, presence, true);
  for (const [offset, pair] of [[16, values.generation], [24, values.operation],
    [32, values.value0], [40, values.value1]]) {
    if (pair !== undefined) {
      view.setUint32(offset, pair[1], true); view.setUint32(offset + 4, pair[0], true);
    }
  }
  view.setUint32(48, values.detail ?? 0, true);
  return raw;
}

try {
  writeFileSync(join(work, 'FakeNative.ts'), fakeNative);
  writeFileSync(join(work, 'ControlEnvelopeKinds.generated.ts'), readFileSync(
    join(source, 'ControlEnvelopeKinds.generated.ets'), 'utf8'));
  let runtime = readFileSync(join(source, 'ControlEnvelopeRuntime.ets'), 'utf8');
  runtime = runtime.replace(
    "import util from '@ohos.util';",
    `const util = { TextEncoder: class {
      encodeInto(value) { return new globalThis.TextEncoder().encode(value); }
    } };`,
  );
  runtime = runtime.replaceAll("from 'libsuperconnect.so'", "from './FakeNative.ts'");
  runtime = runtime.replaceAll("'./ControlEnvelopeKinds.generated'",
    "'./ControlEnvelopeKinds.generated.ts'");
  writeFileSync(join(work, 'ControlEnvelopeRuntime.ts'), runtime);
  const fake = await import(join(work, 'FakeNative.ts'));
  const kinds = await import(join(work, 'ControlEnvelopeKinds.generated.ts'));
  const api = await import(join(work, 'ControlEnvelopeRuntime.ts'));

  fake.setEnvelope(record(kinds.ControlEnvelopeKind.RecoveryAnchor,
    kinds.ControlEnvelopeField.Generation | kinds.ControlEnvelopeField.Operation |
    kinds.ControlEnvelopeField.Value0, {
      generation: [0xffffffff, 0xffffffff], operation: [0xfedcba98, 0x76543210],
      value0: [0, 7],
    }));
  const decoded = api.decodeControlEnvelope(new Uint8Array([1]));
  assert.equal(decoded.kind, kinds.ControlEnvelopeKind.RecoveryAnchor);
  assert.deepEqual([decoded.generationHi, decoded.generationLo], [0xffffffff, 0xffffffff]);
  assert.deepEqual([decoded.operationHi, decoded.operationLo], [0xfedcba98, 0x76543210]);
  assert.equal(api.hasControlField(decoded, kinds.ControlEnvelopeField.Operation), true);

  fake.setEnvelope(record(99, 0));
  assert.equal(api.decodeControlEnvelope(new Uint8Array()), null);
  fake.setEnvelope(record(kinds.ControlEnvelopeKind.Bye, 0, { generation: [0, 1] }));
  assert.equal(api.decodeControlEnvelope(new Uint8Array()), null);
  fake.setEnvelope(record(kinds.ControlEnvelopeKind.Error, kinds.ControlEnvelopeField.Detail,
    { detail: kinds.ControlEnvelopeErrorReason.AuthFailed }));
  assert.equal(api.decodeControlEnvelope(new Uint8Array()).detail,
    kinds.ControlEnvelopeErrorReason.AuthFailed);

  assert.deepEqual(Array.from(api.encodeControlCapsUpdate({
    codecs: 3, screenWidth: 1920, screenHeight: 1080, scale: 2, refreshRate: 120,
    pen: true,
  })), [13]);
  const caps = new DataView(fake.calls.caps[0].buffer);
  assert.deepEqual([caps.getUint32(0, true), caps.getUint32(12, true),
    caps.getUint32(20, true), caps.getUint32(24, true)], [64, 3, 1920, 1080]);
  assert.deepEqual(Array.from(api.encodeControlText('你好')), [22]);
  assert.equal(new TextDecoder().decode(fake.calls.text[0]), '你好');
  assert.deepEqual(Array.from(api.encodeControlError(
    kinds.ControlEnvelopeErrorReason.AuthRequired)), [21]);
  assert.deepEqual(fake.calls.errors, [kinds.ControlEnvelopeErrorReason.AuthRequired]);
  assert.deepEqual(Array.from(api.encodeSessionFatalError(4)), [21]);
  assert.deepEqual(fake.calls.fatalErrors, [4]);
  assert.deepEqual(Array.from(api.encodeControlUdpAux(kinds.ControlEnvelopeKind.UdpProbeAck, 7)), [23]);
  assert.deepEqual(fake.calls.udp, [[kinds.ControlEnvelopeKind.UdpProbeAck, 7]]);
  assert.deepEqual(Array.from(api.encodeControlAuxAnchorAccepted(1, 2, 3)), [17]);
  assert.deepEqual(fake.calls.anchors, [[1, 2, 3]]);
  process.stdout.write('ControlEnvelopeRuntime fixture: 21 passed, 0 failed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
