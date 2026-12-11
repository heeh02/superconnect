#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'input');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-input-ownership-'));

const u64 = (view, offset, value) => {
  const high = Math.floor(value / 4294967296);
  view.setUint32(offset, value - high * 4294967296, true);
  view.setUint32(offset + 4, high, true);
};
const effect = (type, value, generation, sequence = 0, driver = 0, reset = 0) => {
  const raw = new Uint8Array(56); const view = new DataView(raw.buffer);
  view.setUint32(0, 56, true); view.setUint32(4, 1, true);
  view.setUint32(8, type, true); view.setUint32(12, value, true);
  u64(view, 16, generation); u64(view, 24, sequence);
  u64(view, 32, driver); u64(view, 40, reset); return raw;
};
const batch = (...values) => {
  const raw = new Uint8Array(values.length * 56);
  values.forEach((value, index) => raw.set(value, index * 56)); return raw;
};

try {
  for (const name of ['CoreInputOwnershipContract', 'CoreInputOwnershipRuntime']) {
    let text = readFileSync(join(source, `${name}.ets`), 'utf8');
    text = text.replaceAll("from 'libsuperconnect.so'", "from './FakeInputOwnershipNapi.ts'")
      .replaceAll("from './CoreInputOwnershipContract'", "from './CoreInputOwnershipContract.ts'");
    writeFileSync(join(work, `${name}.ts`), text);
  }
  writeFileSync(join(work, 'FakeInputOwnershipNapi.ts'), `
export interface CoreInputOwnershipHandle { readonly marker: never; }
export let observedConfig = new Uint8Array();
export let observedEvents = [];
export let freed = 0;
const u64 = ${u64.toString()};
const effect = ${effect.toString()};
const batch = ${batch.toString()};
export default {
  coreInputOwnershipAbiVersion: () => 1,
  coreInputOwnershipNew: (config) => { observedConfig = config.slice(); return {}; },
  coreInputOwnershipApply: (_handle, event) => {
    observedEvents.push(event.slice()); const view = new DataView(event.buffer, event.byteOffset);
    const kind = view.getUint32(8, true); const generation = view.getUint32(16, true);
    if (kind === 1) return batch(effect(1, 0, generation, 0, 10), effect(5, 1, generation));
    if (kind === 2) return batch(effect(5, 2, generation));
    if (kind === 4) return batch(effect(2, view.getUint32(12, true), generation,
      view.getUint32(24, true)));
    if (kind === 5 || kind === 6 || kind === 7) return batch(
      effect(3, 0, generation, 0, 0, 11), effect(4, 0, generation, 0, 10),
      effect(5, 3, generation));
    if (kind === 8) return new Uint8Array();
    if (kind === 9) return batch(effect(5, 0, generation));
    return new Uint8Array();
  },
  coreInputOwnershipSnapshot: () => {
    const raw = new Uint8Array(24); const view = new DataView(raw.buffer);
    view.setUint32(0, 24, true); view.setUint32(4, 1, true); return raw;
  },
  coreInputOwnershipFree: () => { freed += 1; },
};
`);
  const module = await import(join(work, 'CoreInputOwnershipRuntime.ts'));
  const contract = await import(join(work, 'CoreInputOwnershipContract.ts'));
  const fake = await import(join(work, 'FakeInputOwnershipNapi.ts'));
  const runtime = new module.CoreInputOwnershipRuntime();
  assert.equal(runtime.isAvailable(), true);
  assert.equal(fake.observedConfig.length, 24);
  assert.equal(new DataView(fake.observedConfig.buffer).getUint32(0, true), 24);

  const begin = runtime.apply({ kind: contract.CoreInputOwnershipEventKind.Begin, generation: 7 });
  assert.deepEqual(begin.map((value) => value.kind), [
    contract.CoreInputOwnershipEffectKind.InstallDriver,
    contract.CoreInputOwnershipEffectKind.OwnershipChanged,
  ]);
  assert.equal(begin[0].driverOperationId, 10);
  const input = runtime.apply({ kind: contract.CoreInputOwnershipEventKind.Input,
    inputKind: contract.CoreInputKind.Pointer, generation: 7, sequence: 1 });
  assert.equal(input[0].kind, contract.CoreInputOwnershipEffectKind.ForwardInput);
  assert.equal(input[0].sequence, 1);
  const stale = runtime.apply({ kind: contract.CoreInputOwnershipEventKind.DriverReady,
    generation: 6, driverOperationId: 10 });
  assert.equal(stale[0].generation, 6); // the adapter transports the fact; Rust decides acceptance.
  runtime.dispose(); runtime.dispose();
  assert.equal(fake.freed, 1);

  writeFileSync(join(work, 'MissingInputOwnershipNapi.ts'), `export default {};`);
  const missingText = readFileSync(join(work, 'CoreInputOwnershipRuntime.ts'), 'utf8')
    .replaceAll("from './FakeInputOwnershipNapi.ts'", "from './MissingInputOwnershipNapi.ts'");
  writeFileSync(join(work, 'MissingCoreInputOwnershipRuntime.ts'), missingText);
  const missingModule = await import(join(work, 'MissingCoreInputOwnershipRuntime.ts'));
  const missing = new missingModule.CoreInputOwnershipRuntime();
  assert.equal(missing.isAvailable(), false);
  assert.throws(() => missing.apply({ kind: 1, generation: 1 }), /unavailable/);
  console.log('Harmony input ownership runtime: ABI codec and missing-NAPI fail-closed passed');
} finally {
  rmSync(work, { recursive: true, force: true });
}
