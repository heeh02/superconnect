#!/usr/bin/env node
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const sourceDir = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'session');
const temp = mkdtempSync(join(tmpdir(), 'sc-core-session-arkts-'));
const contractSource = readFileSync(join(sourceDir, 'CoreSessionContract.ets'), 'utf8');
writeFileSync(join(temp, 'CoreSessionContract.ts'), contractSource);
writeFileSync(join(temp, 'HarmonyUtil.ts'), `
import { TextEncoder, TextDecoder } from 'node:util';
class Encoder { value = new TextEncoder(); encodeInto(value) { return this.value.encode(value); } }
class Decoder { value = new TextDecoder(); decodeToString(bytes) { return this.value.decode(bytes); } }
export default { TextEncoder: Encoder, TextDecoder: { create: () => new Decoder() } };
`);
writeFileSync(join(temp, 'FakeSessionNapi.ts'), `
export interface CoreSessionHandle { readonly marker: never; }
export let observedConfig = new Uint8Array();
export let observedEvent = new Uint8Array();
export let freed = 0;
const effect = () => {
  const raw = new Uint8Array(280); const view = new DataView(raw.buffer);
  view.setUint32(0, 280, true); view.setUint32(4, 1, true); view.setUint32(8, 23, true);
  return raw;
};
const snapshot = () => {
  const raw = new Uint8Array(208); const view = new DataView(raw.buffer);
  view.setUint32(0, 208, true); view.setUint32(4, 1, true); view.setUint32(8, 7, true);
  view.setUint32(32, 9, true); view.setUint32(56, 1, true); return raw;
};
export default {
  coreSessionAbiVersion: () => 1,
  coreSessionNew: (config) => { observedConfig = config.slice(); return {}; },
  coreSessionApply: (_handle, event) => { observedEvent = event.slice(); return effect(); },
  coreSessionSnapshot: () => snapshot(),
  coreSessionFree: () => { freed += 1; },
};
`);
writeFileSync(join(temp, 'MissingSessionNapi.ts'), `
export interface CoreSessionHandle { readonly marker: never; }
export default {};
`);

const runtimeSource = readFileSync(join(sourceDir, 'CoreSessionRuntime.ets'), 'utf8')
  .replaceAll("from '@ohos.util'", "from './HarmonyUtil.ts'")
  .replaceAll("from 'libsuperconnect.so'", "from './FakeSessionNapi.ts'")
  .replaceAll("from './CoreSessionContract'", "from './CoreSessionContract.ts'");
writeFileSync(join(temp, 'CoreSessionRuntime.ts'), runtimeSource);
writeFileSync(join(temp, 'MissingCoreSessionRuntime.ts'), runtimeSource
  .replaceAll("from './FakeSessionNapi.ts'", "from './MissingSessionNapi.ts'"));

const contract = await import(join(temp, 'CoreSessionContract.ts'));
const runtimeModule = await import(join(temp, 'CoreSessionRuntime.ts'));
const fake = await import(join(temp, 'FakeSessionNapi.ts'));
const runtime = new runtimeModule.CoreSessionRuntime({
  generation: 7, firstOperationId: 2, localEnrollmentKey: 1,
  side: contract.CoreSessionSide.Responder,
  mediaRole: contract.CoreSessionMediaRole.Receiver,
  origin: contract.CoreSessionOrigin.MutualAuthenticationRequired,
  localIdentity: 'tablet-id',
});
if (!runtime.isAvailable()) throw new Error('valid fake NAPI did not create the reducer');
const configView = new DataView(fake.observedConfig.buffer);
if (fake.observedConfig.length !== 192 || configView.getUint32(0, true) !== 192 ||
    configView.getUint32(8, true) !== 7 || configView.getUint32(32, true) !== 2 ||
    configView.getUint32(36, true) !== 2 || configView.getUint32(40, true) !== 2 ||
    configView.getUint32(48, true) !== 9) {
  throw new Error('session configuration ABI bytes changed');
}
const effects = runtime.apply({
  kind: contract.CoreSessionEventKind.PeerHello, generation: 7, authVersion: 1,
  peerEnrollmentKey: 9, peerIdentity: 'mac-id',
});
const eventView = new DataView(fake.observedEvent.buffer);
if (fake.observedEvent.length !== 280 || eventView.getUint32(8, true) !== 4 ||
    eventView.getUint32(16, true) !== (1 | (1 << 12) | (1 << 13) | (1 << 14)) ||
    eventView.getUint32(24, true) !== 7 || eventView.getUint32(120, true) !== 9 ||
    eventView.getUint16(128, true) !== 1 || eventView.getUint32(136, true) !== 6 ||
    effects.length !== 1 || effects[0].kind !== contract.CoreSessionEffectKind.NotifyReady) {
  throw new Error('session event/effect ABI codec changed');
}
const state = runtime.snapshot();
if (state.phase !== contract.CoreSessionPhase.Ready || state.generation !== 7 ||
    !state.invariantsHold) throw new Error('session snapshot ABI codec changed');
runtime.dispose(); runtime.dispose();
if (fake.freed !== 1) throw new Error('session handle was not freed exactly once');

const missingModule = await import(join(temp, 'MissingCoreSessionRuntime.ts'));
const missing = new missingModule.CoreSessionRuntime({
  generation: 8, firstOperationId: 2, localEnrollmentKey: 1,
  side: contract.CoreSessionSide.Responder, mediaRole: contract.CoreSessionMediaRole.Receiver,
  origin: contract.CoreSessionOrigin.TrustedLocal, localIdentity: 'tablet-id',
});
if (missing.isAvailable()) throw new Error('missing NAPI did not fail closed');
let failed = false;
try { missing.apply({ kind: contract.CoreSessionEventKind.Start }); } catch { failed = true; }
if (!failed) throw new Error('missing NAPI fabricated session progress');

const accepts = contract.acceptsReceiverCapabilities;
if (!accepts(1, undefined, undefined) || !accepts(2, 'host', ['host']) ||
    !accepts(2, 'source', ['source', 'receiver']) || accepts(2, 'receiver', ['receiver']) ||
    accepts(2, 'host', ['receiver']) || accepts(2, undefined, undefined)) {
  throw new Error('receiver role/capability boundary changed');
}
console.log('Harmony active ScSession runtime: ABI codec, fail-closed and role boundary passed');
