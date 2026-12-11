#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const root = new URL('../..', import.meta.url).pathname;
const sourceDir = join(root, 'harmony', 'entry', 'src', 'main', 'ets', 'services', 'connection');
const temp = mkdtempSync(join(tmpdir(), 'sc-core-listener-arkts-'));

try {
  for (const name of ['ListenerLifecycleContract', 'ListenerLifecycleRecordCodec']) {
    writeFileSync(join(temp, `${name}.ts`), readFileSync(join(sourceDir, `${name}.ets`), 'utf8'));
  }
  writeFileSync(join(temp, 'FakeListenerNapi.ts'), `
export interface CoreListenerHandle { readonly marker: never; }
export let observedConfig = new Uint8Array();
export let observedEvent = new Uint8Array();
export let freed = 0;
const u64 = (view, offset, value) => {
  const high = Math.floor(value / 4294967296);
  view.setUint32(offset, value - high * 4294967296, true);
  view.setUint32(offset + 4, high, true);
};
const effect = (kind, route, fields = {}) => {
  const raw = new Uint8Array(64); const view = new DataView(raw.buffer);
  view.setUint32(0, 64, true); view.setUint32(4, 1, true);
  view.setUint32(8, kind, true); view.setUint32(12, route, true);
  view.setUint32(16, fields.status ?? 0, true);
  view.setUint32(20, fields.backoffStep ?? 0, true);
  u64(view, 24, fields.endpointGeneration ?? 0);
  u64(view, 32, fields.attemptId ?? 0); u64(view, 40, fields.timerToken ?? 0);
  u64(view, 48, fields.delayMs ?? 0); return raw;
};
const batch = (...values) => {
  const raw = new Uint8Array(values.length * 64);
  values.forEach((value, index) => raw.set(value, index * 64)); return raw;
};
const snapshot = () => {
  const raw = new Uint8Array(96); const view = new DataView(raw.buffer);
  view.setUint32(0, 96, true); view.setUint32(4, 1, true);
  view.setUint32(8, 1, true); view.setUint32(12, 1, true);
  u64(view, 16, 77); u64(view, 24, 77);
  view.setUint32(32, 3, true); view.setUint32(36, 2, true);
  u64(view, 40, 9); u64(view, 48, 10); u64(view, 80, 11); return raw;
};
export default {
  coreListenerAbiVersion: () => 1,
  coreListenerNew: (config) => { observedConfig = config.slice(); return {}; },
  coreListenerApply: (_handle, event) => {
    observedEvent = event.slice(); const view = new DataView(event.buffer, event.byteOffset);
    if (view.getUint32(8, true) === 1) return batch(
      effect(1, 1, { attemptId: 9 }),
      effect(5, 1, { status: 3, attemptId: 9 }),
    );
    if (view.getUint32(8, true) === 4) return batch(
      effect(1, 2, { endpointGeneration: 77, attemptId: 10 }),
    );
    return new Uint8Array();
  },
  coreListenerSnapshot: () => snapshot(),
  coreListenerFree: () => { freed += 1; },
};
`);
  writeFileSync(join(temp, 'MissingListenerNapi.ts'), `
export interface CoreListenerHandle { readonly marker: never; }
export default {};
`);
  const runtimeSource = readFileSync(join(sourceDir, 'CoreListenerLifecycleRuntime.ets'), 'utf8')
    .replaceAll("from 'libsuperconnect.so'", "from './FakeListenerNapi.ts'")
    .replaceAll("from './ListenerLifecycleContract'", "from './ListenerLifecycleContract.ts'")
    .replaceAll("from './ListenerLifecycleRecordCodec'", "from './ListenerLifecycleRecordCodec.ts'");
  writeFileSync(join(temp, 'CoreListenerLifecycleRuntime.ts'), runtimeSource);
  writeFileSync(join(temp, 'MissingCoreListenerLifecycleRuntime.ts'), runtimeSource
    .replaceAll("from './FakeListenerNapi.ts'", "from './MissingListenerNapi.ts'"));

  const contract = await import(join(temp, 'ListenerLifecycleContract.ts'));
  const runtimeModule = await import(join(temp, 'CoreListenerLifecycleRuntime.ts'));
  const fake = await import(join(temp, 'FakeListenerNapi.ts'));
  const runtime = new runtimeModule.CoreListenerLifecycleRuntime();
  assert.equal(runtime.isAvailable(), true);
  const config = new DataView(fake.observedConfig.buffer);
  assert.equal(fake.observedConfig.length, 96);
  assert.equal(config.getUint32(8, true), 1);
  assert.deepEqual([24, 32, 40, 48].map((offset) => config.getUint32(offset, true)),
    [1000, 2000, 5000, 10000]);

  const started = runtime.apply({ kind: contract.ListenerEventKind.AppStarted });
  assert.equal(new DataView(fake.observedEvent.buffer).getUint32(8, true), 1);
  assert.equal(started[0].kind, contract.ListenerEffectKind.StartListener);
  assert.equal(started[0].route, contract.ListenerRoute.Wired);
  assert.equal(started[1].status, contract.ListenerStatus.Binding);

  const changed = runtime.apply({
    kind: contract.ListenerEventKind.WirelessEndpointChanged,
    route: contract.ListenerRoute.Wireless,
    endpointGeneration: 77,
  });
  const changedView = new DataView(fake.observedEvent.buffer);
  assert.equal(changedView.getUint32(8, true), 4);
  assert.equal(changedView.getUint32(12, true), 2);
  assert.equal(changedView.getUint32(16, true), 77);
  assert.equal(changed[0].endpointGeneration, 77);
  assert.equal(runtime.snapshot().wirelessEndpointGeneration, 77);
  runtime.dispose(); runtime.dispose();
  assert.equal(fake.freed, 1);

  const missingModule = await import(join(temp, 'MissingCoreListenerLifecycleRuntime.ts'));
  const missing = new missingModule.CoreListenerLifecycleRuntime();
  assert.equal(missing.isAvailable(), false);
  assert.throws(() => missing.apply({ kind: contract.ListenerEventKind.AppStarted }), /unavailable/);
  console.log('Harmony active listener runtime: ABI codec and missing-NAPI fail-closed passed');
} finally {
  rmSync(temp, { recursive: true, force: true });
}
