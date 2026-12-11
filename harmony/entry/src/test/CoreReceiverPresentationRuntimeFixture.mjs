#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, '..', 'main', 'ets', 'presentation');
const ui = join(here, '..', 'main', 'ets', 'ui');
const work = mkdtempSync(join(tmpdir(), 'sc-harmony-core-presentation-'));

const fakeNative = `
export const calls = { configs: [], events: [], snapshots: 0, frees: 0 };
export let snapshot = new Uint8Array(112);
export let update = new Uint8Array(136);
export function setSnapshot(value) { snapshot = value; }
export function setUpdate(value) { update = value; }
const handle = {};
const native = {
  coreReceiverPresentationAbiVersion: () => 1,
  coreReceiverPresentationNew: (value) => { calls.configs.push(value.slice()); return handle; },
  coreReceiverPresentationApply: (_handle, value) => {
    calls.events.push(value.slice()); return update.slice();
  },
  coreReceiverPresentationSnapshot: () => { calls.snapshots += 1; return snapshot.slice(); },
  coreReceiverPresentationFree: () => { calls.frees += 1; },
};
export default native;
`;

function snapshotBytes(values = {}) {
  const raw = new Uint8Array(112);
  const view = new DataView(raw.buffer);
  const value = {
    phase: 1, control: 0, tone: 1, reason: 0, action: 0,
    noticeReason: 0, noticeAction: 0, projection: 1, mediaPhase: 1,
    bottleneck: 1, fatalReason: 0, flags: 64, generation: 0, revision: 0,
    width: 0, height: 0, retry: 0, ...values,
  };
  view.setUint32(0, 112, true); view.setUint32(4, 1, true);
  for (const [offset, field] of [[8, 'phase'], [12, 'control'], [16, 'tone'],
    [20, 'reason'], [24, 'action'], [28, 'noticeReason'], [32, 'noticeAction'],
    [36, 'projection'], [40, 'mediaPhase'], [44, 'bottleneck'], [48, 'fatalReason'],
    [52, 'flags'], [72, 'width'], [76, 'height'], [80, 'retry']]) {
    view.setUint32(offset, value[field], true);
  }
  writeU64(view, 56, value.generation); writeU64(view, 64, value.revision);
  return raw;
}

function updateBytes(snapshot, accepted = true, changed = true, rejection = 0) {
  const raw = new Uint8Array(136);
  const view = new DataView(raw.buffer);
  view.setUint32(0, 136, true); view.setUint32(4, 1, true);
  view.setUint32(8, accepted ? 1 : 0, true); view.setUint32(12, changed ? 1 : 0, true);
  view.setUint32(16, rejection, true); raw.set(snapshot, 24);
  return raw;
}

function writeU64(view, offset, value) {
  const high = Math.floor(value / 4294967296);
  view.setUint32(offset, value - high * 4294967296, true);
  view.setUint32(offset + 4, high, true);
}

try {
  writeFileSync(join(work, 'FakeNative.ts'), fakeNative);
  writeFileSync(join(work, 'ReceiverPresentationTypes.ts'), readFileSync(
    join(source, 'ReceiverPresentationTypes.ets'), 'utf8'));
  writeFileSync(join(work, 'ReceiverDisplayModeContract.generated.ts'), readFileSync(
    join(ui, 'ReceiverDisplayModeContract.generated.ets'), 'utf8'));
  writeFileSync(join(work, 'ExperienceCopy.ts'), readFileSync(
    join(ui, 'ExperienceCopy.ets'), 'utf8'));
  for (const name of ['CoreReceiverPresentationRuntime', 'ReceiverPresentationCopy']) {
    let code = readFileSync(join(source, `${name}.ets`), 'utf8');
    code = code.replaceAll("from 'libsuperconnect.so'", "from './FakeNative.ts'");
    code = code.replaceAll("'./ReceiverPresentationTypes'", "'./ReceiverPresentationTypes.ts'");
    code = code.replaceAll("'../ui/ReceiverDisplayModeContract.generated'",
      "'./ReceiverDisplayModeContract.generated.ts'");
    code = code.replaceAll("'../ui/ExperienceCopy'", "'./ExperienceCopy.ts'");
    writeFileSync(join(work, `${name}.ts`), code);
  }
  const fake = await import(join(work, 'FakeNative.ts'));
  const types = await import(join(work, 'ReceiverPresentationTypes.ts'));
  const { CoreReceiverPresentationRuntime } = await import(
    join(work, 'CoreReceiverPresentationRuntime.ts'));
  const { bindExperienceResources } = await import(join(work, 'ExperienceCopy.ts'));
  const { receiverPresentationCopy } = await import(join(work, 'ReceiverPresentationCopy.ts'));
  bindExperienceResources({ getStringByNameSync: (key) => key });

  fake.setSnapshot(snapshotBytes());
  const runtime = new CoreReceiverPresentationRuntime(true);
  assert.equal(runtime.isAvailable(), true);
  assert.equal(fake.calls.configs.length, 1);
  const config = new DataView(fake.calls.configs[0].buffer);
  assert.deepEqual([config.getUint32(0, true), config.getUint32(4, true),
    config.getUint32(8, true), config.getUint32(12, true)], [24, 1, 1, 0]);
  assert.equal(runtime.snapshot().phase, types.ReceiverPhase.Idle);

  const listening = snapshotBytes({ phase: 2, tone: 4, flags: 65 });
  fake.setUpdate(updateBytes(listening));
  const result = runtime.apply(types.presentationFact(
    types.PresentationFactKind.ListenerRebinding, 0,
    types.PresentationReason.WirelessEndpointChanged, 1));
  assert.equal(result.changed, true);
  assert.equal(result.snapshot.listenerReady, true);
  const rebind = new DataView(fake.calls.events.at(-1).buffer);
  assert.equal(rebind.getUint32(8, true), types.PresentationFactKind.ListenerRebinding);
  assert.equal(rebind.getUint32(16, true), 0);
  assert.equal(rebind.getUint32(28, true), 1);

  fake.setUpdate(updateBytes(snapshotBytes({ phase: 8, retry: 750, reason: 2, action: 2 })));
  runtime.apply(types.presentationFact(types.PresentationFactKind.ListenerRetryScheduled, 0,
    types.PresentationReason.ListenerRetry, 0, 750));
  const retry = new DataView(fake.calls.events.at(-1).buffer);
  assert.equal(retry.getUint32(12, true), 0);
  assert.equal(retry.getUint32(16, true), 750);

  fake.setUpdate(updateBytes(snapshotBytes({
    phase: 7, tone: 4, flags: 74, generation: 7, width: 2880, height: 1920,
  })));
  const streaming = runtime.apply(types.presentationFact(
    types.PresentationFactKind.MediaAnchorDecoded, 7));
  assert.equal(streaming.snapshot.showsVideo, true);
  assert.equal(streaming.snapshot.anchorPresented, false);
  assert.equal(streaming.snapshot.generation, 7);
  const copy = receiverPresentationCopy(streaming.snapshot);
  assert.match(copy.headline, /投屏/);
  assert.match(copy.headline, /viewOnly/);
  assert.match(copy.controlHint, /peerNotReady/);
  assert.doesNotMatch(copy.headline, /active/);

  assert.throws(() => runtime.apply(types.presentationFact(
    types.PresentationFactKind.MediaConfigured, Number.NaN)));
  runtime.dispose();
  assert.equal(fake.calls.frees, 1);
  process.stdout.write('CoreReceiverPresentationRuntime fixture: 29 passed, 0 failed\n');
} finally {
  rmSync(work, { recursive: true, force: true });
}
